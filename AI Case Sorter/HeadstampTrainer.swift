//
//  HeadstampTrainer.swift
//  AICaseSorter
//
//  Trains the headstamp classifier: Scene Print v2 features + logistic regression, exported
//  as one image-in Core ML model (the same structure Create ML's image classifier writes), so
//  Run/Review/Recheck classify it through Vision exactly as before.
//
//  Why not `MLImageClassifier`: it keeps a 360×360 pixel buffer for every training image until
//  it finishes, and fails ("Failed to create CVPixelBufferPool") somewhere past ~8–10k images —
//  1,250 photos × 8 rotations. Extracting the same features one image at a time keeps memory
//  flat; on the .223 set it scored the same or better (held-out 92.1% at 8 rotations vs Create
//  ML's 90.2% at the 2 rotations it can still handle) and the exported model's probabilities
//  match the in-process ones exactly.
//
//  Its own file because CreateMLComponents also declares `Classification`, which clashes with
//  SorterKit's in files that use it.
//

import CoreImage
import CoreML
import CreateMLComponents
import Foundation
import ImageIO
import SorterKit
import Vision

nonisolated enum HeadstampTrainer {
    struct Result: Sendable {
        let trainingAccuracy: Double?
        let validationAccuracy: Double?
    }

    /// Turns a stored training photo into the images the model trains on, one per rotation.
    struct FeatureSource: Sendable {
        let isV2: Bool
        let render: RenderSettings
        let calibratedPrimerRatio: Double?

        /// v2: the raw canonical crop rendered at each rotation (rotated before masking), like a
        /// live case. Legacy: the stored processed crop, rotated. Rotation index → image.
        func images(of url: URL, rotations: Int) -> [(Int, CGImage)] {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return [] }
            let meta = isV2 ? CaptureMetadata.read(from: url) : nil
            let count = max(1, rotations)
            return (0..<count).compactMap { r in
                let degrees = 360.0 * Double(r) / Double(count)
                let out = isV2
                    ? CaseRenderer.shared.render(image, settings: render, primerRatio: meta?.primerRatio,
                                                 calibratedPrimerRatio: calibratedPrimerRatio,
                                                 rotation: degrees, faceLuma: meta?.faceLuma)
                    : ImageProcessor.rotate(image, degrees: degrees)
                return out.map { (r, $0) }
            }
        }
    }

    private typealias Example = AnnotatedFeature<MLShapedArray<Float>, String>

    /// - Parameters:
    ///   - files: every photo, by headstamp; `training`/`validation` are its split.
    ///   - output: where the model goes; written beside it first, then swapped in, so a failure
    ///     never loses the previous model.
    ///   - report: progress (0...1) and a status line.
    /// - Returns: accuracy of a model fitted without the held-out photos, on the training set
    ///   and on the held-out photos (unrotated, like a capture). Without held-out photos, the
    ///   final model's accuracy on everything.
    @concurrent
    static func train(files: [String: [URL]], training: [String: [URL]], validation: [String: [URL]],
                      source: FeatureSource, rotations: Int, iterations: Int, output: URL,
                      report: @escaping @Sendable (Double, String) async -> Void) async throws -> Result {
        // 1) Features for every photo at every rotation, one image at a time.
        let urls = files.flatMap(\.value)
        var features: [URL: [Int: MLShapedArray<Float>]] = [:]
        let extractor = ImageFeaturePrint(revision: 2, cropAndScale: .centerCrop)
        for (i, url) in urls.enumerated() {
            try Task.checkCancellation()
            if i % 20 == 0 {
                await report(0.05 + 0.8 * Double(i) / Double(urls.count),
                             "Reading photo \(i + 1) of \(urls.count) (\(rotations) rotations each)...")
            }
            for (r, image) in source.images(of: url, rotations: rotations) {
                features[url, default: [:]][r] = try await extractor.applied(to: CIImage(cgImage: image))
            }
        }
        let featuresByURL = features

        func examples(_ set: [String: [URL]], rotation: Int? = nil) -> [Example] {
            set.flatMap { label, urls in
                urls.flatMap { url -> [Example] in
                    let byRotation = featuresByURL[url] ?? [:]
                    let picked = rotation.map { r in byRotation[r].map { [$0] } ?? [] }
                        ?? byRotation.sorted { $0.key < $1.key }.map(\.value)
                    return picked.map { Example(feature: $0, annotation: label) }
                }
            }
        }
        func accuracy(_ model: LogisticRegressionClassifierModel<Float, String>, _ set: [Example]) async throws -> Double? {
            guard !set.isEmpty else { return nil }
            var correct = 0
            for x in set {
                if try await model.applied(to: x.feature).mostLikelyLabel == x.annotation { correct += 1 }
            }
            return Double(correct) / Double(set.count)
        }
        var configuration = LogisticRegressionClassifier<Float, String>.Configuration()
        configuration.maximumIterations = iterations
        let labels = Set(files.keys)

        // 2) Measure: fit without the held-out photos, score on them.
        var measured: (training: Double?, validation: Double?) = (nil, nil)
        let heldOut = examples(validation, rotation: 0)
        if !heldOut.isEmpty {
            await report(0.88, "Measuring accuracy on held-out photos...")
            let trainSet = examples(training)
            let model = try await LogisticRegressionClassifier<Float, String>(labels: labels, configuration: configuration)
                .fitted(to: trainSet)
            measured = (try await accuracy(model, trainSet), try await accuracy(model, heldOut))
        }

        // 3) Final model: every photo (training + held-out) at every rotation.
        await report(0.93, "Training the final model on all \(urls.count) photos × \(rotations) rotations...")
        let all = examples(files)
        let final = try await LogisticRegressionClassifier<Float, String>(labels: labels, configuration: configuration)
            .fitted(to: all)
        let finalAccuracy = measured.training == nil ? try await accuracy(final, all) : nil

        // 4) Export feature print + classifier as one image-in model, then swap it in.
        await report(0.98, "Saving the model...")
        let temp = output.deletingLastPathComponent()
            .appendingPathComponent("model-new-\(UUID().uuidString).mlmodel")
        do {
            try ImageFeaturePrint(revision: 2, cropAndScale: .centerCrop).appending(final)
                .export(to: temp, metadata: ModelMetadata(description: "Headstamp classifier", version: "3.0",
                                                          author: "AICaseSorter"))
            if FileManager.default.fileExists(atPath: output.path) {
                _ = try FileManager.default.replaceItemAt(output, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: output)
            }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
        return Result(trainingAccuracy: measured.training ?? finalAccuracy, validationAccuracy: measured.validation)
    }
}
