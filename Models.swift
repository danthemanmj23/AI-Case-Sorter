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
    var feedSpeed: Int = 50
    var sortSpeed: Int = 50
    var feedStepCount: Int = 70
    var sortStepCount: Int = 20
    var feedHomingOffset: Int = 5
    var sortHomingOffset: Int = 0
    var fanSpeed: Int = 50
    var ledBrightness: Int = 128
}

struct CameraConfig: Codable {
    var deviceId: String?
    var resolutionWidth: Int = 1920
    var resolutionHeight: Int = 1080
}

struct ProcessingConfig: Codable {
    var circleRadius: Double = 100
    var cropPadding: Double = 10
    var rotationCount: Int = 8
}
