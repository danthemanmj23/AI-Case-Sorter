//
//  Models.swift
//  SorterKit
//
//  Persisted app data types. Decoding is tolerant: every field except `id`
//  falls back to its default when missing or malformed, so adding fields never
//  makes an existing models.json / settings.json undecodable.
//

import Foundation

// MARK: - Tolerant decoding helper

extension KeyedDecodingContainer {
    /// Decodes `key` if present and well-formed, otherwise returns `fallback`.
    func value<T: Decodable>(_ key: Key, default fallback: @autoclosure () -> T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback()
    }
}

// MARK: - HeadstampModel

public struct HeadstampModel: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    /// Image-processing settings this model's images are captured and classified with.
    public var processingMode: ProcessingMode
    public var primerMaskMode: PrimerMaskMode
    public var primerMaskRadius: Int
    public var headstamps: [Headstamp]
    /// Model file path. New models store a path relative to the model folder;
    /// older data may hold an absolute path. Resolve via `StorageManager`.
    public var trainedModelPath: String?
    public var lastTrainedDate: Date?
    public var trainingAccuracy: Double?
    public var validationAccuracy: Double?
    public var imageCountAtLastTraining: Int?
    public var createdDate: Date

    // Processing settings
    public var blurSize: Int
    public var blurAmount: Int
    public var threshold: Int

    /// True once processing settings were migrated from the old global config.
    public var processingMigrated: Bool

    // MARK: Pipeline v2
    /// 1 = legacy (fixed-radius crop, images stored processed); 2 = located rim, raw canonical crops.
    public var pipelineVersion: Int
    /// v2 render settings being edited (Fine Tuning).
    public var render: RenderSettings
    /// v2 render settings the current trained model was trained with (used by Run/Review).
    public var trainedRender: RenderSettings?
    /// v2 learned case size/look for this model's caliber.
    public var calibration: CaseCalibration?
    /// v2 samples collected toward automatic calibration.
    public var calibrationSamples: [CalibrationSample]

    /// Bin → confidence floor in percent. Bins without an entry use the run's default floor.
    public var binFloors: [Int: Int]

    /// The floor (percent) a case must reach to drop in `bin`.
    public func floor(forBin bin: Int, default fallback: Int) -> Int { binFloors[bin] ?? fallback }

    public var isV2: Bool { pipelineVersion >= 2 }
    /// Settings Run and Review must use (what the model was trained with).
    public var activeRender: RenderSettings { trainedRender ?? render }
    public var needsRetrainForRender: Bool { isTrained && trainedRender != nil && trainedRender != render }

    // Hashable/Equatable by id only — prevents picker tag mismatches
    // when model fields change (e.g., after training)
    public static func == (lhs: HeadstampModel, rhs: HeadstampModel) -> Bool {
        lhs.id == rhs.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    public init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
        self.processingMode = .color
        self.primerMaskMode = .normal
        self.primerMaskRadius = 35  // Percentage of brass radius (primer is ~30-40%)
        self.headstamps = []
        self.createdDate = Date()
        self.blurSize = 30
        self.blurAmount = 3
        self.threshold = 128
        self.processingMigrated = true
        self.pipelineVersion = 2
        self.render = RenderSettings()
        self.calibrationSamples = []
        self.binFloors = [:]
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = HeadstampModel(id: UUID(), name: "")
        id = try c.decode(UUID.self, forKey: .id)
        name = c.value(.name, default: "Untitled")
        processingMode = c.value(.processingMode, default: defaults.processingMode)
        primerMaskMode = c.value(.primerMaskMode, default: defaults.primerMaskMode)
        primerMaskRadius = c.value(.primerMaskRadius, default: defaults.primerMaskRadius)
        // Strict: a malformed headstamp makes the file unreadable (copied aside, app goes
        // read-only) rather than silently dropping the model's headstamps.
        headstamps = try c.decodeIfPresent([Headstamp].self, forKey: .headstamps) ?? []
        trainedModelPath = c.value(.trainedModelPath, default: nil)
        lastTrainedDate = c.value(.lastTrainedDate, default: nil)
        trainingAccuracy = c.value(.trainingAccuracy, default: nil)
        validationAccuracy = c.value(.validationAccuracy, default: nil)
        imageCountAtLastTraining = c.value(.imageCountAtLastTraining, default: nil)
        createdDate = c.value(.createdDate, default: Date())
        blurSize = c.value(.blurSize, default: defaults.blurSize)
        blurAmount = c.value(.blurAmount, default: defaults.blurAmount)
        threshold = c.value(.threshold, default: defaults.threshold)
        processingMigrated = c.value(.processingMigrated, default: false)
        pipelineVersion = c.value(.pipelineVersion, default: 1)
        render = c.value(.render, default: RenderSettings())
        trainedRender = c.value(.trainedRender, default: nil)
        calibration = c.value(.calibration, default: nil)
        calibrationSamples = c.value(.calibrationSamples, default: [])
        binFloors = c.value(.binFloors, default: [:])
    }

    public var isTrained: Bool { trainedModelPath != nil }
    public var totalImageCount: Int { headstamps.reduce(0) { $0 + $1.imageCount } }
    public var untrainedImageCount: Int {
        guard let lastCount = imageCountAtLastTraining else { return 0 }
        return max(0, totalImageCount - lastCount)
    }
    public var hasUntrainedImages: Bool { untrainedImageCount > 0 }

    public mutating func addHeadstamp(_ headstamp: Headstamp) {
        // Prevent duplicates (case-insensitive)
        guard !headstamps.contains(where: { $0.name.lowercased() == headstamp.name.lowercased() }) else { return }
        headstamps.append(headstamp)
    }

    /// The processing settings used for this model's images.
    public var processing: ProcessingSettings {
        get {
            ProcessingSettings(processingMode: processingMode, primerMaskMode: primerMaskMode,
                               primerMaskRadius: primerMaskRadius, blurSize: blurSize,
                               blurAmount: blurAmount, threshold: threshold)
        }
        set {
            processingMode = newValue.processingMode
            primerMaskMode = newValue.primerMaskMode
            primerMaskRadius = newValue.primerMaskRadius
            blurSize = newValue.blurSize
            blurAmount = newValue.blurAmount
            threshold = newValue.threshold
        }
    }
}

/// Per-model image-processing settings (applied after the case is located and cropped).
public struct ProcessingSettings: Codable, Hashable, Sendable {
    public var processingMode: ProcessingMode = .color
    public var primerMaskMode: PrimerMaskMode = .normal
    public var primerMaskRadius: Int = 35
    public var blurSize: Int = 30
    public var blurAmount: Int = 3
    public var threshold: Int = 128

    public init(processingMode: ProcessingMode = .color, primerMaskMode: PrimerMaskMode = .normal,
                primerMaskRadius: Int = 35, blurSize: Int = 30, blurAmount: Int = 3, threshold: Int = 128) {
        self.processingMode = processingMode
        self.primerMaskMode = primerMaskMode
        self.primerMaskRadius = primerMaskRadius
        self.blurSize = blurSize
        self.blurAmount = blurAmount
        self.threshold = threshold
    }
}

// MARK: - Headstamp

public struct Headstamp: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var modelId: UUID
    public var imageCount: Int
    public var slotAssignment: Int?

    public static func == (lhs: Headstamp, rhs: Headstamp) -> Bool {
        lhs.id == rhs.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    public init(id: UUID = UUID(), name: String, modelId: UUID) {
        self.id = id
        self.name = name
        self.modelId = modelId
        self.imageCount = 0
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = c.value(.name, default: "Unnamed")
        modelId = c.value(.modelId, default: UUID())
        imageCount = c.value(.imageCount, default: 0)
        slotAssignment = c.value(.slotAssignment, default: nil)
    }

    public mutating func incrementImageCount() {
        imageCount += 1
    }
}

// MARK: - Enums

public enum ProcessingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case color = "Color"
    case grayscaleBlur = "Grayscale Blur"
    case blackAndWhite = "Black & White"
    case edgesOnly = "Edges Only"

    public var id: String { rawValue }
}

public enum PrimerMaskMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case normal = "Normal"
    case maskPrimer = "Mask Primer"
    case primerOnly = "Primer Only"

    public var id: String { rawValue }
}

public enum DetectionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic = "Automatic"
    case manual = "Manual"

    public var id: String { rawValue }
}

public enum BoardVersion: String, Codable, Sendable {
    case v1_6 = "v1.6"
    case v1_7 = "v1.7"
    case unknown = "Unknown"

    public init(firmware: FirmwareVersion?) {
        switch firmware?.minimumBoard {
        case 6: self = .v1_6
        case 7: self = .v1_7
        default: self = .unknown
        }
    }
}

public enum ConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case error(String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

// MARK: - Run / train configuration

public struct RunConfig: Codable, Sendable {
    /// Pause between sort cycles as a percentage of full speed (100 = no pause).
    public var speed: Int = 100
    public var confidenceFloor: Int = 30
    public var runMode: RunMode = .highestAverage
    /// Number of rotations sampled per case for rotation-averaged run modes.
    public var sampleRotations: Int = 8
    /// Save confident cases of headstamps with under 25 photos to Review's "To Confirm" pile.
    public var collectConfident: Bool = true
    /// Empty bins take new headstamps as they first show up (see `RunSettings.autoFillBins`).
    public var autoFillEmptyBins: Bool = false

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RunConfig()
        speed = c.value(.speed, default: d.speed)
        confidenceFloor = c.value(.confidenceFloor, default: d.confidenceFloor)
        runMode = c.value(.runMode, default: d.runMode)
        sampleRotations = c.value(.sampleRotations, default: d.sampleRotations)
        collectConfident = c.value(.collectConfident, default: d.collectConfident)
        autoFillEmptyBins = c.value(.autoFillEmptyBins, default: d.autoFillEmptyBins)
    }
}

public struct TrainConfig: Codable, Sendable {
    public var sortWhileTraining: Bool = false
    public var skipPrediction: Bool = false
    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sortWhileTraining = c.value(.sortWhileTraining, default: false)
        skipPrediction = c.value(.skipPrediction, default: false)
    }
}

// MARK: - Hardware profile

/// The app's saved board profile. The firmware has no EEPROM, so this is pushed
/// to the board on every connect (see `BoardSettings`).
public struct HardwareConfig: Codable, Equatable, Sendable {
    // Basic speeds
    public var feedSpeed: Int = 90
    public var sortSpeed: Int = 94
    public var fanSpeed: Int = 50
    public var ledBrightness: Int = 200

    // Feed motor settings
    public var feedCycleSteps: Int = 60
    public var feedHomingOffset: Int = 5
    /// Extra app-side wait after `done` before capturing, in ms. The capture also
    /// always waits for a camera frame newer than the `done` reply.
    public var feedSettleDelay: Int = 100

    // Sort motor settings
    public var slotStepInc: Int = 20
    public var sortHomingOffset: Int = 0
    public var slotCount: Int = 8

    // Timing settings
    public var slotDropDelay: Int = 550  // ms
    public var notificationDelay: Int = 120  // ms
    /// Firmware `automotorstandbytimeout` in seconds (0 = never).
    public var motorStandby: Int = 0
    public var debounceTimeout: Int = 1000  // ms (firmware triggerTimeout)
    public var debouncePauseTime: Int = 0   // ms (firmware debounceTime)

    // TMC2209 motor currents (CS7.2), mA
    public var feedMotorCurrent: Int = 1000
    public var sortMotorCurrent: Int = 1000

    /// The brass (proximity) sensor is installed and reliable. When false, runs force-feed
    /// and stop after a few empty pockets instead.
    public var useBrassSensor: Bool = true

    /// Selected serial port path, restored on next launch. The path encodes the USB socket,
    /// so it changes if the cable moves; `portUSBID` is the fallback match.
    public var portPath: String?
    /// USB vendor:product of the last connected board (e.g. "1a86:7523" for the CH340).
    public var portUSBID: String?
    /// Connect to the remembered board automatically (at launch and when it's plugged in).
    public var autoConnect: Bool = true
    /// True once the profile has been initialized from a real board's `getconfig`.
    public var adoptedFromBoard: Bool = false

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HardwareConfig()
        feedSpeed = c.value(.feedSpeed, default: d.feedSpeed)
        sortSpeed = c.value(.sortSpeed, default: d.sortSpeed)
        fanSpeed = c.value(.fanSpeed, default: d.fanSpeed)
        ledBrightness = c.value(.ledBrightness, default: d.ledBrightness)
        feedCycleSteps = c.value(.feedCycleSteps, default: d.feedCycleSteps)
        feedHomingOffset = c.value(.feedHomingOffset, default: d.feedHomingOffset)
        feedSettleDelay = c.value(.feedSettleDelay, default: d.feedSettleDelay)
        slotStepInc = c.value(.slotStepInc, default: d.slotStepInc)
        sortHomingOffset = c.value(.sortHomingOffset, default: d.sortHomingOffset)
        slotCount = c.value(.slotCount, default: d.slotCount)
        slotDropDelay = c.value(.slotDropDelay, default: d.slotDropDelay)
        notificationDelay = c.value(.notificationDelay, default: d.notificationDelay)
        motorStandby = c.value(.motorStandby, default: d.motorStandby)
        debounceTimeout = c.value(.debounceTimeout, default: d.debounceTimeout)
        debouncePauseTime = c.value(.debouncePauseTime, default: d.debouncePauseTime)
        feedMotorCurrent = c.value(.feedMotorCurrent, default: d.feedMotorCurrent)
        sortMotorCurrent = c.value(.sortMotorCurrent, default: d.sortMotorCurrent)
        useBrassSensor = c.value(.useBrassSensor, default: true)
        portPath = c.value(.portPath, default: nil)
        portUSBID = c.value(.portUSBID, default: nil)
        autoConnect = c.value(.autoConnect, default: true)
        adoptedFromBoard = c.value(.adoptedFromBoard, default: false)
    }

    /// Board-side settings derived from this profile.
    public var boardSettings: BoardSettings {
        BoardSettings(
            feedMotorSpeed: feedSpeed, feedCycleSteps: feedCycleSteps,
            sortMotorSpeed: sortSpeed, sortSteps: slotStepInc,
            notificationDelay: notificationDelay, slotDropDelay: slotDropDelay,
            feedHomingOffset: feedHomingOffset, sortHomingOffset: sortHomingOffset,
            autoMotorStandbyTimeout: motorStandby,
            caseFanLevel: fanSpeed, cameraLEDLevel: ledBrightness,
            debounceTimeout: debounceTimeout, debouncePauseTime: debouncePauseTime,
            feedMotorCurrent: feedMotorCurrent, sortMotorCurrent: sortMotorCurrent
        )
    }

    /// Copies board-reported values into this profile (keys the board did not report are kept).
    public mutating func adopt(_ s: BoardSettings) {
        if let v = s.feedMotorSpeed { feedSpeed = v }
        if let v = s.feedCycleSteps { feedCycleSteps = v }
        if let v = s.sortMotorSpeed { sortSpeed = v }
        if let v = s.sortSteps { slotStepInc = v }
        if let v = s.notificationDelay { notificationDelay = v }
        if let v = s.slotDropDelay { slotDropDelay = v }
        if let v = s.feedHomingOffset { feedHomingOffset = v }
        if let v = s.sortHomingOffset { sortHomingOffset = v }
        if let v = s.autoMotorStandbyTimeout { motorStandby = v }
        if let v = s.caseFanLevel { fanSpeed = v }
        if let v = s.cameraLEDLevel { ledBrightness = v }
        if let v = s.debounceTimeout { debounceTimeout = v }
        if let v = s.debouncePauseTime { debouncePauseTime = v }
        if let v = s.feedMotorCurrent { feedMotorCurrent = v }
        if let v = s.sortMotorCurrent { sortMotorCurrent = v }
    }
}

public struct CameraConfig: Codable, Equatable, Sendable {
    /// AVCaptureDevice.uniqueID. For USB cameras this encodes the USB socket.
    public var deviceId: String?
    /// AVCaptureDevice.modelID (vendor/product), the fallback match if the socket changed.
    public var modelID: String?
    public var resolutionWidth: Int = 1920
    public var resolutionHeight: Int = 1080

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CameraConfig()
        deviceId = c.value(.deviceId, default: nil)
        modelID = c.value(.modelID, default: nil)
        resolutionWidth = c.value(.resolutionWidth, default: d.resolutionWidth)
        resolutionHeight = c.value(.resolutionHeight, default: d.resolutionHeight)
    }
}

/// Rig-level image settings: where the case sits in the frame and how it's located.
/// Per-model processing lives in `ProcessingSettings`; `processingMode` and
/// `primerMaskRadius` here are legacy fields kept only for one-time migration.
public struct ImageProcessingConfig: Codable, Sendable {
    public var enabled: Bool = false
    public var rotations: Int = 1
    public var detectionMode: DetectionMode = .automatic
    public var cropPadding: Int = 10
    public var bgCliff: Int = 0
    public var processingMode: ProcessingMode = .color

    // Manual circle detection
    public var circleX: Double = 320
    public var circleY: Double = 240
    public var circleRadius: Double = 150

    // Auto-detection settings
    public var brightnessThreshold: Int = 0  // 0 = adaptive (Otsu's method), >0 = fixed threshold
    public var expectedBrassRadius: Double = 175

    // Primer mask settings (size as percentage of brass radius)
    public var primerMaskRadius: Int = 35

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ImageProcessingConfig()
        enabled = c.value(.enabled, default: d.enabled)
        rotations = c.value(.rotations, default: d.rotations)
        detectionMode = c.value(.detectionMode, default: d.detectionMode)
        cropPadding = c.value(.cropPadding, default: d.cropPadding)
        bgCliff = c.value(.bgCliff, default: d.bgCliff)
        processingMode = c.value(.processingMode, default: d.processingMode)
        circleX = c.value(.circleX, default: d.circleX)
        circleY = c.value(.circleY, default: d.circleY)
        circleRadius = c.value(.circleRadius, default: d.circleRadius)
        brightnessThreshold = c.value(.brightnessThreshold, default: d.brightnessThreshold)
        expectedBrassRadius = c.value(.expectedBrassRadius, default: d.expectedBrassRadius)
        primerMaskRadius = c.value(.primerMaskRadius, default: d.primerMaskRadius)
    }
}

/// Everything in settings.json.
public struct AppSettings: Codable, Sendable {
    public static let currentSchemaVersion = 1
    public var schemaVersion: Int = AppSettings.currentSchemaVersion
    public var hardware = HardwareConfig()
    public var camera = CameraConfig()
    public var run = RunConfig()
    public var train = TrainConfig()
    /// The model selected when the app last quit.
    public var selectedModelID: UUID?

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = c.value(.schemaVersion, default: AppSettings.currentSchemaVersion)
        hardware = c.value(.hardware, default: HardwareConfig())
        camera = c.value(.camera, default: CameraConfig())
        run = c.value(.run, default: RunConfig())
        train = c.value(.train, default: TrainConfig())
        selectedModelID = c.value(.selectedModelID, default: nil)
    }
}
