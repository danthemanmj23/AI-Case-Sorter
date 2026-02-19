//
//  Models.swift
//  AICaseSorter
//

import Foundation

// MARK: - HeadstampModel

struct HeadstampModel: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var processingMode: ProcessingMode
    var primerMaskMode: PrimerMaskMode
    var primerMaskRadius: Int
    var useDeepLearning: Bool
    var headstamps: [Headstamp]
    var trainedModelPath: String?
    var lastTrainedDate: Date?
    var trainingAccuracy: Double?
    var imageCountAtLastTraining: Int?
    var createdDate: Date

    // Processing settings
    var blurSize: Int
    var blurAmount: Int
    var threshold: Int

    // Hashable/Equatable by id only — prevents picker tag mismatches
    // when model fields change (e.g., after training)
    static func == (lhs: HeadstampModel, rhs: HeadstampModel) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
        self.processingMode = .color
        self.primerMaskMode = .normal
        self.primerMaskRadius = 35  // Percentage of brass radius (primer is ~30-40%)
        self.useDeepLearning = true
        self.headstamps = []
        self.createdDate = Date()
        self.blurSize = 30
        self.blurAmount = 3
        self.threshold = 128
    }

    var isTrained: Bool { trainedModelPath != nil }
    var totalImageCount: Int { headstamps.reduce(0) { $0 + $1.imageCount } }
    var untrainedImageCount: Int {
        guard let lastCount = imageCountAtLastTraining else { return 0 }
        return max(0, totalImageCount - lastCount)
    }
    var hasUntrainedImages: Bool { untrainedImageCount > 0 }

    mutating func addHeadstamp(_ headstamp: Headstamp) {
        // Prevent duplicates (case-insensitive)
        guard !headstamps.contains(where: { $0.name.lowercased() == headstamp.name.lowercased() }) else { return }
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

    static func == (lhs: Headstamp, rhs: Headstamp) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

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

    var id: String { rawValue }
}

enum BoardVersion: String, Codable {
    case v1_6 = "v1.6"
    case v1_7 = "v1.7"
    case unknown = "Unknown"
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

struct RunConfig: Codable {
    var speed: Int = 100
    var confidenceFloor: Int = 30
    var processingMode: RunProcessingMode = .serial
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
    var feedSettleDelay: Int = 500  // ms to wait after feed before capture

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
    var cropPadding: Int = 10
    var bgCliff: Int = 0
    var processingMode: ProcessingMode = .color

    // Manual circle detection
    var circleX: Double = 320
    var circleY: Double = 240
    var circleRadius: Double = 150

    // Auto-detection settings
    var brightnessThreshold: Int = 0  // 0 = adaptive (Otsu's method), >0 = fixed threshold
    var expectedBrassRadius: Double = 175

    // Primer mask settings (size as percentage of brass radius)
    var primerMaskRadius: Int = 35
}

enum RunProcessingMode: String, Codable, CaseIterable, Identifiable {
    case serial = "Serial"
    case parallel = "Parallel"

    var id: String { rawValue }
}

struct TrainConfig: Codable {
    var sortWhileTraining: Bool = false
    var skipPrediction: Bool = false
}
