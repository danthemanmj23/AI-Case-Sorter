//
//  Protocol.swift
//  SorterKit
//
//  Wire protocol of the CS7.x sorter firmware (CS72_Firmware*.ino), 9600 8N1,
//  newline-terminated ASCII. Key facts this code depends on:
//  - The firmware only reads serial while no feed/sort is in progress
//    (it also reads while "waiting for brass").
//  - A bare digit `N` sorts + feeds and waits for brass; `xf:N` is the same but
//    forces the feed (ignores the proximity sensor). Both move the arm to the
//    *previously queued* slot, then queue N (one-case pipeline lag).
//  - Setters reply `ok`; unknown commands also reply `ok`.
//  - Feeds reply `done` (or `error:...` with no `done`); `stop` always yields `done`.
//  - `Ready` is printed once at boot; opening the port resets the board.
//

import Foundation

// MARK: - Line framing

/// Splits a byte stream into trimmed, printable lines. Handles `\n` and `\r\n`,
/// chunk boundaries, and boot-time garbage bytes.
public struct LineFramer: Sendable {
    private var buffer: [UInt8] = []
    public static let maxLineLength = 4096

    public init() {}

    public mutating func append(_ bytes: some Sequence<UInt8>) -> [String] {
        var lines: [String] = []
        for byte in bytes {
            if byte == UInt8(ascii: "\n") {
                if let line = Self.clean(buffer) { lines.append(line) }
                buffer.removeAll(keepingCapacity: true)
            } else {
                buffer.append(byte)
                if buffer.count > Self.maxLineLength { buffer.removeAll(keepingCapacity: true) }
            }
        }
        return lines
    }

    private static func clean(_ bytes: [UInt8]) -> String? {
        // Keep printable ASCII only; boot noise is often 0x00/0xFF.
        let printable = bytes.filter { $0 >= 0x20 && $0 < 0x7F }
        let line = String(decoding: printable, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : line
    }
}

// MARK: - Firmware version

/// Firmware version string `{make}.{yymmdd}.{minimum board}.{day version}`,
/// e.g. `7.2.260128.7.1` (make 7.2, built 2026-01-28, needs board ≥1.7, build 1).
public struct FirmwareVersion: Equatable, Sendable, CustomStringConvertible {
    public let raw: String
    public let make: String
    public let buildDate: String
    public let minimumBoard: Int
    public let dayVersion: Int

    public init?(_ line: String) {
        let parts = line.trimmingCharacters(in: .whitespaces).split(separator: ".").map(String.init)
        guard parts.count >= 4,
              let day = Int(parts[parts.count - 1]),
              let board = Int(parts[parts.count - 2]),
              parts[parts.count - 3].count == 6, Int(parts[parts.count - 3]) != nil
        else { return nil }
        let makeParts = parts[0..<(parts.count - 3)]
        guard !makeParts.isEmpty, makeParts.allSatisfy({ Int($0) != nil }) else { return nil }
        raw = line.trimmingCharacters(in: .whitespaces)
        make = makeParts.joined(separator: ".")
        buildDate = parts[parts.count - 3]
        minimumBoard = board
        dayVersion = day
    }

    public var description: String { raw }
}

// MARK: - Board settings (getconfig)

/// Settings as reported by `getconfig` (one-line JSON). All fields optional:
/// older firmware omits some keys.
public struct BoardSettings: Codable, Equatable, Sendable {
    public var feedMotorSpeed: Int?
    public var feedCycleSteps: Int?
    public var sortMotorSpeed: Int?
    public var sortSteps: Int?
    public var notificationDelay: Int?
    public var slotDropDelay: Int?
    public var airDropEnabled: Int?
    public var airDropPostDelay: Int?
    public var airDropPreDelay: Int?
    public var airDropSignalTime: Int?
    public var feedHomingOffset: Int?
    public var sortHomingOffset: Int?
    public var autoMotorStandbyTimeout: Int?
    public var caseFanSpeedEnabled: Int?
    public var caseFanLevel: Int?
    public var cameraLEDLevel: Int?
    public var debounceTimeout: Int?
    public var debouncePauseTime: Int?
    public var feedMotorCurrent: Int?
    public var sortMotorCurrent: Int?

    enum CodingKeys: String, CodingKey {
        case feedMotorSpeed = "FeedMotorSpeed", feedCycleSteps = "FeedCycleSteps"
        case sortMotorSpeed = "SortMotorSpeed", sortSteps = "SortSteps"
        case notificationDelay = "NotificationDelay", slotDropDelay = "SlotDropDelay"
        case airDropEnabled = "AirDropEnabled", airDropPostDelay = "AirDropPostDelay"
        case airDropPreDelay = "AirDropPreDelay", airDropSignalTime = "AirDropSignalTime"
        case feedHomingOffset = "FeedHomingOffset", sortHomingOffset = "SortHomingOffset"
        case autoMotorStandbyTimeout = "AutoMotorStandbyTimeout"
        case caseFanSpeedEnabled = "CaseFanSpeedEnabled", caseFanLevel = "CaseFanLevel"
        case cameraLEDLevel = "CameraLEDLevel"
        case debounceTimeout = "DebounceTimeout", debouncePauseTime = "DebouncePauseTime"
        case feedMotorCurrent = "FeedMotorCurrent", sortMotorCurrent = "SortMotorCurrent"
    }

    public init(feedMotorSpeed: Int? = nil, feedCycleSteps: Int? = nil, sortMotorSpeed: Int? = nil,
                sortSteps: Int? = nil, notificationDelay: Int? = nil, slotDropDelay: Int? = nil,
                feedHomingOffset: Int? = nil, sortHomingOffset: Int? = nil,
                autoMotorStandbyTimeout: Int? = nil, caseFanLevel: Int? = nil, cameraLEDLevel: Int? = nil,
                debounceTimeout: Int? = nil, debouncePauseTime: Int? = nil,
                feedMotorCurrent: Int? = nil, sortMotorCurrent: Int? = nil) {
        self.feedMotorSpeed = feedMotorSpeed
        self.feedCycleSteps = feedCycleSteps
        self.sortMotorSpeed = sortMotorSpeed
        self.sortSteps = sortSteps
        self.notificationDelay = notificationDelay
        self.slotDropDelay = slotDropDelay
        self.feedHomingOffset = feedHomingOffset
        self.sortHomingOffset = sortHomingOffset
        self.autoMotorStandbyTimeout = autoMotorStandbyTimeout
        self.caseFanLevel = caseFanLevel
        self.cameraLEDLevel = cameraLEDLevel
        self.debounceTimeout = debounceTimeout
        self.debouncePauseTime = debouncePauseTime
        self.feedMotorCurrent = feedMotorCurrent
        self.sortMotorCurrent = sortMotorCurrent
    }

    /// Parses a `getconfig` reply line. Tolerates booleans printed as 0/1 and
    /// non-integer numbers.
    public static func parse(_ line: String) -> BoardSettings? {
        guard line.hasPrefix("{"), let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        var normalized: [String: Int] = [:]
        for (key, value) in object {
            if let n = value as? NSNumber { normalized[key] = n.intValue }
            else if let s = value as? String, let n = Int(s) { normalized[key] = n }
        }
        guard let clean = try? JSONSerialization.data(withJSONObject: normalized) else { return nil }
        return try? JSONDecoder().decode(BoardSettings.self, from: clean)
    }

    /// The setter commands that apply these settings (only non-nil fields), in a stable order.
    public var setterCommands: [SorterCommand] {
        var out: [SorterCommand] = []
        func add(_ key: SetterKey, _ value: Int?) { if let value { out.append(.set(key, value)) } }
        add(.feedSpeed, feedMotorSpeed)
        add(.feedSteps, feedCycleSteps)
        add(.feedHomingOffset, feedHomingOffset)
        add(.sortSpeed, sortMotorSpeed)
        add(.sortSteps, sortSteps)
        add(.sortHomingOffset, sortHomingOffset)
        add(.slotDropDelay, slotDropDelay)
        add(.notificationDelay, notificationDelay)
        add(.autoMotorStandbyTimeout, autoMotorStandbyTimeout)
        add(.debounceTimeout, debounceTimeout)
        add(.debouncePauseTime, debouncePauseTime)
        add(.feedMotorCurrent, feedMotorCurrent)
        add(.sortMotorCurrent, sortMotorCurrent)
        add(.fan, caseFanLevel)
        add(.cameraLEDLevel, cameraLEDLevel)
        return out
    }

    /// Keys whose values differ between `self` (desired) and `reported`, ignoring
    /// keys `reported` does not include.
    public func mismatches(against reported: BoardSettings) -> [String] {
        let mine = Mirror(reflecting: self).children
        let theirs = Dictionary(uniqueKeysWithValues: Mirror(reflecting: reported).children.compactMap { c in
            c.label.map { ($0, c.value as? Int) }
        })
        var out: [String] = []
        for child in mine {
            guard let label = child.label, let want = child.value as? Int,
                  let have = theirs[label] ?? nil else { continue }
            if want != have { out.append("\(label): want \(want), board \(have)") }
        }
        return out
    }
}

// MARK: - Commands

/// Setter keys exactly as the firmware matches them (note camelCase debounce keys).
public enum SetterKey: String, Sendable, CaseIterable {
    case feedSpeed = "feedspeed"
    case feedSteps = "feedsteps"
    case feedHomingOffset = "feedhomingoffset"
    case sortSpeed = "sortspeed"
    case sortSteps = "sortsteps"
    case sortHomingOffset = "sorthomingoffset"
    case slotDropDelay = "slotdropdelay"
    case notificationDelay = "notificationdelay"
    case autoMotorStandbyTimeout = "automotorstandbytimeout"
    case debounceTimeout = "debounceTimeout"
    case debouncePauseTime = "debounceTime"
    case feedMotorCurrent = "feedmotorcurrent"
    case sortMotorCurrent = "sortmotorcurrent"
    case fan = "fan"
    case cameraLEDLevel = "cameraledlevel"

    /// Firmware-accepted range, used to clamp before sending.
    public var range: ClosedRange<Int> {
        switch self {
        case .feedSpeed, .sortSpeed: return 1...100
        case .fan: return 0...100
        case .cameraLEDLevel: return 0...255
        case .feedMotorCurrent, .sortMotorCurrent: return 100...1800
        default: return 0...100_000
        }
    }
}

public enum SorterCommand: Sendable, Equatable, CustomStringConvertible {
    /// Normal run command: arm → previously queued slot, queue `slot`, feed when brass present.
    case sortAndFeed(Int)
    /// Same as `sortAndFeed` but ignores the proximity sensor.
    case forceFeed(Int)
    /// Move arm directly to `slot` and reset the slot queue to it.
    case sortTo(Int)
    case homeFeeder
    case homeSorter
    case set(SetterKey, Int)
    case getConfig
    case version
    case ping
    /// Anything else (serial monitor). Fire-and-forget.
    case raw(String)

    public var wire: String {
        switch self {
        case .sortAndFeed(let s): return "\(s)"
        case .forceFeed(let s): return "xf:\(s)"
        case .sortTo(let s): return "sortto:\(s)"
        case .homeFeeder: return "homefeeder"
        case .homeSorter: return "homesorter"
        case .set(let k, let v): return "\(k.rawValue):\(min(max(v, k.range.lowerBound), k.range.upperBound))"
        case .getConfig: return "getconfig"
        case .version: return "version"
        case .ping: return "ping"
        case .raw(let s): return s
        }
    }

    public var description: String { wire }

    public enum Terminator: Sendable, Equatable { case ok, done, json, version, none }

    public var terminator: Terminator {
        switch self {
        case .sortAndFeed, .forceFeed: return .done
        case .sortTo, .homeFeeder, .homeSorter, .set, .ping: return .ok
        case .getConfig: return .json
        case .version: return .version
        case .raw: return .none
        }
    }

    /// Commands that make the machine move.
    public var isMotion: Bool {
        switch self {
        case .sortAndFeed, .forceFeed, .sortTo, .homeFeeder, .homeSorter: return true
        default: return false
        }
    }

    /// Base timeout. For `sortAndFeed`, each "waiting for brass" heartbeat extends it.
    public var timeout: Duration {
        switch self {
        case .sortAndFeed: return .seconds(10)
        case .forceFeed: return .seconds(10)
        case .getConfig, .version: return .seconds(3)
        default: return .seconds(2)
        }
    }
}

/// A reply that completed a command.
public enum SorterReply: Sendable, Equatable {
    case ok
    case done
    /// The feed was cancelled by `stop` while waiting for brass (no case moved).
    case stopped
    case config(BoardSettings)
    case version(FirmwareVersion)
    case none
}

public enum SorterError: LocalizedError, Equatable, Sendable {
    case notConnected
    case timeout(String)
    case device(String)
    case boardReset
    case disconnected
    case handshakeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected: return "Not connected to the sorter"
        case .timeout(let cmd): return "Sorter did not answer `\(cmd)` in time"
        case .device(let msg): return "Sorter error: \(msg)"
        case .boardReset: return "The sorter board reset unexpectedly"
        case .disconnected: return "The sorter was disconnected"
        case .handshakeFailed(let why): return "Could not talk to the sorter: \(why)"
        }
    }
}
