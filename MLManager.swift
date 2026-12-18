//
//  MLManager.swift
//  AICaseSorter
//
//  Training (see `HeadstampTrainer`) and inference (Core ML via Vision).
//  - Training uses only the model's headstamp folders (never `_unclassified/` or
//    orphan folders), holds out a validation set, and records accuracy.
//  - Inference is synchronous Vision on a background thread; a run can combine
//    several rotations of each case (see `RunMode`).
//

import SorterKit
import Foundation
import Combine
import CoreML
import Vision
import ImageIO

/// Thread-safe classifier used by Run (via `RunEngine`), Train and Review.
nonisolated final class CaseClassifier: FrameClassifier, @unchecked Sendable {
    typealias Frame = CaptureFrame

    /// Label for a case that was seen but couldn't be located confidently (goes to bin 0, counted).
    static let unlocatedLabel = "_unlocated"

    struct Settings: Sendable {
        var rig = ImageProcessingConfig()
        var processing = ProcessingSettings()
        var runMode: RunMode = .singleImage
        var rotations = 1
        /// Pipeline v2: classify the rendered canonical crop.
        var v2 = false
        var render = RenderSettings()
        var calibratedPrimerRatio: Double?
        /// Headstamp → bin for the run. Headstamps sharing a bin have their probabilities summed.
        var bins: [String: Int] = [:]
    }

    private let lock = NSLock()
    private var model: VNCoreMLModel?
    private var settings = Settings()
    private var lastPrepared: ImageProcessor.PreparedCase?
    private var lastPreparedSerial = 0

    /// The processed image of the most recently classified case, and a counter that
    /// increments with each one (for previews).
    func latestPrepared() -> (ImageProcessor.PreparedCase?, Int) {
        lock.withLock { (lastPrepared, lastPreparedSerial) }
    }
    let imageProcessor: ImageProcessor

    init(imageProcessor: ImageProcessor) {
        self.imageProcessor = imageProcessor
    }

    var isLoaded: Bool { lock.withLock { model != nil } }

    func setModel(_ model: VNCoreMLModel?) { lock.withLock { self.model = model } }
    func configure(_ settings: Settings) { lock.withLock { self.settings = settings } }
    /// Mid-run binding change (auto-fill), so bin-level decisions see the new bin from the next case.
    func updateBins(_ bins: [String: Int]) { lock.withLock { settings.bins = bins } }

    /// Full pipeline for a camera frame: locate → process/render → classify (with rotations).
    /// Returns nil when no case is visible (empty pocket).
    /// Runs off the main thread (detection, rendering and Vision are heavy).
    @concurrent
    func classify(_ frame: CaptureFrame) async throws -> Classification? {
        let s = lock.withLock { settings }
        if s.v2 { return try classifyV2(frame, s) }
        let prepared = imageProcessor.prepareCase(from: frame.image, rig: s.rig, processing: s.processing)
        lock.withLock {
            lastPrepared = prepared
            lastPreparedSerial += 1
        }
        guard let prepared else { return nil }
        let count = s.runMode.usesRotations ? max(1, s.rotations) : 1
        let images = (0..<count).compactMap { ImageProcessor.rotate(prepared.image, degrees: 360.0 * Double($0) / Double(count)) }
        return try decideBin(images, bins: s.bins)
    }

    private func classifyV2(_ frame: CaptureFrame, _ s: Settings) throws -> Classification? {
        guard let capture = frame.capture else { return nil }
        if capture.verdict == .empty {
            remember(nil)
            return nil
        }
        guard capture.isUsable, let raw = capture.rawCrop, let rim = capture.location.rim else {
            // Seen but not confidently located (or wrong size / cut off): never treat as empty.
            remember(nil)
            return Classification(label: Self.unlocatedLabel, confidence: 0)
        }
        let primer = capture.location.primerRatio
        let first = CaseRenderer.shared.render(raw, settings: s.render, primerRatio: primer,
                                               calibratedPrimerRatio: s.calibratedPrimerRatio, faceLuma: capture.faceLuma)
        if let first {
            remember(ImageProcessor.PreparedCase(image: first, circle: (rim.x, rim.y, rim.r), detected: true,
                                                 frameSize: CGSize(width: frame.image.width, height: frame.image.height)))
        }
        let count = s.runMode.usesRotations ? max(1, s.rotations) : 1
        let images = (0..<count).compactMap { i in
            i == 0 ? first : CaseRenderer.shared.render(raw, settings: s.render, primerRatio: primer,
                                                        calibratedPrimerRatio: s.calibratedPrimerRatio,
                                                        rotation: 360.0 * Double(i) / Double(count), faceLuma: capture.faceLuma)
        }
        return try decideBin(images, bins: s.bins)
    }

    /// Full probability distributions for each image (e.g. each rotation), averaged, then summed
    /// per bin so headstamps sharing a bin reinforce each other (see `BinDecision`).
    private func decideBin(_ images: [CGImage], bins: [String: Int]) throws -> Classification {
        let distributions = try images.map { try distribution($0) }
        guard let decision = BinDecision.decide(distributions, bins: bins) else { throw MLManager.MLError.noPrediction }
        return decision
    }

    private func distribution(_ image: CGImage) throws -> [String: Double] {
        guard let model = lock.withLock({ self.model }) else { throw MLManager.MLError.notLoaded }
        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .centerCrop
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let observations = (request.results as? [VNClassificationObservation]) ?? []
        guard !observations.isEmpty else { throw MLManager.MLError.noPrediction }
        return Dictionary(observations.map { ($0.identifier, Double($0.confidence)) }, uniquingKeysWith: max)
    }

    /// The decision a run would make for a saved run case (Review's re-check): v2 raw crops are
    /// rendered at each rotation like a live case; legacy files are already processed.
    func classifySaved(at url: URL, settings s: Settings) throws -> Classification? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let count = s.runMode.usesRotations ? max(1, s.rotations) : 1
        let images: [CGImage]
        if s.v2 {
            let meta = CaptureMetadata.read(from: url)
            images = (0..<count).compactMap { i in
                CaseRenderer.shared.render(image, settings: s.render, primerRatio: meta?.primerRatio,
                                           calibratedPrimerRatio: s.calibratedPrimerRatio,
                                           rotation: 360.0 * Double(i) / Double(count), faceLuma: meta?.faceLuma)
            }
        } else {
            images = (0..<count).compactMap { ImageProcessor.rotate(image, degrees: 360.0 * Double($0) / Double(count)) }
        }
        guard !images.isEmpty else { return nil }
        return try decideBin(images, bins: s.bins)
    }

    /// v2: renders the canonical crop at `rotations` angles (rotation before masking) and combines.
    func classifyRaw(_ raw: CGImage, settings render: RenderSettings, primerRatio: Double?, calibratedPrimerRatio: Double?,
                     faceLuma: Double?, mode: RunMode, rotations: Int) throws -> Classification {
        let count = mode.usesRotations ? max(1, rotations) : 1
        var samples: [Classification] = []
        for i in 0..<count {
            let degrees = 360.0 * Double(i) / Double(count)
            guard let image = CaseRenderer.shared.render(raw, settings: render, primerRatio: primerRatio,
                                                         calibratedPrimerRatio: calibratedPrimerRatio,
                                                         rotation: degrees, faceLuma: faceLuma) else { continue }
            samples.append(try topPrediction(image))
        }
        guard let combined = mode.combine(samples) else { throw MLManager.MLError.noPrediction }
        return combined
    }

    private func remember(_ prepared: ImageProcessor.PreparedCase?) {
        lock.withLock {
            lastPrepared = prepared
            lastPreparedSerial += 1
        }
    }

    /// Classifies an already-processed case image, combining `rotations` rotated copies per `mode`.
    func classifyProcessed(_ image: CGImage, mode: RunMode = .singleImage, rotations: Int = 1) throws -> Classification {
        let count = mode.usesRotations ? max(1, rotations) : 1
        var samples: [Classification] = []
        for i in 0..<count {
            let degrees = 360.0 * Double(i) / Double(count)
            guard let rotated = ImageProcessor.rotate(image, degrees: degrees) else { continue }
            samples.append(try topPrediction(rotated))
        }
        guard let combined = mode.combine(samples) else { throw MLManager.MLError.noPrediction }
        return combined
    }

    private func topPrediction(_ image: CGImage) throws -> Classification {
        guard let model = lock.withLock({ self.model }) else { throw MLManager.MLError.notLoaded }
        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .centerCrop
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        guard let top = (request.results as? [VNClassificationObservation])?.first else {
            throw MLManager.MLError.noPrediction
        }
        return Classification(label: top.identifier, confidence: Double(top.confidence))
    }
}

@MainActor
class MLManager: ObservableObject {
    @Published var isTraining = false
    @Published var trainingProgress: Double = 0
    @Published var trainingStatus = ""
    @Published var isModelLoaded = false
    /// Extra detail shown after training (accuracy, thin classes).
    @Published var trainingNote: String?
    /// Why the trained model couldn't be loaded, if it couldn't.
    @Published var loadError: String?
    /// Model id currently loaded into the classifier.
    @Published private(set) var loadedModelID: UUID?

    let classifier: CaseClassifier

    enum MLError: LocalizedError {
        case notLoaded, noPrediction, notEnoughClasses, noModelFile
        var errorDescription: String? {
            switch self {
            case .notLoaded: return "No trained model is loaded"
            case .noPrediction: return "The model returned no prediction"
            case .notEnoughClasses: return "Training needs at least two headstamps with images"
            case .noModelFile: return "The trained model file is missing — retrain this model"
            }
        }
    }

    struct PredictionResult {
        let classification: String
        let confidence: Double
    }

    struct TrainingResult {
        let modelURL: URL
        let trainingAccuracy: Double?
        let validationAccuracy: Double?
        /// Headstamps with fewer than `minimumImages` images (they train poorly).
        let thinClasses: [String]
        let imageCount: Int
        /// How many held-out photos (and from how many headstamps) the accuracy was measured on.
        let validationPhotos: Int
        let validationHeadstamps: Int
    }

    nonisolated static let minimumImages = 10
    /// Each training photo is also trained at this many evenly spaced rotations (0° included).
    /// Cross-validation on the .223 set: 18 → 4 wrong-bin cases of 278 vs. no rotations;
    /// duplicating photos to balance classes made it worse, so we don't.
    nonisolated static let trainingRotations = 8
    nonisolated static let trainingIterations = 100

    init(imageProcessor: ImageProcessor) {
        classifier = CaseClassifier(imageProcessor: imageProcessor)
    }

    // MARK: - Training

    func trainModel(_ model: HeadstampModel, storage: StorageManager) async throws -> TrainingResult {
        isTraining = true
        trainingProgress = 0.02
        trainingStatus = "Preparing images..."
        trainingNote = nil
        defer { isTraining = false }

        let files = storage.trainingFiles(for: model)
        guard files.count >= 2 else { throw MLError.notEnoughClasses }
        let thin = files.filter { $0.value.count < Self.minimumImages }.keys.sorted()
        let (training, validation) = Self.split(files)
        let imageCount = files.values.reduce(0) { $0 + $1.count }
        let outputURL = storage.newTrainedModelURL(for: model)
        let rotations = Self.trainingRotations
        let iterations = Self.trainingIterations
        let source = HeadstampTrainer.FeatureSource(isV2: model.isV2, render: model.render,
                                                    calibratedPrimerRatio: model.calibration?.primerRatio)

        let result = try await HeadstampTrainer.train(
            files: files, training: training, validation: validation, source: source,
            rotations: rotations, iterations: iterations, output: outputURL
        ) { [weak self] progress, status in
            await MainActor.run {
                self?.trainingProgress = progress
                self?.trainingStatus = status
            }
        }

        trainingProgress = 1.0
        trainingStatus = "Complete!"
        return TrainingResult(modelURL: outputURL, trainingAccuracy: result.trainingAccuracy,
                              validationAccuracy: result.validationAccuracy,
                              thinClasses: thin, imageCount: imageCount,
                              validationPhotos: validation.values.reduce(0) { $0 + $1.count },
                              validationHeadstamps: validation.count)
    }

    /// Holds out ~15% of each class (deterministically) for validation, if the class has ≥ 7 images.
    nonisolated static func split(_ files: [String: [URL]]) -> (training: [String: [URL]], validation: [String: [URL]]) {
        var training: [String: [URL]] = [:]
        var validation: [String: [URL]] = [:]
        for (label, urls) in files {
            let sorted = urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard sorted.count >= 7 else {
                training[label] = sorted
                continue
            }
            let holdOut = max(1, sorted.count * 15 / 100)
            // Every n-th file → validation, so it's spread across capture sessions.
            let stride = max(1, sorted.count / holdOut)
            var train: [URL] = []
            var val: [URL] = []
            for (i, url) in sorted.enumerated() {
                if i % stride == stride - 1 && val.count < holdOut { val.append(url) } else { train.append(url) }
            }
            training[label] = train
            validation[label] = val
        }
        // Create ML needs every validation label to exist in training; all do by construction.
        return (training, validation)
    }

    // MARK: - Loading

    /// Loads the trained model for `model`, compiling it once and caching the compiled copy.
    func loadModel(_ model: HeadstampModel, storage: StorageManager) throws {
        guard let url = storage.trainedModelURL(for: model) else {
            unloadModel()
            throw MLError.noModelFile
        }
        let compiled = try Self.compiledModel(for: url)
        let mlModel = try MLModel(contentsOf: compiled)
        classifier.setModel(try VNCoreMLModel(for: mlModel))
        loadedModelID = model.id
        isModelLoaded = true
    }

    /// Loads the model only if a different one (or none) is loaded.
    func ensureLoaded(_ model: HeadstampModel?, storage: StorageManager) {
        guard let model else { unloadModel(); return }
        guard loadedModelID != model.id || !isModelLoaded else { return }
        if model.isTrained {
            do {
                try loadModel(model, storage: storage)
                loadError = nil
            } catch {
                loadError = "Couldn't load \(model.name)'s trained model: \(error.localizedDescription)"
            }
        } else {
            unloadModel()
            loadError = nil
        }
    }

    func unloadModel() {
        classifier.setModel(nil)
        loadedModelID = nil
        isModelLoaded = false
    }

    /// `<name>.mlmodelc` next to the model file, recompiled when the model is newer.
    nonisolated private static func compiledModel(for url: URL) throws -> URL {
        let fm = FileManager.default
        let cached = url.deletingPathExtension().appendingPathExtension("mlmodelc")
        let sourceDate = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantFuture
        if let cachedDate = try? fm.attributesOfItem(atPath: cached.path)[.modificationDate] as? Date,
           cachedDate >= sourceDate {
            return cached
        }
        let temp = try MLModel.compileModel(at: url)
        try? fm.removeItem(at: cached)
        do {
            try fm.moveItem(at: temp, to: cached)
            return cached
        } catch {
            return temp
        }
    }

    // MARK: - Prediction

    /// Classifies an already-processed case image (Train auto-label, Review).
    func predict(image: CGImage) async throws -> PredictionResult {
        let classifier = self.classifier
        let result = try await Task.detached(priority: .userInitiated) {
            try classifier.classifyProcessed(image)
        }.value
        return PredictionResult(classification: result.label, confidence: result.confidence)
    }
}
