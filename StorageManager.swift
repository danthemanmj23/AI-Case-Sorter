//
//  StorageManager.swift
//  AICaseSorter
//
//  On-disk layout (~/Library/Application Support/AICaseSorter):
//    models.json, settings.json, imageProcessingConfig.json
//    Backups/            rolling copies of the JSON files (last 10 of each)
//    Models/<uuid>/      model.mlmodel + Images/<headstamp>/*.png (+ _unclassified/)
//
//  JSON writes are atomic and the previous file is backed up first. A file
//  that fails to decode is copied aside and never silently overwritten.
//

import SorterKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated final class StorageManager: Sendable {
    private var fileManager: FileManager { .default }

    var appSupportURL: URL {
        let url = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return url.appendingPathComponent("AICaseSorter", isDirectory: true)
    }

    var modelsDirectory: URL { appSupportURL.appendingPathComponent("Models", isDirectory: true) }
    var backupsDirectory: URL { appSupportURL.appendingPathComponent("Backups", isDirectory: true) }
    private var modelsURL: URL { appSupportURL.appendingPathComponent("models.json") }
    private var settingsURL: URL { appSupportURL.appendingPathComponent("settings.json") }
    private var imageProcessingConfigURL: URL { appSupportURL.appendingPathComponent("imageProcessingConfig.json") }

    static let modelFileName = "model.mlmodel"
    /// Recent backups kept per file, plus the first backup of each of the last 30 days.
    static let maxBackups = 20
    static let dailyBackupDays = 30
    /// Skip a routine backup if the newest one is younger than this (Save & Next saves often).
    static let backupMinInterval: TimeInterval = 120

    init() {
        try? fileManager.createDirectory(at: appSupportURL, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
    }

    // MARK: - JSON files

    enum LoadError: LocalizedError {
        case unreadable(file: String, savedCopy: URL, underlying: any Error)
        var errorDescription: String? {
            switch self {
            case .unreadable(let file, let copy, let error):
                return "\(file) could not be read (\(error.localizedDescription)). A copy was saved to \(copy.path)."
            }
        }
    }

    /// Loads models. Missing file → []. Undecodable file → copied aside, then throws.
    func loadModels() throws -> [HeadstampModel] {
        try load([HeadstampModel].self, from: modelsURL, default: [])
    }

    func saveModels(_ models: [HeadstampModel]) throws {
        try save(models, to: modelsURL)
    }

    func loadSettings() throws -> AppSettings {
        try load(AppSettings.self, from: settingsURL, default: AppSettings())
    }

    func saveSettings(_ settings: AppSettings) throws {
        try save(settings, to: settingsURL)
    }

    func loadImageProcessingConfig() throws -> ImageProcessingConfig {
        try load(ImageProcessingConfig.self, from: imageProcessingConfigURL, default: ImageProcessingConfig())
    }

    func saveImageProcessingConfig(_ config: ImageProcessingConfig) throws {
        try save(config, to: imageProcessingConfigURL)
    }

    private func load<T: Decodable>(_ type: T.Type, from url: URL, default fallback: T) throws -> T {
        guard fileManager.fileExists(atPath: url.path) else { return fallback }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            let copy = backupsDirectory.appendingPathComponent(
                "\(url.deletingPathExtension().lastPathComponent)-unreadable-\(Self.timestamp()).json")
            try? fileManager.copyItem(at: url, to: copy)
            throw LoadError.unreadable(file: url.lastPathComponent, savedCopy: copy, underlying: error)
        }
    }

    private func save<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        if let existing = try? Data(contentsOf: url), existing == data { return }
        backUp(url)
        try data.write(to: url, options: .atomic)
    }

    private func backUp(_ url: URL) {
        guard fileManager.fileExists(atPath: url.path) else { return }
        let stem = url.deletingPathExtension().lastPathComponent
        func routineBackups() -> [URL] {
            let all = (try? fileManager.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: [.creationDateKey])) ?? []
            return all
                .filter { $0.lastPathComponent.hasPrefix("\(stem)-") && !$0.lastPathComponent.contains("-unreadable-") }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }  // newest first (timestamped names)
        }
        if let newest = routineBackups().first,
           let created = try? newest.resourceValues(forKeys: [.creationDateKey]).creationDate,
           Date().timeIntervalSince(created) < Self.backupMinInterval {
            return
        }
        let copy = backupsDirectory.appendingPathComponent("\(stem)-\(Self.timestamp()).json")
        try? fileManager.copyItem(at: url, to: copy)
        // Keep the newest `maxBackups`, plus the oldest backup of each recent day.
        let backups = routineBackups()
        var keep = Set(backups.prefix(Self.maxBackups))
        var seenDays = Set<String>()
        for backup in backups.reversed() {  // oldest first
            let day = String(backup.lastPathComponent.dropFirst(stem.count + 1).prefix(8))  // yyyyMMdd
            if seenDays.insert(day).inserted, seenDays.count <= Self.dailyBackupDays { keep.insert(backup) }
        }
        for old in backups where !keep.contains(old) { try? fileManager.removeItem(at: old) }
    }

    private static func timestamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return f.string(from: Date())
    }

    // MARK: - Directories

    func getModelDirectory(for model: HeadstampModel) -> URL {
        modelsDirectory.appendingPathComponent(model.id.uuidString, isDirectory: true)
    }

    func getImagesDirectory(for model: HeadstampModel) -> URL {
        getModelDirectory(for: model).appendingPathComponent("Images", isDirectory: true)
    }

    func getHeadstampDirectory(for headstamp: Headstamp, in model: HeadstampModel) -> URL {
        getImagesDirectory(for: model).appendingPathComponent(headstamp.name, isDirectory: true)
    }

    func createModelDirectories(for model: HeadstampModel) {
        try? fileManager.createDirectory(at: getModelDirectory(for: model), withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: getImagesDirectory(for: model), withIntermediateDirectories: true)
    }

    func createHeadstampDirectory(for headstamp: Headstamp, in model: HeadstampModel) {
        let dir = getHeadstampDirectory(for: headstamp, in: model)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func deleteModelFiles(_ model: HeadstampModel) {
        try? fileManager.removeItem(at: getModelDirectory(for: model))
    }

    // MARK: - Trained model files

    /// The trained model file for `model`, if it exists. Handles both the new
    /// relative path and older absolute paths.
    func trainedModelURL(for model: HeadstampModel) -> URL? {
        guard let path = model.trainedModelPath, !path.isEmpty else { return nil }
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path)
                                      : getModelDirectory(for: model).appendingPathComponent(path)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    func newTrainedModelURL(for model: HeadstampModel) -> URL {
        getModelDirectory(for: model).appendingPathComponent(Self.modelFileName)
    }

    // MARK: - Images

    @discardableResult
    func saveImage(_ image: CGImage, for headstamp: Headstamp, in model: HeadstampModel) -> URL? {
        createHeadstampDirectory(for: headstamp, in: model)
        let url = getHeadstampDirectory(for: headstamp, in: model).appendingPathComponent("\(UUID().uuidString).png")
        return Self.writePNG(image, to: url) ? url : nil
    }

    /// Writes a PNG with ImageIO (safe off the main thread).
    static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg"]

    func countImages(for headstamp: Headstamp, in model: HeadstampModel) -> Int {
        listImages(for: headstamp, in: model).count
    }

    func listImages(for headstamp: Headstamp, in model: HeadstampModel) -> [URL] {
        listImages(in: getHeadstampDirectory(for: headstamp, in: model))
    }

    private func listImages(in dir: URL) -> [URL] {
        guard let contents = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        return contents
            .filter { Self.imageExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Sets every headstamp's `imageCount` from what is actually on disk, and
    /// `imageCountAtLastTraining` from the files that existed when it was trained.
    func reconcileImageCounts(_ model: HeadstampModel) -> HeadstampModel {
        var model = model
        var trainedCount = 0
        let cutoff = model.lastTrainedDate?.addingTimeInterval(1)
        for i in model.headstamps.indices {
            let files = listImages(for: model.headstamps[i], in: model)
            model.headstamps[i].imageCount = files.count
            if let cutoff {
                // Moved files (e.g. reassigned in Review) keep their creation date, so use
                // the later of created / added-to-folder.
                trainedCount += files.filter {
                    let v = try? $0.resourceValues(forKeys: [.creationDateKey, .addedToDirectoryDateKey])
                    let date = max(v?.creationDate ?? .distantPast, v?.addedToDirectoryDate ?? .distantPast)
                    return date <= cutoff
                }.count
            }
        }
        if cutoff != nil { model.imageCountAtLastTraining = trainedCount }
        return model
    }

    /// Training data: label → image files, for headstamps that belong to the model.
    /// Folders starting with `_` (e.g. `_unclassified`) or `.` and folders for
    /// headstamps no longer in the model are excluded.
    func trainingFiles(for model: HeadstampModel) -> [String: [URL]] {
        var files: [String: [URL]] = [:]
        for headstamp in model.headstamps where !headstamp.name.hasPrefix("_") && !headstamp.name.hasPrefix(".") {
            let images = listImages(for: headstamp, in: model)
            if !images.isEmpty { files[headstamp.name] = images }
        }
        return files
    }

    /// Image folders on disk that don't match any headstamp in the model (ignored by training).
    func orphanImageFolders(for model: HeadstampModel) -> [String] {
        let known = Set(model.headstamps.map(\.name))
        let dirs = (try? fileManager.contentsOfDirectory(at: getImagesDirectory(for: model), includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return dirs
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent)
            .filter { !$0.hasPrefix("_") && !$0.hasPrefix(".") && !known.contains($0) }
            .sorted()
    }

    // MARK: - Headstamp folders

    /// Renames a headstamp's photo folder. Throws if the target name already has a folder.
    func renameHeadstampFolder(from oldName: String, to newName: String, in model: HeadstampModel) throws {
        let images = getImagesDirectory(for: model)
        let old = images.appendingPathComponent(oldName, isDirectory: true)
        let new = images.appendingPathComponent(newName, isDirectory: true)
        guard fileManager.fileExists(atPath: old.path) else { return }
        try fileManager.moveItem(at: old, to: new)
    }

    /// Moves every photo of `source` into `target`'s folder (renaming on collisions), then removes
    /// the empty source folder. Returns how many photos moved.
    @discardableResult
    func mergeHeadstampPhotos(from source: Headstamp, into target: Headstamp, in model: HeadstampModel) -> Int {
        var moved = 0
        for url in listImages(for: source, in: model) where moveImage(at: url, toHeadstamp: target, in: model) != nil {
            moved += 1
        }
        let dir = getHeadstampDirectory(for: source, in: model)
        if (try? fileManager.contentsOfDirectory(atPath: dir.path))?.isEmpty ?? false {
            try? fileManager.removeItem(at: dir)
        }
        return moved
    }

    /// Moves a headstamp's photo folder to the Trash (recoverable).
    func trashHeadstampFolder(_ headstamp: Headstamp, in model: HeadstampModel) {
        let dir = getHeadstampDirectory(for: headstamp, in: model)
        guard fileManager.fileExists(atPath: dir.path) else { return }
        try? fileManager.trashItem(at: dir, resultingItemURL: nil)
    }

    // MARK: - Pipeline v2 (raw canonical crops with embedded metadata)

    @discardableResult
    func saveRawCase(_ crop: CGImage, metadata: CaptureMetadata, for headstamp: Headstamp, in model: HeadstampModel) -> URL? {
        createHeadstampDirectory(for: headstamp, in: model)
        let url = getHeadstampDirectory(for: headstamp, in: model).appendingPathComponent("\(UUID().uuidString).png")
        return metadata.writePNG(crop, to: url) ? url : nil
    }

    @discardableResult
    func saveUnclassifiedRaw(_ crop: CGImage, metadata: CaptureMetadata, in model: HeadstampModel,
                             toConfirm: Bool = false) -> URL? {
        let dir = toConfirm ? getConfirmDirectory(for: model) : getUnclassifiedDirectory(for: model)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let prediction = metadata.prediction ?? "unknown"
        let percent = Int((metadata.predictionConfidence ?? 0) * 100)
        let url = dir.appendingPathComponent("\(UUID().uuidString)__\(prediction)__\(percent).png")
        return metadata.writePNG(crop, to: url) ? url : nil
    }

    // MARK: - Unclassified Images

    func getUnclassifiedDirectory(for model: HeadstampModel) -> URL {
        getImagesDirectory(for: model).appendingPathComponent("_unclassified", isDirectory: true)
    }

    @discardableResult
    func saveUnclassifiedImage(_ image: CGImage, prediction: String, confidence: Double, in model: HeadstampModel,
                               toConfirm: Bool = false) -> URL? {
        let dir = toConfirm ? getConfirmDirectory(for: model) : getUnclassifiedDirectory(for: model)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let confidencePercent = Int(confidence * 100)
        let url = dir.appendingPathComponent("\(UUID().uuidString)__\(prediction)__\(confidencePercent).png")
        return Self.writePNG(image, to: url) ? url : nil
    }

    func listUnclassifiedImages(in model: HeadstampModel) -> [URL] {
        listImages(in: getUnclassifiedDirectory(for: model))
    }

    func clearUnclassifiedImages(in model: HeadstampModel) {
        for file in listUnclassifiedImages(in: model) {
            try? fileManager.removeItem(at: file)
        }
    }

    // MARK: - To Confirm (confident run cases of headstamps still short of photos)

    /// Same file naming as `_unclassified`; ignored by training until filed under a headstamp.
    func getConfirmDirectory(for model: HeadstampModel) -> URL {
        getImagesDirectory(for: model).appendingPathComponent("_confirm", isDirectory: true)
    }

    func listConfirmImages(in model: HeadstampModel) -> [URL] {
        listImages(in: getConfirmDirectory(for: model))
    }

    func clearConfirmImages(in model: HeadstampModel) {
        for file in listConfirmImages(in: model) {
            try? fileManager.removeItem(at: file)
        }
    }

    /// Prediction and confidence from a run-case filename ("<uuid>__<prediction>__<percent>.png").
    static func runCaseGuess(_ url: URL) -> (prediction: String, confidence: Double?)? {
        let parts = url.deletingPathExtension().lastPathComponent.components(separatedBy: "__")
        guard parts.count >= 3 else { return nil }
        return (parts[1], Int(parts[2]).map { Double($0) / 100 })
    }

    /// Moves a photo into `destination`'s folder (renaming on a collision). Returns where it landed.
    @discardableResult
    func moveImage(at url: URL, toHeadstamp destination: Headstamp, in model: HeadstampModel) -> URL? {
        let destDir = getHeadstampDirectory(for: destination, in: model)
        try? fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)
        var destURL = destDir.appendingPathComponent(url.lastPathComponent)
        if fileManager.fileExists(atPath: destURL.path) {
            destURL = destDir.appendingPathComponent("\(UUID().uuidString).\(url.pathExtension)")
        }
        do {
            try fileManager.moveItem(at: url, to: destURL)
            return destURL
        } catch {
            return nil
        }
    }
}
