//
//  SerialManager.swift
//  AICaseSorter
//
//  App-facing wrapper around `SorterLink` (SorterKit). Owns the connection
//  lifecycle and the saved board profile:
//   connect → wait for `Ready` → `version` → `getconfig` →
//   first time: adopt the board's values; afterwards: push the saved profile
//   (the firmware has no EEPROM and resets whenever the port opens) → verify.
//

import SorterKit
import Foundation
import Combine
import IOKit
import IOKit.serial

@MainActor
class SerialManager: ObservableObject {
    @Published var connectionState: ConnectionState = .disconnected
    @Published var availablePorts: [SerialPort] = []
    @Published var boardVersion: BoardVersion = .unknown
    @Published var firmwareVersion: FirmwareVersion?
    /// Saved board profile. Persisted by AppState; pushed to the board on connect.
    @Published var config = HardwareConfig()
    @Published var imageProcessingConfig = ImageProcessingConfig()
    @Published var waitingForBrass = false
    /// Last unsolicited problem reported by the board (overtravel, stall, reset).
    @Published var lastFault: String?
    /// What the board reported at the last handshake.
    @Published var reportedSettings: BoardSettings?
    /// False when the firmware was built without software fan control (CASEFAN_SW_CTRL).
    var supportsFanControl: Bool { reportedSettings?.caseFanSpeedEnabled != 0 }
    /// Settings the board reported differently from the profile after the last push.
    @Published var profileMismatches: [String] = []
    /// Recent serial traffic, newest last (for the serial monitor).
    @Published private(set) var log: [LogLine] = []

    /// Arm position from manual commands (not runs): firmware qPos1 / qPos2.
    @Published private(set) var manualPipeline = SorterPipeline()
    @Published private(set) var manualPipelineUpdatedAt: ContinuousClock.Instant?

    /// Called after the camera LED level changes (the camera re-locks exposure).
    var onLEDChanged: (() -> Void)?

    /// Returns a reason when manual motion must be refused (e.g. a run is active).
    /// Manual feeds/moves during a run would shift the firmware's slot queue under the run.
    var motionLock: (() -> String?)?

    /// The live link, for the run engine. Nil when disconnected.
    private(set) var link: SorterLink?
    private var eventTask: Task<Void, Never>?

    struct LogLine: Identifiable, Hashable {
        enum Direction { case sent, received, info }
        let id = UUID()
        let date = Date()
        let direction: Direction
        let text: String
    }

    struct SerialPort: Identifiable, Hashable {
        let id: String
        let path: String
        let name: String
        /// USB "vendor:product" in hex (e.g. "1a86:7523"), nil for non-USB ports.
        var usbID: String? = nil

        /// USB serial adapters (CH340 on CS7.2 boards shows as usbserial; Uno as usbmodem).
        var isUSBSerial: Bool { path.contains("usbserial") || path.contains("usbmodem") || path.contains("wchusbserial") }
    }

    init() {
        scanForPorts()
    }

    // MARK: - Ports

    func scanForPorts() {
        var ports: [SerialPort] = []
        let matchingDict = IOServiceMatching(kIOSerialBSDServiceValue)
        var iterator: io_iterator_t = 0

        guard IOServiceGetMatchingServices(kIOMainPortDefault, matchingDict, &iterator) == KERN_SUCCESS else {
            availablePorts = []
            return
        }

        var service = IOIteratorNext(iterator)
        while service != 0 {
            if let path = IORegistryEntryCreateCFProperty(service, kIOCalloutDeviceKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String {
                let name = IORegistryEntryCreateCFProperty(service, kIOTTYDeviceKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String ?? ""
                if path.contains("cu.") {
                    ports.append(SerialPort(id: path, path: path, name: name, usbID: Self.usbID(of: service)))
                }
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        IOObjectRelease(iterator)
        // USB serial adapters first; Bluetooth and debug ports last.
        let sorted = ports.sorted { ($0.isUSBSerial ? 0 : 1, $0.path) < ($1.isUSBSerial ? 0 : 1, $1.path) }
        if sorted != availablePorts { availablePorts = sorted }  // avoid UI churn from the 3 s watcher
    }

    /// Walks up the IORegistry to the USB device and returns "vendor:product".
    private static func usbID(of service: io_object_t) -> String? {
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        func number(_ key: String) -> Int? {
            IORegistryEntrySearchCFProperty(service, kIOServicePlane, key as CFString, kCFAllocatorDefault, options) as? Int
        }
        guard let vendor = number("idVendor"), let product = number("idProduct") else { return nil }
        return String(format: "%04x:%04x", vendor, product)
    }

    /// The remembered board: same port path if present, else the only port with the same USB vendor/product.
    func rememberedPort() -> SerialPort? {
        if let path = config.portPath, let exact = availablePorts.first(where: { $0.path == path }) { return exact }
        guard let usbID = config.portUSBID else { return nil }
        let sameKind = availablePorts.filter { $0.usbID == usbID }
        return sameKind.count == 1 ? sameKind[0] : nil
    }

    // MARK: - Auto-connect

    /// Set when the user presses Disconnect: no automatic reconnecting until they connect again.
    private var userDisconnected = false
    /// A port whose handshake failed; not retried automatically until it is unplugged.
    private var failedAutoPortPath: String?
    private var watchTask: Task<Void, Never>?

    /// Connects to the remembered board if it's present and we aren't connected.
    func autoConnect() async {
        guard config.autoConnect, !userDisconnected else { return }
        switch connectionState { case .connected, .connecting: return; default: break }
        scanForPorts()
        if let failed = failedAutoPortPath, !availablePorts.contains(where: { $0.path == failed }) {
            failedAutoPortPath = nil  // it was unplugged; allow another try when it returns
        }
        guard let port = rememberedPort(), port.path != failedAutoPortPath else { return }
        do {
            try await connect(to: port, userInitiated: false)
        } catch {
            failedAutoPortPath = port.path
        }
    }

    /// Polls for the remembered board every few seconds (USB plug-in / power-on).
    func startWatchingForBoard() {
        guard watchTask == nil else { return }
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.autoConnect()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    // MARK: - Connection

    func connect(to port: SerialPort, userInitiated: Bool = true) async throws {
        if userInitiated {
            userDisconnected = false
            failedAutoPortPath = nil
        }
        await disconnectAndWait()
        connectionState = .connecting
        lastFault = nil
        appendLog(.info, "Opening \(port.path)")

        let link = SorterLink(transport: POSIXSerialTransport(path: port.path))
        do {
            try await link.open()
            self.link = link
            startEvents(from: link)

            let (version, reported) = try await link.handshake()
            firmwareVersion = version
            boardVersion = BoardVersion(firmware: version)
            reportedSettings = reported
            appendLog(.info, "Firmware \(version?.raw ?? "unknown")")

            if !config.adoptedFromBoard, let reported {
                // First connection: start from the board's own values.
                config.adopt(reported)
                config.adoptedFromBoard = true
                profileMismatches = []
                appendLog(.info, "Adopted board settings as the saved profile")
            } else {
                try await pushProfile()
            }
            config.portPath = port.path
            if let usbID = port.usbID { config.portUSBID = usbID }
            await link.setNotificationDelay(config.notificationDelay)
            trackArm { $0.didSortTo(0) }  // the board homed at boot
            connectionState = .connected
        } catch {
            await link.close()
            if self.link === link { self.link = nil }
            eventTask?.cancel()
            connectionState = .error(error.localizedDescription)
            appendLog(.info, "Connect failed: \(error.localizedDescription)")
            throw error
        }
    }

    /// Connects to the remembered board, or the first USB serial port (menu ⌘K).
    func connectToFirstAvailable() async {
        scanForPorts()
        guard let port = rememberedPort() ?? availablePorts.first(where: \.isUSBSerial) else {
            connectionState = .error("No USB serial port found")
            return
        }
        try? await connect(to: port)
    }

    /// User-initiated disconnect: also pauses auto-reconnect until the next manual connect.
    func disconnect() {
        userDisconnected = true
        Task { await disconnectAndWait() }
    }

    func disconnectAndWait() async {
        eventTask?.cancel()
        eventTask = nil
        if let link {
            self.link = nil
            await link.close()
        }
        waitingForBrass = false
        connectionState = .disconnected
    }

    /// Sends every profile setting, then reads `getconfig` back to verify.
    func pushProfile() async throws {
        guard let link else { throw SorterError.notConnected }
        for command in config.boardSettings.setterCommands {
            try await link.send(command)
        }
        if case .config(let reported) = try await link.send(.getConfig) {
            profileMismatches = config.boardSettings.mismatches(against: reported)
            if !profileMismatches.isEmpty {
                appendLog(.info, "Board differs from profile: \(profileMismatches.joined(separator: "; "))")
            }
        }
    }

    /// Replaces the saved profile with what the board currently reports.
    func adoptBoardSettings() async throws {
        guard case .config(let reported) = try await send(.getConfig) else { return }
        config.adopt(reported)
        config.adoptedFromBoard = true
        profileMismatches = []
    }

    private func startEvents(from link: SorterLink) {
        eventTask?.cancel()
        eventTask = Task { [weak self] in
            for await event in link.events {
                guard let self, self.link === link else { return }
                self.handle(event)
            }
        }
    }

    private func handle(_ event: SorterLink.Event) {
        switch event {
        case .sent(let line):
            appendLog(.sent, line)
        case .received(let line):
            if line != "waiting for brass" || log.last?.text != line { appendLog(.received, line) }
            if line == "done" { waitingForBrass = false }
        case .waitingForBrass:
            waitingForBrass = true
        case .ready:
            trackArm { $0 = SorterPipeline(); $0.didSortTo(0) }  // reboot: queue cleared, arm homed
            if connectionState.isConnected {
                lastFault = "The board reset — settings were sent again."
                Task { try? await pushProfile() }
            }
        case .fault(let message):
            lastFault = message
        case .disconnected:
            link = nil
            waitingForBrass = false
            if connectionState.isConnected { connectionState = .error("Sorter disconnected") }
        }
    }

    private func appendLog(_ direction: LogLine.Direction, _ text: String) {
        log.append(LogLine(direction: direction, text: text))
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }

    // MARK: - Commands

    /// Sends a command and waits for its reply. Errors are reported in `lastFault` and rethrown.
    @discardableResult
    func send(_ command: SorterCommand) async throws -> SorterReply {
        guard let link else { throw SorterError.notConnected }
        if command.isMotion, let reason = motionLock?() {
            lastFault = reason
            throw SorterError.device(reason)
        }
        do {
            let reply = try await link.send(command)
            switch command {
            case .sortTo(let slot): trackArm { $0.didSortTo(slot) }
            case .homeSorter: trackArm { $0.didSortTo(0) }
            case .forceFeed(let slot), .sortAndFeed(let slot):
                if reply == .stopped { trackArm { $0.didStopWithoutFeed(command: slot) } }
                else { trackArm { $0.didFeed(command: slot) } }
            default: break
            }
            return reply
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            lastFault = error.localizedDescription
            throw error
        }
    }

    private func trackArm(_ update: (inout SorterPipeline) -> Void) {
        update(&manualPipeline)
        manualPipelineUpdatedAt = .now
    }

    /// Fire-and-forget for buttons.
    func perform(_ command: SorterCommand) {
        Task { _ = try? await send(command) }
    }

    /// Force-feeds one case (ignores the brass sensor) and waits for `done`.
    func feed() async throws {
        try await send(.forceFeed(0))
    }

    func feedNext() async { try? await feed() }
    func testFeed() async { try? await feed() }
    func testSorterSlot(_ slot: Int) async { _ = try? await send(.sortTo(slot)) }
    func sortTo(_ slot: Int) async { _ = try? await send(.sortTo(slot)) }
    func homeFeed() async { _ = try? await send(.homeFeeder) }
    func homeSorter() async { _ = try? await send(.homeSorter) }

    func homeAll() async {
        _ = try? await send(.homeFeeder)
        _ = try? await send(.homeSorter)
    }

    /// Updates the profile and sends the setter (coalesced if several arrive quickly).
    func set(_ key: SetterKey, _ value: Int) {
        let value = min(max(value, key.range.lowerBound), key.range.upperBound)
        switch key {
        case .feedSpeed: config.feedSpeed = value
        case .feedSteps: config.feedCycleSteps = value
        case .feedHomingOffset: config.feedHomingOffset = value
        case .sortSpeed: config.sortSpeed = value
        case .sortSteps: config.slotStepInc = value
        case .sortHomingOffset: config.sortHomingOffset = value
        case .slotDropDelay: config.slotDropDelay = value
        case .notificationDelay: config.notificationDelay = value
        case .autoMotorStandbyTimeout: config.motorStandby = value
        case .debounceTimeout: config.debounceTimeout = value
        case .debouncePauseTime: config.debouncePauseTime = value
        case .feedMotorCurrent: config.feedMotorCurrent = value
        case .sortMotorCurrent: config.sortMotorCurrent = value
        case .fan: config.fanSpeed = value
        case .cameraLEDLevel: config.ledBrightness = value
        }
        guard connectionState.isConnected else { return }
        if key == .notificationDelay, let link { Task { await link.setNotificationDelay(value) } }
        perform(.set(key, value))
        if key == .cameraLEDLevel { onLEDChanged?() }
    }

    func setFeedSpeed(_ speed: Int) async { set(.feedSpeed, speed) }
    func setSortSpeed(_ speed: Int) async { set(.sortSpeed, speed) }
    func setLED(_ brightness: Int) async { set(.cameraLEDLevel, brightness) }
    func setFan(_ speed: Int) async { set(.fan, speed) }
}
