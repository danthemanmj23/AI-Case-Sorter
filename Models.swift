//
//  Models.swift
//  AICaseSorter
//

import Foundation

// MARK: - Cartridge

struct Cartridge: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var modelIds: [UUID]
    var createdDate: Date

    init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
        self.modelIds = []
        self.createdDate = Date()
    }
}

// MARK: - HeadstampModel

struct HeadstampModel: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var cartridgeId: UUID?
    var processingMode: ProcessingMode
    var primerMaskMode: PrimerMaskMode
    var primerMaskRadius: Int
    var useDeepLearning: Bool
    var headstamps: [Headstamp]
    var trainedModelPath: String?
    var lastTrainedDate: Date?
    var trainingAccuracy: Double?
    var createdDate: Date

    // Processing settings
    var blurSize: Int
    var blurAmount: Int
    var threshold: Int

    init(id: UUID = UUID(), name: String, cartridgeId: UUID? = nil) {
        self.id = id
        self.name = name
        self.cartridgeId = cartridgeId
        self.processingMode = .color
        self.primerMaskMode = .normal
        self.primerMaskRadius = 130
        self.useDeepLearning = true
        self.headstamps = []
        self.createdDate = Date()
        self.blurSize = 30
        self.blurAmount = 3
        self.threshold = 128
    }

    var isTrained: Bool { trainedModelPath != nil }
    var totalImageCount: Int { headstamps.reduce(0) { $0 + $1.imageCount } }

    mutating func addHeadstamp(_ headstamp: Headstamp) {
        headstamps.append(headstamp)
    }
}

// MARK: - Headstamp

struct Headstamp: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var modelId: UUID
    var imageCount: Int
    var slotAssignment: Int?

    init(id: UUID = UUID(), name: String, modelId: UUID) {
        self.id = id
        self.name = name
        self.modelId = modelId
        self.imageCount = 0
    }

    mutating func incrementImageCount() {
        imageCount += 1
    }
}

// MARK: - Enums

enum ProcessingMode: String, Codable, CaseIterable, Identifiable {
    case color = "Color"
    case grayscaleBlur = "Grayscale Blur"
    case blackAndWhite = "Black & White"
    case edgesOnly = "Edges Only"

    var id: String { rawValue }
}

enum PrimerMaskMode: String, Codable, CaseIterable, Identifiable {
    case normal = "Normal"
    case maskPrimer = "Mask Primer"
    case primerOnly = "Primer Only"

    var id: String { rawValue }
}

enum DetectionMode: String, Codable, CaseIterable, Identifiable {
    case automatic = "Automatic"
    case manual = "Manual"
    case hybrid = "Hybrid"

    var id: String { rawValue }
}

enum RunMode: String, Codable, CaseIterable, Identifiable {
    case singleHighest = "Single Image Highest Confidence"
    case multiHighest = "Multi-Image Highest Confidence"
    case highestAverage = "Highest Average Confidence"
    case popularHighestAverage = "Popular Highest Average"

    var id: String { rawValue }
}

enum ButtonMode: String, Codable, CaseIterable, Identifiable {
    case standard = "Standard"
    case addFeed = "Add → Feed"
    case feedAddFeedSaveAddFeed = "Feed, Add, Feed, Save, Add, Feed"
    case saveAdd = "Save, Add"
    case saveAddFeed = "Save, Add, Feed"

    var id: String { rawValue }
}

enum BoardVersion: String, Codable {
    case v1_6 = "v1.6"
    case v1_7 = "v1.7"
    case unknown = "Unknown"

    var supportsStallGuard: Bool { self == .v1_7 }
}

enum ConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case error(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

enum PredictionMode: String, Codable, CaseIterable, Identifiable {
    case singleImage = "Single Image"
    case multiImage = "Multi-Image"

    var id: String { rawValue }
}

// MARK: - Configurations

struct HardwareConfig: Codable {
    // Basic speeds
    var feedSpeed: Int = 90
    var sortSpeed: Int = 94
    var fanSpeed: Int = 50
    var ledBrightness: Int = 200

    // Feed motor settings
    var feedCycleSteps: Int = 60
    var feedHomingOffset: Int = 5

    // Sort motor settings
    var slotStepInc: Int = 20
    var sortHomingOffset: Int = 0
    var slotCount: Int = 8

    // Timing settings
    var slotDropDelay: Int = 550  // ms
    var notificationDelay: Int = 120  // ms
    var motorStandby: Int = 0  // seconds

    var initializeOnStartup: Bool = false
}

struct CameraConfig: Codable {
    var deviceId: String?
    var resolutionWidth: Int = 640
    var resolutionHeight: Int = 480
}

struct ImageProcessingConfig: Codable {
    var enabled: Bool = false
    var rotations: Int = 1
    var detectionMode: DetectionMode = .automatic
    var scanPrecision: Int = 4
    var scanSensitivity: Double = 3.0
    var cropPadding: Int = 10
    var bgCliff: Int = 0
    var processingMode: ProcessingMode = .color

    // Manual/Hybrid circle detection
    var circleX: Double = 320
    var circleY: Double = 240
    var circleRadius: Double = 150
}

struct RunConfig: Codable {
    var speed: Int = 100
    var confidenceFloor: Int = 30
    var runMode: RunMode = .singleHighest
    var packageMode: Bool = false
    var autoSelectTrays: Bool = false
    var sampleRotations: Int = 3
    var processingMode: RunProcessingMode = .serial
}

enum RunProcessingMode: String, Codable, CaseIterable, Identifiable {
    case serial = "Serial"
    case parallel = "Parallel"

    var id: String { rawValue }
}

struct TrainConfig: Codable {
    var sortWhileTraining: Bool = false
    var skipPrediction: Bool = false
    var buttonMode: ButtonMode = .standard
    var addImagesOnClick: Bool = false
}
