//
//  SimulatedFirmware.swift
//  SorterKit
//
//  A behavioural port of CS72_Firmware.ino plus a physical model of the feed
//  wheel, for tests and Emulation Mode. Reproduces: `Ready` on open, serial read
//  only while idle (or waiting for brass), command match order, `ok` for unknown
//  commands, the qPos1/qPos2 slot queue, the proximity sensor + heartbeat,
//  `stop` → `done`, no EEPROM (settings reset on every open), and faults.
//

import Foundation

public struct SimCase: Sendable, Equatable, Hashable {
    public var id: Int
    public var label: String
    public init(id: Int, label: String) {
        self.id = id
        self.label = label
    }
}

public actor SimulatedFirmware: SorterTransport {

    /// What the camera sees: the case in the camera pocket (nil = empty pocket).
    public var cameraView: SimCase? { cameraPocket }

    public struct Config: Sendable {
        public var version = "7.2.250925.6.1"
        public var bootDelay: Duration = .milliseconds(20)
        public var feedDuration: Duration = .milliseconds(5)
        public var sortDuration: Duration = .milliseconds(2)
        public var heartbeatInterval: Duration = .milliseconds(30)
        /// Simulated notificationDelay (wait before `done`); the board setting is ignored for speed.
        public var doneDelay: Duration = .milliseconds(2)
        public init() {}
    }

    public static let defaultSettings = BoardSettings(
        feedMotorSpeed: 90, feedCycleSteps: 60, sortMotorSpeed: 94, sortSteps: 20,
        notificationDelay: 120, slotDropDelay: 300, feedHomingOffset: 5, sortHomingOffset: 0,
        autoMotorStandbyTimeout: 0, caseFanLevel: 50, cameraLEDLevel: 200,
        debounceTimeout: 1000, debouncePauseTime: 0, feedMotorCurrent: 1000, sortMotorCurrent: 1000
    )

    // Physical state (inspectable by tests)
    public private(set) var bins: [Int: [SimCase]] = [:]
    public private(set) var hopper: [SimCase] = []
    public private(set) var cameraPocket: SimCase?
    public private(set) var transitPocket: SimCase?
    public private(set) var armSlot = 0
    public private(set) var settings = SimulatedFirmware.defaultSettings
    public private(set) var feedCount = 0
    public private(set) var received: [String] = []

    // Faults
    public var overtravelOnNextFeed = false
    public var unresponsive = false

    private let config: Config
    private var qPos1 = 0
    private var qPos2 = 0
    private var stream: AsyncThrowingStream<[UInt8], any Error>.Continuation?
    private var framer = LineFramer()
    private var rx: [String] = []
    private var busy = true          // booting
    private var waitingForBrass = false
    private var pendingForce = false
    private var heartbeat: Task<Void, Never>?
    private var generation = 0       // invalidates in-progress work across resets

    public init(config: Config = Config(), hopper: [SimCase] = [], camera: SimCase? = nil, transit: SimCase? = nil) {
        self.config = config
        self.hopper = hopper
        self.cameraPocket = camera
        self.transitPocket = transit
    }

    // MARK: Test controls

    public func addToHopper(_ cases: [SimCase]) {
        hopper.append(contentsOf: cases)
        if waitingForBrass, !hopper.isEmpty { beginFeed() }
    }

    public func setOvertravelOnNextFeed(_ value: Bool) { overtravelOnNextFeed = value }
    public func setUnresponsive(_ value: Bool) { unresponsive = value }

    /// Board reset (brown-out, watchdog): reboots and prints `Ready` again.
    public func simulateReset() { boot() }

    /// USB unplug.
    public func unplug() {
        stream?.finish(throwing: SorterError.disconnected)
        stream = nil
    }

    // MARK: SorterTransport

    public func open() async throws -> AsyncThrowingStream<[UInt8], any Error> {
        let (s, c) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        stream = c
        boot()  // opening the port toggles DTR → reset
        return s
    }

    public func write(_ bytes: [UInt8]) async throws {
        guard stream != nil else { throw SorterError.disconnected }
        for line in framer.append(bytes) {
            received.append(line)
            rx.append(line)
        }
        service()
    }

    public func close() async {
        stream?.finish()
        stream = nil
    }

    // MARK: Firmware

    private func emit(_ line: String) {
        stream?.yield(Array((line + "\n").utf8))
    }

    private func boot() {
        generation += 1
        heartbeat?.cancel()
        heartbeat = nil
        busy = true
        waitingForBrass = false
        rx.removeAll()   // UART buffer is lost on reset
        qPos1 = 0
        qPos2 = 0
        armSlot = 0
        settings = Self.defaultSettings  // no EEPROM
        let gen = generation
        Task {
            try? await Task.sleep(for: self.config.bootDelay)
            self.finishBoot(gen)
        }
    }

    private func finishBoot(_ gen: Int) {
        guard gen == generation else { return }
        busy = false
        emit("Ready")
        service()
    }

    /// Mirrors checkSerial(): reads only when no feed/sort is running.
    private func service() {
        while !busy, !rx.isEmpty {
            let line = rx.removeFirst()
            if unresponsive { continue }
            execute(line)
        }
    }

    private func execute(_ input: String) {
        if input.hasPrefix("stop") {
            // FeedCycleComplete = true → onFeedComplete prints `done`.
            cancelWait()
            finishFeedCycle(after: config.doneDelay)
            return
        }
        if let first = input.first, first.isNumber {
            moveSorterToNextPosition(Int(input.prefix { $0.isNumber }) ?? 0)
            pendingForce = false
            scheduleFeed()
            return
        }
        if input.hasPrefix("homefeeder") { emit("ok"); return }
        if input.hasPrefix("homesorter") {
            moveSorter(to: 0)
            emit("ok")
            return
        }
        if input.hasPrefix("sortto:") {
            moveSorter(to: Int(input.dropFirst(7)) ?? 0)
            emit("ok")  // sent before the move finishes
            return
        }
        if input.hasPrefix("xf:") {
            pendingForce = true
            moveSorterToNextPosition(Int(input.dropFirst(3)) ?? 0)
            scheduleFeed()
            return
        }
        if input.hasPrefix("getconfig") {
            emit(configJSON())
            return
        }
        if input.hasPrefix("ping") { emit(" ok"); return }
        if input.hasPrefix("version") { emit(config.version); return }
        if let (key, value) = parseSetter(input) {
            apply(key, value)
            emit("ok")
            return
        }
        emit("ok")  // unknown command
    }

    private func moveSorterToNextPosition(_ position: Int) {
        // Arm goes to the previously queued slot, then `position` is queued.
        armSlot = qPos2
        qPos1 = qPos2
        qPos2 = position
    }

    private func moveSorter(to position: Int) {
        armSlot = position
        qPos1 = position
        qPos2 = position
    }

    private func scheduleFeed() {
        if pendingForce || !hopper.isEmpty {
            beginFeed()
        } else {
            startWaiting()
        }
    }

    private func startWaiting() {
        waitingForBrass = true
        heartbeat?.cancel()
        let gen = generation
        heartbeat = Task {
            // Like the firmware (rate-limited by msgResetTimer), the first heartbeat can
            // come up to one interval after the wait starts.
            while !Task.isCancelled {
                try? await Task.sleep(for: self.config.heartbeatInterval)
                self.heartbeatTick(gen)
            }
        }
    }

    private func heartbeatTick(_ gen: Int) {
        guard gen == generation, waitingForBrass else { return }
        emit("waiting for brass")
    }

    private func cancelWait() {
        waitingForBrass = false
        heartbeat?.cancel()
        heartbeat = nil
    }

    private func beginFeed() {
        cancelWait()
        busy = true
        let gen = generation
        Task {
            try? await Task.sleep(for: self.config.sortDuration + self.config.feedDuration)
            self.completeFeed(gen)
        }
    }

    private func completeFeed(_ gen: Int) {
        guard gen == generation else { return }
        if overtravelOnNextFeed {
            overtravelOnNextFeed = false
            busy = false
            emit("error:feed overtravel detected")  // no `done` follows
            service()
            return
        }
        feedCount += 1
        if let dropped = transitPocket { bins[armSlot, default: []].append(dropped) }
        transitPocket = cameraPocket
        cameraPocket = hopper.isEmpty ? nil : hopper.removeFirst()
        pendingForce = false
        finishFeedCycle(after: config.doneDelay)
    }

    private func finishFeedCycle(after delay: Duration) {
        busy = true
        let gen = generation
        Task {
            try? await Task.sleep(for: delay)
            self.sendDone(gen)
        }
    }

    private func sendDone(_ gen: Int) {
        guard gen == generation else { return }
        busy = false
        emit("done")
        service()
    }

    private func parseSetter(_ input: String) -> (SetterKey, Int)? {
        // Firmware matches prefixes case-sensitively, e.g. "debounceTimeout:" before "debounceTime:".
        for key in SetterKey.allCases where input.hasPrefix(key.rawValue + ":") {
            guard let value = Int(input.dropFirst(key.rawValue.count + 1)) else { return nil }
            return (key, value)
        }
        return nil
    }

    private func apply(_ key: SetterKey, _ value: Int) {
        switch key {
        case .feedSpeed: settings.feedMotorSpeed = value
        case .feedSteps: settings.feedCycleSteps = value
        case .feedHomingOffset: settings.feedHomingOffset = value
        case .sortSpeed: settings.sortMotorSpeed = value
        case .sortSteps: settings.sortSteps = value
        case .sortHomingOffset: settings.sortHomingOffset = value
        case .slotDropDelay: settings.slotDropDelay = value
        case .notificationDelay: settings.notificationDelay = value
        case .autoMotorStandbyTimeout: settings.autoMotorStandbyTimeout = value
        case .debounceTimeout: settings.debounceTimeout = value
        case .debouncePauseTime: settings.debouncePauseTime = value
        case .feedMotorCurrent: settings.feedMotorCurrent = min(max(value, 100), 1800)
        case .sortMotorCurrent: settings.sortMotorCurrent = min(max(value, 100), 1800)
        case .fan: settings.caseFanLevel = min(max(value, 0), 100)
        case .cameraLEDLevel: settings.cameraLEDLevel = min(max(value, 0), 255)
        }
    }

    private func configJSON() -> String {
        let s = settings
        let fields: [(String, Int?)] = [
            ("FeedMotorCurrent", s.feedMotorCurrent), ("FeedMotorSpeed", s.feedMotorSpeed),
            ("FeedCycleSteps", s.feedCycleSteps), ("SortMotorCurrent", s.sortMotorCurrent),
            ("SortMotorSpeed", s.sortMotorSpeed), ("SortSteps", s.sortSteps),
            ("NotificationDelay", s.notificationDelay), ("SlotDropDelay", s.slotDropDelay),
            ("AirDropEnabled", 0), ("AirDropPostDelay", 0), ("AirDropPreDelay", 0), ("AirDropSignalTime", 0),
            ("FeedHomingOffset", s.feedHomingOffset), ("SortHomingOffset", s.sortHomingOffset),
            ("AutoMotorStandbyTimeout", s.autoMotorStandbyTimeout), ("CaseFanSpeedEnabled", 1),
            ("CaseFanLevel", s.caseFanLevel), ("CameraLEDLevel", s.cameraLEDLevel),
            ("DebounceTimeout", s.debounceTimeout), ("DebouncePauseTime", s.debouncePauseTime),
        ]
        let body = fields.map { "\"\($0.0)\":\($0.1 ?? 0)" }.joined(separator: ",")
        return "{" + body + "}"
    }
}

// MARK: - Simulated camera + classifier

public struct SimFrame: Sendable, Equatable {
    public var visibleCase: SimCase?
    public var capturedAt: ContinuousClock.Instant
}

/// Camera that "photographs" whatever is in the simulator's camera pocket.
public struct SimFrameSource: FrameSource {
    public let firmware: SimulatedFirmware
    public init(firmware: SimulatedFirmware) { self.firmware = firmware }

    public func frame(after instant: ContinuousClock.Instant) async throws -> SimFrame {
        let clock = ContinuousClock()
        if clock.now <= instant { try await Task.sleep(until: instant + .milliseconds(1), clock: clock) }
        return SimFrame(visibleCase: await firmware.cameraView, capturedAt: clock.now)
    }
}

/// Classifier that reads the label off the simulated case. Labels listed in
/// `lowConfidence` come back below any sensible floor.
public struct SimClassifier: FrameClassifier {
    public var lowConfidence: Set<String>
    public init(lowConfidence: Set<String> = []) { self.lowConfidence = lowConfidence }

    public func classify(_ frame: SimFrame) async throws -> Classification? {
        guard let c = frame.visibleCase else { return nil }
        return Classification(label: c.label, confidence: lowConfidence.contains(c.label) ? 0.1 : 0.95)
    }
}
