//
//  SerialManager.swift
//  AICaseSorter
//

import Foundation
import Combine
import IOKit
import IOKit.serial

@MainActor
class SerialManager: ObservableObject {
    @Published var connectionState: ConnectionState = .disconnected
    @Published var availablePorts: [SerialPort] = []
    @Published var boardVersion: BoardVersion = .unknown
    @Published var config = HardwareConfig()
    @Published var imageProcessingConfig = ImageProcessingConfig()
    @Published var waitingForBrass = false

    private var fileDescriptor: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var responseBuffer = ""
    private var responseContinuation: CheckedContinuation<Void, any Error>?
    private var responseToken: UUID?

    enum SerialError: LocalizedError {
        case timeout
        case deviceError(String)
        case notConnected

        var errorDescription: String? {
            switch self {
            case .timeout: return "Serial command timed out"
            case .deviceError(let msg): return "Device error: \(msg)"
            case .notConnected: return "Not connected to device"
            }
        }
    }

    struct SerialPort: Identifiable, Hashable {
        let id: String
        let path: String
        let name: String
    }

    init() {
        scanForPorts()
    }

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
            if let pathCF = IORegistryEntryCreateCFProperty(service, kIOCalloutDeviceKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String {
                let name = IORegistryEntryCreateCFProperty(service, kIOTTYDeviceKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String ?? ""
                if pathCF.contains("cu.") {
                    ports.append(SerialPort(id: pathCF, path: pathCF, name: name))
                }
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        IOObjectRelease(iterator)
        availablePorts = ports.sorted { $0.path < $1.path }
    }

    func connect(to port: SerialPort) async throws {
        print("Attempting to connect to: \(port.path)")
        connectionState = .connecting

        fileDescriptor = open(port.path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fileDescriptor != -1 else {
            let errorCode = errno
            let errorMsg = String(cString: strerror(errorCode))
            print("Failed to open port: \(errorMsg) (errno: \(errorCode))")
            connectionState = .error("Failed to open: \(errorMsg)")
            throw NSError(domain: "Serial", code: Int(errorCode), userInfo: [NSLocalizedDescriptionKey: errorMsg])
        }

        print("Port opened successfully, fd: \(fileDescriptor)")

        var options = termios()
        tcgetattr(fileDescriptor, &options)
        cfsetispeed(&options, speed_t(B9600))
        cfsetospeed(&options, speed_t(B9600))
        options.c_cflag |= UInt(CS8 | CREAD | CLOCAL)
        options.c_cflag &= ~UInt(PARENB | CSTOPB)
        options.c_lflag &= ~UInt(ICANON | ECHO | ECHOE | ISIG)
        options.c_oflag &= ~UInt(OPOST)
        tcsetattr(fileDescriptor, TCSANOW, &options)
        tcflush(fileDescriptor, TCIOFLUSH)

        setupReadSource()
        connectionState = .connected
        print("Connection established!")

        try await Task.sleep(for: .milliseconds(500))
        await sendRaw("version")
    }

    func connectToFirstAvailable() async {
        scanForPorts()
        guard let port = availablePorts.first else {
            connectionState = .error("No ports found")
            return
        }
        try? await connect(to: port)
    }

    func disconnect() {
        responseContinuation?.resume(throwing: CancellationError())
        responseContinuation = nil
        waitingForBrass = false
        responseBuffer = ""
        readSource?.cancel()
        readSource = nil
        if fileDescriptor != -1 {
            close(fileDescriptor)
            fileDescriptor = -1
        }
        connectionState = .disconnected
    }

    func sendRaw(_ command: String) async {
        guard connectionState.isConnected, fileDescriptor != -1 else { return }
        let data = (command + "\n").data(using: .utf8)!
        data.withUnsafeBytes { _ = write(fileDescriptor, $0.baseAddress!, $0.count) }
        try? await Task.sleep(for: .milliseconds(50))
    }

    /// Sends a command and waits for the Arduino to respond with `done` or `error:`.
    func sendAndWaitForDone(_ command: String, timeout: TimeInterval = 30) async throws {
        guard connectionState.isConnected, fileDescriptor != -1 else {
            throw SerialError.notConnected
        }

        // Cancel any leftover continuation
        responseContinuation?.resume(throwing: CancellationError())
        responseContinuation = nil
        waitingForBrass = false

        let token = UUID()
        responseToken = token

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            self.responseContinuation = continuation

            // Send the command
            let data = (command + "\n").data(using: .utf8)!
            data.withUnsafeBytes { _ = write(self.fileDescriptor, $0.baseAddress!, $0.count) }

            // Set up timeout
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                if self.responseToken == token, self.responseContinuation != nil {
                    let c = self.responseContinuation
                    self.responseContinuation = nil
                    self.responseToken = nil
                    self.waitingForBrass = false
                    c?.resume(throwing: SerialError.timeout)
                }
            }
        }
    }

    /// Combined sort-to-slot and feed-next using the firmware `xf:N` command.
    /// Waits for the Arduino `done` response before returning.
    func feedAndSort(slot: Int) async throws {
        try await sendAndWaitForDone("xf:\(slot)")
    }

    func homeAll() async {
        await sendRaw("homefeeder")
        try? await Task.sleep(for: .milliseconds(500))
        await sendRaw("homesorter")
    }

    func feedNext() async {
        await sendRaw("xf:0")
    }

    func sortTo(_ slot: Int) async {
        await sendRaw("sortto:\(slot)")
    }

    func setFeedSpeed(_ speed: Int) async {
        config.feedSpeed = max(1, min(100, speed))
        await sendRaw("feedspeed:\(config.feedSpeed)")
    }

    func setSortSpeed(_ speed: Int) async {
        config.sortSpeed = max(1, min(100, speed))
        await sendRaw("sortspeed:\(config.sortSpeed)")
    }

    func setLED(_ brightness: Int) async {
        config.ledBrightness = max(0, min(255, brightness))
        await sendRaw("cameraledlevel:\(config.ledBrightness)")
    }

    func setFan(_ speed: Int) async {
        config.fanSpeed = max(0, min(100, speed))
        await sendRaw("fan:\(config.fanSpeed)")
    }

    // Additional motor commands
    func testFeed() async {
        await sendRaw("xf:0")
    }

    func testSorterSlot(_ slot: Int) async {
        await sendRaw("sortto:\(slot)")
    }

    func homeFeed() async {
        await sendRaw("homefeeder")
    }

    func homeSorter() async {
        await sendRaw("homesorter")
    }

    func setFeedCycleSteps(_ steps: Int) async {
        config.feedCycleSteps = steps
        await sendRaw("feedsteps:\(steps)")
    }

    func setSlotStepInc(_ steps: Int) async {
        config.slotStepInc = steps
        await sendRaw("sortsteps:\(steps)")
    }

    func setFeedHomingOffset(_ offset: Int) async {
        config.feedHomingOffset = offset
        await sendRaw("feedhomingoffset:\(offset)")
    }

    func setSortHomingOffset(_ offset: Int) async {
        config.sortHomingOffset = offset
        await sendRaw("sorthomingoffset:\(offset)")
    }

    func setSlotDropDelay(_ delay: Int) async {
        config.slotDropDelay = delay
        await sendRaw("slotdropdelay:\(delay)")
    }

    func setNotificationDelay(_ delay: Int) async {
        config.notificationDelay = delay
        await sendRaw("notificationdelay:\(delay)")
    }

    func setMotorStandby(_ seconds: Int) async {
        config.motorStandby = seconds
        await sendRaw("motorstandby:\(seconds)")
    }

    func saveSettings() async {
        await sendRaw("savesettings")
    }

    func getConfig() async {
        await sendRaw("getconfig")
    }

    private func setupReadSource() {
        let source = DispatchSource.makeReadSource(fileDescriptor: fileDescriptor, queue: .global())
        source.setEventHandler { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 256)
            let bytesRead = read(self?.fileDescriptor ?? -1, &buffer, 256)
            if bytesRead > 0, let response = String(bytes: buffer[0..<bytesRead], encoding: .utf8) {
                Task { @MainActor in
                    self?.parseResponse(response)
                }
            }
        }
        source.resume()
        readSource = source
    }

    private func parseResponse(_ response: String) {
        responseBuffer += response

        if responseBuffer.count > 10_240 {
            responseBuffer = ""
            return
        }

        // Split on newlines and process complete lines
        while let newlineRange = responseBuffer.range(of: "\n") {
            let line = String(responseBuffer[responseBuffer.startIndex..<newlineRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            responseBuffer = String(responseBuffer[newlineRange.upperBound...])

            guard !line.isEmpty else { continue }

            // Check for version info
            if line.contains("1.7") { boardVersion = .v1_7 }
            else if line.contains("1.6") { boardVersion = .v1_6 }

            // Check for waiting-for-brass status
            if line.lowercased().contains("waiting for brass") {
                waitingForBrass = true
            }

            // Resume continuation on terminal responses
            if line.lowercased() == "done" {
                waitingForBrass = false
                responseContinuation?.resume()
                responseContinuation = nil
            } else if line.lowercased().hasPrefix("error:") {
                waitingForBrass = false
                let msg = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                responseContinuation?.resume(throwing: SerialError.deviceError(msg))
                responseContinuation = nil
            }
        }
    }
}
