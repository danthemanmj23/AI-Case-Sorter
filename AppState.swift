//
//  AppState.swift
//  AICaseSorter
//

import SorterKit
import SwiftUI
import Combine
import ImageIO

typealias SortRunEngine = RunEngine<CameraFrameSource, CaseClassifier>

@MainActor
class AppState: ObservableObject {
    let storage = StorageManager()
    let imageProcessor: ImageProcessor
    @Published var serial: SerialManager
    @Published var camera: CameraManager
    @Published var ml: MLManager
    /// The sorting loop. Lives here (not in a view) so changing tabs never stops a run.
    let runEngine: SortRunEngine
    /// Selects the run's capture path (v2 = burst + locate + canonical crop).
    let captureMode: CaptureMode
    /// "What the model sees" preview for the Run screen.
    let processedPreview = ProcessedPreview()
    /// Debug: raw full-resolution frames for the locator dataset.
    lazy var rawRecorder = RawFrameRecorder(appSupport: storage.appSupportURL)

    var isRecordingRawFrames: Bool { UserDefaults.standard.bool(forKey: "debugRecordRawFrames") }
    var rawSessionName: String {
        UserDefaults.standard.string(forKey: "debugRawSession") ?? RawFrameRecorder.defaultSessionName()
    }

    func rawFrameMetadata(source: String) -> [String: Any] {
        var meta: [String: Any] = [
            "source": source,
            "led": serial.config.ledBrightness,
            "camera": camera.config.modelID ?? "unknown",
            "resolution": camera.activeResolution ?? "unknown",
        ]
        if let model = selectedModel { meta["model"] = model.name }
        return meta
    }

    /// Saves a raw frame in the background if recording is on.
    func recordRawFrame(_ frame: CGImage, label: String?, source: String, extra: [String: Any] = [:]) {
        guard isRecordingRawFrames else { return }
        let recorder = rawRecorder
        let session = rawSessionName
        let meta = rawFrameMetadata(source: source).merging(extra) { $1 }
        Task.detached(priority: .utility) {
            recorder.save(frame, session: session, label: label, metadata: meta)
        }
    }

    @Published var models: [HeadstampModel] = []
    @Published var selectedModel: HeadstampModel? {
        didSet {
            guard oldValue?.id != selectedModel?.id else { return }
            if runEngine.phase.isActive {
                // The run's classifier, bindings and processing belong to the old model.
                selectedModel = oldValue
                showError("Stop the run before switching models.")
                return
            }
            ml.ensureLoaded(selectedModel, storage: storage)
            saveSettings()
        }
    }
    @Published var runConfig = RunConfig()
    @Published var trainConfig = TrainConfig()

    /// Sidebar selection (shared so the Next-step pill and fix-it buttons can navigate).
    @Published var navigation: NavItem? = .models
    /// Presents the New Model sheet (toolbar, ⌘N, Models "+").
    @Published var showNewModel = false
    /// Cases waiting in the active model's "To review" pile.
    @Published private(set) var reviewCount = 0
    /// Confident run cases waiting in the "To confirm" pile (headstamps still short of photos).
    @Published private(set) var confirmCount = 0
    /// Run-time: how many more confident photos each headstamp may still collect.
    private var confirmQuota: [String: Int] = [:]
    /// Problems the user dismissed (by message), so the banner doesn't nag.
    @Published var dismissedProblems: Set<String> = []

    @Published var errorMessage: String?
    @Published var showError = false

    /// Set when models.json could not be read: saving is blocked so nothing is overwritten.
    private var modelsReadOnly = false
    /// False if imageProcessingConfig.json couldn't be read; then the one-time processing
    /// migration is postponed (it would otherwise stamp defaults onto every model).
    private var imageConfigLoaded = false
    private var cancellables = Set<AnyCancellable>()

    init() {
        let processor = ImageProcessor()
        let serial = SerialManager()
        let camera = CameraManager()
        let ml = MLManager(imageProcessor: processor)
        self.imageProcessor = processor
        self.serial = serial
        self.camera = camera
        self.ml = ml
        let mode = CaptureMode()
        self.captureMode = mode
        self.runEngine = SortRunEngine(source: CameraFrameSource(store: camera.frames, mode: mode), classifier: ml.classifier)
        loadData()
        setupBindings()
        serial.onLEDChanged = { [weak self] in self?.camera.relockImaging() }
        // Once connected the LED is at its profile level: re-lock exposure for that light.
        serial.$connectionState
            .removeDuplicates()
            .filter(\.isConnected)
            .sink { [weak self] _ in self?.camera.relockImaging() }
            .store(in: &cancellables)
        serial.motionLock = { [weak self] in
            (self?.runEngine.phase.isActive ?? false) ? "A run is in progress — stop it first." : nil
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveSettings() }
        }
    }

    private func setupBindings() {
        // Forward objectWillChange from nested ObservableObjects
        serial.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &cancellables)

        camera.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &cancellables)

        ml.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &cancellables)

        // Keep the "To review" count fresh: on model/tab changes and every few seconds.
        $selectedModel.map { $0?.id }.removeDuplicates()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.refreshReviewCount() } }
            .store(in: &cancellables)
        $navigation.sink { [weak self] _ in DispatchQueue.main.async { self?.refreshReviewCount() } }
            .store(in: &cancellables)
        Timer.publish(every: 5, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.refreshReviewCount() }
            .store(in: &cancellables)

        // Run speed applies live, from the next case.
        $runConfig
            .map(\.speed)
            .removeDuplicates()
            .sink { [weak self] speed in self?.runEngine.interCyclePause = Self.pause(forSpeed: speed) }
            .store(in: &cancellables)

        // Persist settings shortly after any change.
        serial.$config.map { _ in () }
            .merge(with: camera.$config.map { _ in () }, $runConfig.map { _ in () }, $trainConfig.map { _ in () })
            .dropFirst(4)
            .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
            .sink { [weak self] in self?.saveSettings() }
            .store(in: &cancellables)
    }

    // MARK: - Persistence

    func loadData() {
        do {
            serial.imageProcessingConfig = try storage.loadImageProcessingConfig()
            imageConfigLoaded = true
        } catch {
            showError(error.localizedDescription)
        }

        do {
            let settings = try storage.loadSettings()
            serial.config = settings.hardware
            camera.config = settings.camera
            runConfig = settings.run
            trainConfig = settings.train
        } catch {
            showError(error.localizedDescription)
        }

        var restoreID: UUID?
        if let settings = try? storage.loadSettings() { restoreID = settings.selectedModelID }
        do {
            let loaded = try storage.loadModels()
            let migrated = loaded.map(migrate)
            models = migrated
            if zip(loaded, migrated).contains(where: { !sameContent($0, $1) }) { saveData() }
            // Restore the last selected model (or the only one).
            if let model = models.first(where: { $0.id == restoreID }) ?? (models.count == 1 ? models.first : nil) {
                selectedModel = model
                ml.ensureLoaded(model, storage: storage)
            }
        } catch {
            modelsReadOnly = true
            models = []
            showError("\(error.localizedDescription)\nModel changes won't be saved until this is fixed.")
        }
    }

    /// One-time and every-launch fixes for stored models.
    private func migrate(_ model: HeadstampModel) -> HeadstampModel {
        var model = storage.reconcileImageCounts(model)
        if !model.processingMigrated && imageConfigLoaded {
            // Images were captured with the global processing mode and primer mask
            // (the per-model fields were never applied), so record what was really used.
            model.processingMode = serial.imageProcessingConfig.processingMode
            model.primerMaskRadius = serial.imageProcessingConfig.primerMaskRadius
            model.processingMigrated = true
        }
        if model.trainedModelPath != nil, storage.trainedModelURL(for: model) == nil {
            model.trainedModelPath = nil  // file is gone; show as untrained
        }
        return model
    }

    private func sameContent(_ a: HeadstampModel, _ b: HeadstampModel) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(a)) == (try? encoder.encode(b))
    }

    func saveData() {
        guard !modelsReadOnly else { return }
        do {
            try storage.saveModels(models)
        } catch {
            showError("Could not save models: \(error.localizedDescription)")
        }
    }

    func saveSettings() {
        var settings = AppSettings()
        settings.hardware = serial.config
        settings.camera = camera.config
        settings.run = runConfig
        settings.train = trainConfig
        settings.selectedModelID = selectedModel?.id
        do {
            try storage.saveSettings(settings)
        } catch {
            showError("Could not save settings: \(error.localizedDescription)")
        }
    }

    func saveImageProcessingConfig() {
        do {
            try storage.saveImageProcessingConfig(serial.imageProcessingConfig)
        } catch {
            showError("Could not save image settings: \(error.localizedDescription)")
        }
    }

    // MARK: - Models

    func createModel(name: String) {
        let model = HeadstampModel(name: name)
        models.append(model)
        saveData()
    }

    func updateModel(_ model: HeadstampModel) {
        if let index = models.firstIndex(where: { $0.id == model.id }) {
            models[index] = model
            if selectedModel?.id == model.id {
                selectedModel = model
            }
            saveData()
        }
    }

    func deleteModel(_ model: HeadstampModel) {
        if runEngine.phase.isActive, selectedModel?.id == model.id { return }
        models.removeAll { $0.id == model.id }
        if selectedModel?.id == model.id { selectedModel = nil }
        storage.deleteModelFiles(model)
        saveData()
    }

    /// Trains `model`, records accuracy, and loads the result.
    func train(_ model: HeadstampModel) async {
        if runEngine.phase.isActive {
            ml.trainingStatus = "Stop the run before training."
            return
        }
        do {
            let startedAt = Date()  // images captured during training count as untrained
            let result = try await ml.trainModel(model, storage: storage)
            var updated = models.first { $0.id == model.id } ?? model
            updated.trainedModelPath = StorageManager.modelFileName
            updated.lastTrainedDate = startedAt
            // v2: Run/Review must render exactly as the model was trained.
            updated.trainedRender = model.isV2 ? model.render : nil
            updated = storage.reconcileImageCounts(updated)
            updated.trainingAccuracy = result.trainingAccuracy
            updated.validationAccuracy = result.validationAccuracy
            updated.imageCountAtLastTraining = updated.totalImageCount
            updateModel(updated)
            try ml.loadModel(updated, storage: storage)

            var notes: [String] = ["Trained on all \(result.imageCount) photos."]
            if let v = result.validationAccuracy, result.validationPhotos > 0 {
                notes.append("Accuracy \(Int((v * 100).rounded()))% on \(result.validationPhotos) held-out photos from the \(result.validationHeadstamps) headstamp\(result.validationHeadstamps == 1 ? "" : "s") with 7+ photos\(result.validationPhotos < 30 ? " — too few to be a reliable score yet" : "").")
            } else {
                notes.append("No accuracy score yet: needs headstamps with 7+ photos to hold some back.")
            }
            if !result.thinClasses.isEmpty {
                notes.append("\(result.thinClasses.count) headstamp\(result.thinClasses.count == 1 ? " has" : "s have") under \(MLManager.minimumImages) photos and will be unreliable:\n\(result.thinClasses.joined(separator: ", "))")
            }
            let orphans = storage.orphanImageFolders(for: updated)
            if !orphans.isEmpty { notes.append("Ignored folders not in this model: \(orphans.joined(separator: ", "))") }
            ml.trainingNote = notes.isEmpty ? nil : notes.joined(separator: "\n")
        } catch {
            ml.trainingStatus = "Error: \(error.localizedDescription)"
        }
    }

    // MARK: - Run

    /// Why sorting can't start right now, or nil if it can.
    var runBlocker: String? { runBlockerAction?.message }

    /// The run blocker plus the action that fixes it.
    var runBlockerAction: FixIt? {
        guard let model = selectedModel else { return FixIt(message: "Choose a model", action: .newModel) }
        if !model.isTrained { return FixIt(message: "Train the model first", action: .go(.train)) }
        if !ml.isModelLoaded || ml.loadedModelID != model.id {
            return FixIt(message: ml.loadError ?? "Model not loaded", action: .reloadModel)
        }
        if serial.link == nil || !serial.connectionState.isConnected {
            return FixIt(message: "Connect the sorter", action: .connectSorter)
        }
        if !camera.isCapturing { return FixIt(message: "Start the camera", action: .go(.setup)) }
        return nil
    }

    // MARK: - Guidance

    struct FixIt: Equatable {
        enum Action: Equatable {
            case go(NavItem)
            case newModel
            case connectSorter
            case startCamera
            case reloadModel
            case openSettings
        }
        var message: String
        var action: Action?
        var detail: String? = nil

        var actionTitle: String {
            switch action {
            case .go(let tab): return "Go to \(tab.rawValue)"
            case .newModel: return "New Model…"
            case .connectSorter: return "Connect"
            case .startCamera: return "Start Camera"
            case .reloadModel: return "Reload"
            case .openSettings: return "Open Settings"
            case nil: return ""
            }
        }
    }

    /// Photos per headstamp considered ready / the minimum that trains at all.
    static let readyCount = 25
    static let minimumCount = 10

    /// The next thing to do with the active model — drives the toolbar pill and sidebar badges.
    /// Never changes anything itself.
    var nextStep: FixIt {
        guard let model = selectedModel else {
            return models.isEmpty ? FixIt(message: "Create a model", action: .newModel, detail: "One per caliber")
                                  : FixIt(message: "Choose a model", action: nil, detail: "Use the Model menu in the toolbar")
        }
        if !serial.connectionState.isConnected {
            return FixIt(message: "Connect the sorter", action: .connectSorter)
        }
        if !camera.isCapturing {
            return FixIt(message: "Start the camera", action: .go(.setup))
        }
        if model.isV2, model.calibration == nil, model.calibrationSamples.isEmpty, model.totalImageCount == 0 {
            return FixIt(message: "Check detection", action: .go(.setup),
                         detail: "Make sure the green circle sits on the rim; calibrate or just start capturing")
        }
        let ready = model.headstamps.filter { $0.imageCount >= Self.readyCount }.count
        let usable = model.headstamps.filter { $0.imageCount >= Self.minimumCount }.count
        if usable < 2 {
            return FixIt(message: "Capture photos", action: .go(.train),
                         detail: "\(ready) of \(model.headstamps.count) headstamps ready (\(Self.readyCount)+ photos)")
        }
        if !model.isTrained {
            return FixIt(message: "Train the model", action: .go(.train), detail: "\(model.totalImageCount) photos captured")
        }
        let newPhotos = model.untrainedImageCount
        if model.needsRetrainForRender || newPhotos >= max(10, model.totalImageCount / 5) {
            return FixIt(message: "Retrain", action: .go(.train),
                         detail: model.needsRetrainForRender ? "Processing changed in Setup" : "\(newPhotos) new photos since training")
        }
        if !model.headstamps.contains(where: { $0.slotAssignment != nil }) {
            return FixIt(message: "Assign bins", action: .go(.run), detail: "Pick headstamps for each bin")
        }
        if reviewCount > 0 {
            return FixIt(message: "Review \(reviewCount) case\(reviewCount == 1 ? "" : "s")", action: .go(.review),
                         detail: "Relabel them, then retrain")
        }
        if confirmCount > 0 {
            return FixIt(message: "Confirm \(confirmCount) photo\(confirmCount == 1 ? "" : "s")", action: .go(.review),
                         detail: "Check the model's confident guesses, then retrain")
        }
        return FixIt(message: "Ready to sort", action: .go(.run))
    }

    /// The most important current problem for the banner (nil if none, or dismissed).
    var problem: FixIt? {
        var candidates: [FixIt] = []
        if case .error(let message) = serial.connectionState {
            candidates.append(FixIt(message: "Sorter: \(message)", action: .connectSorter))
        }
        if let fault = serial.lastFault { candidates.append(FixIt(message: fault, action: .openSettings)) }
        if !serial.profileMismatches.isEmpty {
            candidates.append(FixIt(message: "The board didn't accept some settings: \(serial.profileMismatches.joined(separator: ", "))",
                                    action: .openSettings))
        }
        if let error = camera.lastError { candidates.append(FixIt(message: error, action: .go(.setup))) }
        if let error = ml.loadError { candidates.append(FixIt(message: error, action: .reloadModel)) }
        return candidates.first { !dismissedProblems.contains($0.message) }
    }

    func refreshReviewCount() {
        let count = selectedModel.map { storage.listUnclassifiedImages(in: $0).count } ?? 0
        if count != reviewCount { reviewCount = count }
        let confirm = selectedModel.map { storage.listConfirmImages(in: $0).count } ?? 0
        if confirm != confirmCount { confirmCount = confirm }
    }

    /// Headstamp → bin for a run (only real, in-range bins).
    func runBindings(for model: HeadstampModel) -> [String: Int] {
        var bindings: [String: Int] = [:]
        for headstamp in model.headstamps {
            if let slot = headstamp.slotAssignment, slot > 0, slot < serial.config.slotCount {
                bindings[headstamp.name] = slot
            }
        }
        return bindings
    }

    /// How a run classifies cases with the current settings (rotations, bins, rendering).
    func classifierSettings(for model: HeadstampModel) -> CaseClassifier.Settings {
        .init(
            rig: serial.imageProcessingConfig,
            processing: model.processing,
            runMode: runConfig.runMode,
            rotations: runConfig.sampleRotations,
            v2: model.isV2,
            render: model.activeRender,
            calibratedPrimerRatio: model.calibration?.primerRatio,
            bins: runBindings(for: model)
        )
    }

    // MARK: - Re-check To Review

    struct RecheckResult: Sendable {
        let url: URL
        let label: String
        let confidence: Double
    }

    /// Runs the loaded model over the To Review pile, deciding each case exactly like a run would.
    func recheckToReview(_ model: HeadstampModel, progress: @escaping @MainActor (Int, Int) -> Void) async -> [RecheckResult] {
        let urls = storage.listUnclassifiedImages(in: model)
        let settings = classifierSettings(for: model)
        let classifier = ml.classifier
        var results: [RecheckResult] = []
        var done = 0
        // A few at a time: rendering is CPU, inference is mostly the Neural Engine.
        for chunk in stride(from: 0, to: urls.count, by: 4).map({ Array(urls[$0..<min($0 + 4, urls.count)]) }) {
            if Task.isCancelled { break }
            let decided = await withTaskGroup(of: RecheckResult?.self) { group in
                for url in chunk {
                    group.addTask(priority: .userInitiated) {
                        guard let r = try? classifier.classifySaved(at: url, settings: settings) else { return nil }
                        return RecheckResult(url: url, label: r.label, confidence: r.confidence)
                    }
                }
                var out: [RecheckResult] = []
                for await r in group { if let r { out.append(r) } }
                return out
            }
            results += decided
            done += chunk.count
            progress(done, urls.count)
        }
        return results
    }

    /// Applies a re-check. Cases that now pass `threshold` leave To Review: up to each short
    /// headstamp's need go to To Confirm (least confident first — they teach the model most), the
    /// rest to the Trash. Cases that still don't pass stay, with the new guess in their name.
    @discardableResult
    func applyRecheck(_ results: [RecheckResult], threshold: Double, keepForShort: Bool,
                      model: HeadstampModel) -> (toConfirm: Int, trashed: Int) {
        let fm = FileManager.default
        let names = Set(model.headstamps.map(\.name))
        var quota = keepForShort ? confirmShortfall(for: model) : [:]
        let confirmDir = storage.getConfirmDirectory(for: model)
        try? fm.createDirectory(at: confirmDir, withIntermediateDirectories: true)
        func fileName(_ r: RecheckResult) -> String {
            let stem = r.url.deletingPathExtension().lastPathComponent.components(separatedBy: "__").first ?? UUID().uuidString
            return "\(stem)__\(r.label)__\(Int(r.confidence * 100)).\(r.url.pathExtension)"
        }
        var toConfirm = 0, trashed = 0
        for r in results.sorted(by: { $0.confidence < $1.confidence }) {
            if r.confidence >= threshold, names.contains(r.label) {
                if let left = quota[r.label], left > 0,
                   (try? fm.moveItem(at: r.url, to: confirmDir.appendingPathComponent(fileName(r)))) != nil {
                    quota[r.label] = left - 1
                    toConfirm += 1
                } else if (try? fm.trashItem(at: r.url, resultingItemURL: nil)) != nil {
                    trashed += 1
                }
            } else {
                let renamed = r.url.deletingLastPathComponent().appendingPathComponent(fileName(r))
                if renamed != r.url { try? fm.moveItem(at: r.url, to: renamed) }
            }
        }
        refreshReviewCount()
        return (toConfirm, trashed)
    }

    /// Per headstamp, how many photos it's short of "ready", minus what's already waiting to be confirmed.
    func confirmShortfall(for model: HeadstampModel) -> [String: Int] {
        var pending: [String: Int] = [:]
        for url in storage.listConfirmImages(in: model) {
            if let guess = StorageManager.runCaseGuess(url) { pending[guess.prediction, default: 0] += 1 }
        }
        var quota: [String: Int] = [:]
        for headstamp in model.headstamps {
            let need = Self.readyCount - headstamp.imageCount - (pending[headstamp.name] ?? 0)
            if need > 0 { quota[headstamp.name] = need }
        }
        return quota
    }

    /// Performs a fix-it action (Next-step pill, banner, run blocker).
    func perform(_ action: FixIt.Action?, openSettings: () -> Void) {
        switch action {
        case .go(let tab): navigation = tab
        case .newModel: showNewModel = true
        case .connectSorter: Task { await serial.connectToFirstAvailable() }
        case .startCamera: camera.startCapture()
        case .reloadModel: if let m = selectedModel { try? ml.loadModel(m, storage: storage); ml.ensureLoaded(m, storage: storage) }
        case .openSettings: openSettings()
        case nil: break
        }
    }

    // MARK: - Headstamps

    /// Renames a headstamp (and its photo folder). Returns an error message, or nil on success.
    func renameHeadstamp(_ id: UUID, to rawName: String) -> String? {
        guard var model = selectedModel, let i = model.headstamps.firstIndex(where: { $0.id == id }) else { return "Not found" }
        guard !runEngine.phase.isActive else { return "Stop the run first." }
        let name = rawName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.hasPrefix("_") else { return "Enter a name." }
        if let other = TrainView.existingHeadstamp(matching: name, in: model), other.id != id {
            return "“\(other.name)” already exists — use Merge instead."
        }
        let old = model.headstamps[i].name
        guard old != name else { return nil }
        do {
            try storage.renameHeadstampFolder(from: old, to: name, in: model)
        } catch {
            return "Couldn't rename the photo folder: \(error.localizedDescription)"
        }
        model.headstamps[i].name = name
        updateModel(model)
        return nil
    }

    /// Moves all of `sourceID`'s photos into `targetID` and removes `sourceID`.
    func mergeHeadstamp(_ sourceID: UUID, into targetID: UUID) {
        guard var model = selectedModel, !runEngine.phase.isActive,
              let source = model.headstamps.first(where: { $0.id == sourceID }),
              let target = model.headstamps.first(where: { $0.id == targetID }), source.id != target.id else { return }
        storage.mergeHeadstampPhotos(from: source, into: target, in: model)
        model.headstamps.removeAll { $0.id == sourceID }
        updateModel(storage.reconcileImageCounts(model))
    }

    /// Removes a headstamp; its photos go to the Trash.
    func deleteHeadstamp(_ id: UUID) {
        guard var model = selectedModel, !runEngine.phase.isActive,
              let headstamp = model.headstamps.first(where: { $0.id == id }) else { return }
        storage.trashHeadstampFolder(headstamp, in: model)
        model.headstamps.removeAll { $0.id == id }
        updateModel(model)
    }

    struct ProgressStep: Identifiable {
        var id: String { title }
        let title: String
        let done: Bool
        let detail: String
        let destination: NavItem
    }

    /// Read-only progress checklist for a model (Models screen).
    func progress(for model: HeadstampModel) -> [ProgressStep] {
        let ready = model.headstamps.filter { $0.imageCount >= Self.readyCount }.count
        let usable = model.headstamps.filter { $0.imageCount >= Self.minimumCount }.count
        let detection = !model.isV2 || model.calibration != nil
        let trainedUpToDate = model.isTrained && !model.needsRetrainForRender
            && model.untrainedImageCount < max(10, model.totalImageCount / 5)
        let binned = model.headstamps.filter { $0.slotAssignment != nil }.count
        let toReview = selectedModel?.id == model.id ? reviewCount + confirmCount : 0
        return [
            ProgressStep(title: "Detection calibrated", done: detection,
                         detail: model.calibration.map { String(format: "Rim %.0f px", $0.rimRadius) }
                            ?? "Learning \(model.calibrationSamples.count)/\(Calibrator.samplesNeeded) from captures",
                         destination: .setup),
            ProgressStep(title: "Training photos", done: usable >= 2,
                         detail: "\(ready) of \(model.headstamps.count) headstamps ready (\(Self.readyCount)+)", destination: .train),
            ProgressStep(title: "Trained", done: trainedUpToDate,
                         detail: model.isTrained ? (trainedUpToDate ? "Up to date" : "\(model.untrainedImageCount) new photos — retrain")
                                                 : "Not trained yet",
                         destination: .train),
            ProgressStep(title: "Bins assigned", done: binned > 0,
                         detail: binned > 0 ? "\(binned) headstamps in bins" : "None yet", destination: .run),
            ProgressStep(title: "Reviewed", done: toReview == 0,
                         detail: toReview == 0 ? "Nothing waiting" : "\(toReview) cases to review", destination: .review),
        ]
    }

    // MARK: - Bins

    /// Adds a headstamp to a bin (moving it from any other bin), or removes it if already there.
    func toggleHeadstamp(_ headstampID: UUID, bin: Int) {
        guard var model = selectedModel, !runEngine.phase.isActive,
              let i = model.headstamps.firstIndex(where: { $0.id == headstampID }) else { return }
        var changed: Set<Int> = [bin]
        if let previous = model.headstamps[i].slotAssignment { changed.insert(previous) }
        model.headstamps[i].slotAssignment = model.headstamps[i].slotAssignment == bin ? nil : bin
        updateModel(model)
        for b in changed { runEngine.resetCount(forSlot: b) }
    }

    /// Puts a headstamp in `bin` (nil = back to unassigned / catch-all).
    func assign(_ headstampID: UUID, to bin: Int?) {
        guard var model = selectedModel, !runEngine.phase.isActive,
              let i = model.headstamps.firstIndex(where: { $0.id == headstampID }) else { return }
        let previous = model.headstamps[i].slotAssignment
        guard previous != bin else { return }
        model.headstamps[i].slotAssignment = (bin ?? 0) > 0 ? bin : nil
        updateModel(model)
        for b in [previous, bin].compactMap({ $0 }) { runEngine.resetCount(forSlot: b) }
    }

    /// Auto-fill gave `label` an empty bin mid-run: record it on the model (so the bin shows its
    /// label and keeps it for the next run) and let the classifier sum by the new bin.
    private func autoAssigned(_ label: String, to bin: Int) {
        guard var model = selectedModel,
              let i = model.headstamps.firstIndex(where: { $0.name == label }),
              model.headstamps[i].slotAssignment == nil else { return }
        model.headstamps[i].slotAssignment = bin
        updateModel(model)
        ml.classifier.updateBins(runBindings(for: model))
    }

    /// Empties every bin, or every bin but `keep`.
    func clearBins(keeping keep: Int? = nil) {
        guard var model = selectedModel, !runEngine.phase.isActive else { return }
        var cleared = Set<Int>()
        for i in model.headstamps.indices {
            if let slot = model.headstamps[i].slotAssignment, slot != keep {
                model.headstamps[i].slotAssignment = nil
                cleared.insert(slot)
            }
        }
        guard !cleared.isEmpty else { return }
        updateModel(model)
        for bin in cleared { runEngine.resetCount(forSlot: bin) }
    }

    func clearBin(_ bin: Int) {
        guard var model = selectedModel, !runEngine.phase.isActive else { return }
        for i in model.headstamps.indices where model.headstamps[i].slotAssignment == bin {
            model.headstamps[i].slotAssignment = nil
        }
        updateModel(model)
        runEngine.resetCount(forSlot: bin)
    }

    /// Routing for a run: bindings plus the default and per-bin floors (in-range bins only).
    func runSettings(for model: HeadstampModel) -> RunSettings {
        let floors = model.binFloors.filter { $0.key > 0 && $0.key < serial.config.slotCount }
        let bindings = runBindings(for: model)
        let used = Set(bindings.values)
        let empty = runConfig.autoFillEmptyBins
            ? Array(1..<max(1, serial.config.slotCount)).filter { !used.contains($0) } : []
        return RunSettings(bindings: bindings,
                           confidenceFloor: Double(runConfig.confidenceFloor) / 100,
                           binFloors: floors.mapValues { Double($0) / 100 },
                           autoFillBins: empty)
    }

    /// Floor (percent) for `bin` on the selected model: its own, or the run's default.
    func floor(forBin bin: Int) -> Int {
        guard bin > 0, let model = selectedModel else { return runConfig.confidenceFloor }
        return model.floor(forBin: bin, default: runConfig.confidenceFloor)
    }

    func hasOwnFloor(_ bin: Int) -> Bool { selectedModel?.binFloors[bin] != nil }

    /// Sets `bin`'s own floor (percent); nil makes it follow the default again.
    func setFloor(_ percent: Int?, forBin bin: Int) {
        guard bin > 0, var model = selectedModel, !runEngine.phase.isActive else { return }
        model.binFloors[bin] = percent.map { min(95, max(10, $0)) }
        updateModel(model)
    }

    func headstamps(inBin bin: Int) -> [Headstamp] {
        (selectedModel?.headstamps ?? [])
            .filter { $0.slotAssignment == bin }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func startRun() {
        guard runBlocker == nil, let model = selectedModel, let link = serial.link else { return }
        let v2 = model.isV2
        captureMode.locator = v2 ? locator(for: model) : nil
        ml.classifier.configure(classifierSettings(for: model))
        let rig = serial.imageProcessingConfig
        let processing = model.processing
        let processor = imageProcessor
        let storage = storage
        let led = serial.config.ledBrightness
        // Saves a run case for Review: unsure ones to "To review", confident ones to "To confirm".
        let saveRunCase: @Sendable (CaptureFrame, Classification, Bool) -> Void = { frame, result, toConfirm in
            Task.detached(priority: .utility) {
                if v2 {
                    // Save the raw canonical crop + metadata, so Review can relabel it as training data.
                    guard let capture = frame.capture, let crop = capture.rawCrop,
                          var meta = capture.metadata(ledLevel: led) else { return }
                    meta.prediction = result.label
                    meta.predictionConfidence = result.confidence
                    storage.saveUnclassifiedRaw(crop, metadata: meta, in: model, toConfirm: toConfirm)
                } else if let prepared = processor.prepareCase(from: frame.image, rig: rig, processing: processing) {
                    // Legacy: save the processed crop (what the model saw).
                    storage.saveUnclassifiedImage(prepared.image, prediction: result.label,
                                                  confidence: result.confidence, in: model, toConfirm: toConfirm)
                }
            }
        }
        runEngine.onLowConfidence = { frame, result in saveRunCase(frame, result, false) }
        runEngine.onAutoAssigned = { [weak self] label, bin in self?.autoAssigned(label, to: bin) }
        // Confident cases of headstamps still short of photos: collect up to what each one needs.
        confirmQuota = runConfig.collectConfident ? confirmShortfall(for: model) : [:]
        let settings = runSettings(for: model)
        runEngine.onClassified = { [weak self] frame, result, slot in
            var extra: [String: Any] = ["slot": slot]
            if let result { extra["confidence"] = result.confidence }
            self?.recordRawFrame(frame.image, label: result.map { "pred-\($0.label)" } ?? "empty", source: "run", extra: extra)
            guard let self, let result, !settings.slot(for: result).lowConfidence,
                  let left = self.confirmQuota[result.label], left > 0 else { return }
            self.confirmQuota[result.label] = left - 1
            saveRunCase(frame, result, true)
        }
        let pause = Self.pause(forSpeed: runConfig.speed)
        // Resume from what manual commands (e.g. Sort While Training) left on the wheel,
        // if that's more recent than the last run.
        var resume: SorterPipeline?
        if let manualAt = serial.manualPipelineUpdatedAt,
           runEngine.pipelineUpdatedAt.map({ manualAt > $0 }) ?? true {
            resume = serial.manualPipeline.resumedForRun()
        }
        var runSettings = settings
        runSettings.interCyclePause = pause
        runSettings.settleDelay = .milliseconds(serial.config.feedSettleDelay)
        runSettings.useBrassSensor = serial.config.useBrassSensor
        runEngine.start(link: link, settings: runSettings, resumingFrom: resume)
    }

    func stopRun() {
        runEngine.stop()
    }

    // MARK: - Pipeline v2 helpers

    /// The case locator for a model: tight size window once calibrated, wide search before.
    func locator(for model: HeadstampModel?) -> CaseLocator {
        CaseLocator(config: model?.calibration?.locatorConfig ?? LocatorConfig())
    }

    /// Adds a confident capture toward a model's automatic calibration; calibrates at 10 samples.
    func calibrationUpdated(_ model: HeadstampModel, with capture: CaseCapture) -> HeadstampModel {
        guard model.isV2, model.calibration == nil, capture.verdict == .present, let rim = capture.location.rim else {
            return model
        }
        var model = model
        model.calibrationSamples.append(CalibrationSample(rimRadius: rim.r, primerRatio: capture.location.primerRatio,
                                                          contrast: capture.location.contrast))
        if model.calibrationSamples.count >= Calibrator.samplesNeeded,
           let calibration = Calibrator.calibrate(model.calibrationSamples, cameraModel: camera.config.modelID) {
            model.calibration = calibration
            model.calibrationSamples = []
        }
        return model
    }

    /// The image Review shows (and predicts on): v2 raw crops are rendered as the model sees them.
    func reviewImage(at url: URL, for model: HeadstampModel) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        guard model.isV2 else { return image }
        let meta = CaptureMetadata.read(from: url)
        return CaseRenderer.shared.render(image, settings: model.activeRender, primerRatio: meta?.primerRatio,
                                          calibratedPrimerRatio: model.calibration?.primerRatio,
                                          faceLuma: meta?.faceLuma) ?? image
    }

    /// Run speed 1–100 → pause between cases (100 = none, 1 ≈ 2 s).
    static func pause(forSpeed speed: Int) -> Duration {
        .milliseconds(max(0, 100 - speed) * 20)
    }

    // MARK: - Bins from the last run's catch-all

    struct BinChange: Identifiable, Hashable {
        var id: Int { bin }
        let bin: Int
        let oldHeadstamp: String?
        let newHeadstamp: String
        let count: Int
    }

    /// Suggested next run: the most common headstamps in the catch-all tray (confident cases
    /// with no bin, since it was last emptied), most common → bin 1, for every bin.
    func proposedBinReplacement() -> [BinChange] {
        guard let model = selectedModel else { return [] }
        let bound = Set(model.headstamps.filter { $0.slotAssignment != nil }.map(\.name))
        let known = Set(model.headstamps.map(\.name))
        let candidates = runEngine.catchAllCounts
            .filter { known.contains($0.key) && !bound.contains($0.key) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        let bins = Array(1..<max(1, serial.config.slotCount))
        return zip(bins, candidates).map { bin, candidate in
            BinChange(bin: bin,
                      oldHeadstamp: {
                          let names = model.headstamps.filter { $0.slotAssignment == bin }.map(\.name).sorted()
                          return names.isEmpty ? nil : names.joined(separator: ", ")
                      }(),
                      newHeadstamp: candidate.key,
                      count: candidate.value)
        }
    }

    func applyBinReplacement(_ changes: [BinChange]) {
        guard !runEngine.phase.isActive, var model = selectedModel, !changes.isEmpty else { return }
        let bins = Set(changes.map(\.bin))
        for i in model.headstamps.indices {
            if let slot = model.headstamps[i].slotAssignment, bins.contains(slot) {
                model.headstamps[i].slotAssignment = nil
            }
        }
        for change in changes {
            if let i = model.headstamps.firstIndex(where: { $0.name == change.newHeadstamp }) {
                model.headstamps[i].slotAssignment = change.bin
            }
        }
        updateModel(model)
        // New assignment = fresh tray: those bins count from zero.
        for change in changes { runEngine.resetCount(forSlot: change.bin) }
    }

    func showError(_ message: String) {
        errorMessage = message
        showError = true
    }
}
