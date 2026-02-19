//
//  StorageManager.swift
//  AICaseSorter
//

import Foundation
import AppKit

class StorageManager {
    private let fileManager = FileManager.default
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private var appSupportURL: URL {
        let url = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return url.appendingPathComponent("AICaseSorter", isDirectory: true)
    }

    var modelsDirectory: URL { appSupportURL.appendingPathComponent("Models", isDirectory: true) }
    private var modelsURL: URL { appSupportURL.appendingPathComponent("models.json") }
    private var imageProcessingConfigURL: URL { appSupportURL.appendingPathComponent("imageProcessingConfig.json") }

    init() {
        encoder.outputFormatting = .prettyPrinted
        try? fileManager.createDirectory(at: appSupportURL, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
    }

    func loadModels() -> [HeadstampModel] {
        guard let data = try? Data(contentsOf: modelsURL) else { return [] }
        return (try? decoder.decode([HeadstampModel].self, from: data)) ?? []
    }

    func saveModels(_ models: [HeadstampModel]) {
        guard let data = try? encoder.encode(models) else { return }
        try? data.write(to: modelsURL)
    }
    
    func loadImageProcessingConfig() -> ImageProcessingConfig {
        print("Loading image processing config from: \(imageProcessingConfigURL.path)")
        guard let data = try? Data(contentsOf: imageProcessingConfigURL) else {
            print("No saved config found, using defaults")
            return ImageProcessingConfig()
        }
        if let config = try? decoder.decode(ImageProcessingConfig.self, from: data) {
            print("Loaded config: circleX=\(config.circleX), circleY=\(config.circleY), radius=\(config.circleRadius)")
            return config
        }
        print("Failed to decode config")
        return ImageProcessingConfig()
    }
    
    func saveImageProcessingConfig(_ config: ImageProcessingConfig) {
        print("Saving image processing config to: \(imageProcessingConfigURL.path)")
        print("Values: circleX=\(config.circleX), circleY=\(config.circleY), radius=\(config.circleRadius)")
        guard let data = try? encoder.encode(config) else {
            print("Failed to encode config")
            return
        }
        do {
            try data.write(to: imageProcessingConfigURL)
            print("Config saved successfully")
        } catch {
            print("Failed to save config: \(error)")
        }
    }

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

    func saveImage(_ image: CGImage, for headstamp: Headstamp, in model: HeadstampModel) -> URL? {
        createHeadstampDirectory(for: headstamp, in: model)
        let dir = getHeadstampDirectory(for: headstamp, in: model)
        let filename = "\(UUID().uuidString).png"
        let url = dir.appendingPathComponent(filename)

        let nsImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        guard let tiffData = nsImage.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData),
              let pngData = bitmap.representation(using: .png, properties: [:]) else {
            return nil
        }

        try? pngData.write(to: url)
        return url
    }

    func deleteModelFiles(_ model: HeadstampModel) {
        let dir = getModelDirectory(for: model)
        try? fileManager.removeItem(at: dir)
    }

    func countImages(for headstamp: Headstamp, in model: HeadstampModel) -> Int {
        let dir = getHeadstampDirectory(for: headstamp, in: model)
        guard let contents = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return 0
        }
        return contents.filter { $0.pathExtension.lowercased() == "png" }.count
    }

    func listImages(for headstamp: Headstamp, in model: HeadstampModel) -> [URL] {
        let dir = getHeadstampDirectory(for: headstamp, in: model)
        guard let contents = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey]) else {
            return []
        }
        return contents
            .filter { $0.pathExtension.lowercased() == "png" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: - Unclassified Images

    func getUnclassifiedDirectory(for model: HeadstampModel) -> URL {
        getImagesDirectory(for: model).appendingPathComponent("_unclassified", isDirectory: true)
    }

    func saveUnclassifiedImage(_ image: CGImage, prediction: String, confidence: Double, in model: HeadstampModel) -> URL? {
        let dir = getUnclassifiedDirectory(for: model)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

        let confidencePercent = Int(confidence * 100)
        let filename = "\(UUID().uuidString)__\(prediction)__\(confidencePercent).png"
        let url = dir.appendingPathComponent(filename)

        let nsImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        guard let tiffData = nsImage.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData),
              let pngData = bitmap.representation(using: .png, properties: [:]) else {
            return nil
        }

        try? pngData.write(to: url)
        return url
    }

    func listUnclassifiedImages(in model: HeadstampModel) -> [URL] {
        let dir = getUnclassifiedDirectory(for: model)
        guard let contents = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        return contents
            .filter { $0.pathExtension.lowercased() == "png" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func clearUnclassifiedImages(in model: HeadstampModel) {
        let dir = getUnclassifiedDirectory(for: model)
        guard let contents = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for file in contents {
            try? fileManager.removeItem(at: file)
        }
    }

    func moveImage(at url: URL, toHeadstamp destination: Headstamp, in model: HeadstampModel) -> Bool {
        let destDir = getHeadstampDirectory(for: destination, in: model)
        try? fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)
        let destURL = destDir.appendingPathComponent(url.lastPathComponent)
        do {
            try fileManager.moveItem(at: url, to: destURL)
            return true
        } catch {
            return false
        }
    }
}
