//
//  RunEngine.swift
//  SorterKit
//
//  The sorting loop. Owned by the app (not a view), so switching tabs doesn't
//  stop a run. Each cycle: fresh frame (captured after the last `done`) →
//  classify → choose slot → send `N` (normal feed, waits for brass) → await `done`.
//  Counters and the arm position update when a case actually drops, one feed
//  after it was photographed (see `SorterPipeline`).
//

import Foundation
import Observation

/// Supplies camera frames. `frame(after:)` must return a frame captured strictly
/// after `instant`, so a frame is never taken while the wheel is still moving.
public protocol FrameSource: Sendable {
    associatedtype Frame: Sendable
    func frame(after instant: ContinuousClock.Instant) async throws -> Frame
}

public protocol FrameClassifier: Sendable {
    associatedtype Frame: Sendable
    /// Returns nil when no case is visible in the frame (empty pocket).
    func classify(_ frame: Frame) async throws -> Classification?
}

public struct RunSettings: Sendable {
    /// Headstamp label → slot. Unbound labels go to slot 0.
    public var bindings: [String: Int]
    /// 0...1. Default floor: used by bins without their own, and for headstamps that belong
    /// to the catch-all (below it they're reported as low confidence).
    public var confidenceFloor: Double
    /// Slot → floor (0...1) overriding `confidenceFloor` for that bin.
    public var binFloors: [Int: Double]
    /// Auto-fill: empty bins, in the order they're handed out. The first time a headstamp with
    /// no bin is classified confidently (at the next bin's floor), it gets that bin for the
    /// rest of the run. Empty = off.
    public var autoFillBins: [Int]
    /// Pause between cycles.
    public var interCyclePause: Duration
    /// Extra wait after `done` before the frame may be captured.
    public var settleDelay: Duration
    /// True: use the normal run command, which waits for the brass sensor.
    /// False (no/unreliable sensor): force-feed every cycle and stop after
    /// `emptyPocketLimit` consecutive empty pockets.
    public var useBrassSensor: Bool
    public var emptyPocketLimit: Int

    public init(bindings: [String: Int], confidenceFloor: Double, binFloors: [Int: Double] = [:],
                autoFillBins: [Int] = [],
                interCyclePause: Duration = .zero, settleDelay: Duration = .milliseconds(100),
                useBrassSensor: Bool = true, emptyPocketLimit: Int = 3) {
        self.bindings = bindings
        self.confidenceFloor = confidenceFloor
        self.binFloors = binFloors
        self.autoFillBins = autoFillBins
        self.interCyclePause = interCyclePause
        self.settleDelay = settleDelay
        self.useBrassSensor = useBrassSensor
        self.emptyPocketLimit = emptyPocketLimit
    }

    public func floor(forSlot slot: Int) -> Double { binFloors[slot] ?? confidenceFloor }

    /// Auto-fill: binds a confidently classified headstamp that has no bin to the next free bin.
    /// Returns that bin, or nil (off, bins used up, already bound, or not confident enough).
    public mutating func autoBind(_ result: Classification?) -> Int? {
        guard let result, let bin = autoFillBins.first, bindings[result.label] == nil,
              result.confidence >= floor(forSlot: bin) else { return nil }
        autoFillBins.removeFirst()
        bindings[result.label] = bin
        return bin
    }

    /// A bound headstamp drops in its bin if it reaches that bin's floor; otherwise it goes to
    /// the catch-all as low confidence. An unbound headstamp goes to the catch-all, and is low
    /// confidence below the default floor.
    public func slot(for result: Classification?) -> (slot: Int, lowConfidence: Bool) {
        guard let result else { return (0, false) }
        if let slot = bindings[result.label] {
            return result.confidence >= floor(forSlot: slot) ? (slot, false) : (0, true)
        }
        return (0, result.confidence < confidenceFloor)
    }
}

@MainActor
@Observable
public final class RunEngine<Source: FrameSource, Classifier: FrameClassifier>
where Source.Frame == Classifier.Frame {

    public typealias Frame = Source.Frame

    public enum Phase: Equatable, Sendable {
        case idle
        case preparing
        case running
        case stopping
        case faulted(String)

        public var isActive: Bool {
            switch self {
            case .preparing, .running, .stopping: return true
            default: return false
            }
        }
    }

    public private(set) var phase: Phase = .idle
    public private(set) var pipeline = SorterPipeline() {
        didSet { pipelineUpdatedAt = .now }
    }
    /// When the engine last learned where the arm is.
    public private(set) var pipelineUpdatedAt: ContinuousClock.Instant?
    /// Most recent classification of the case under the camera.
    public private(set) var lastClassification: Classification?
    public private(set) var slotCounts: [Int: Int] = [:]
    public private(set) var labelCounts: [String: Int] = [:]
    public private(set) var totalSorted = 0
    public private(set) var lowConfidenceCount = 0
    /// Confident cases that went to the catch-all because their headstamp has no bin — i.e.
    /// what's in the catch-all tray. Kept across Stop/Start; cleared when the catch-all's count
    /// is reset (tray emptied) or all counts are. Candidates for the next run's bins.
    public private(set) var catchAllCounts: [String: Int] = [:]
    /// Bins auto-fill gave a headstamp during the current (or last) run: bin → headstamp.
    public private(set) var autoAssigned: [Int: String] = [:]
    /// Pause between cycles. Read every cycle, so changes apply from the next case.
    public var interCyclePause: Duration = .zero
    public private(set) var stopRequested = false
    /// Why the last run ended on its own (e.g. out of brass), if it did.
    public private(set) var endReason: String?

    /// Called for every case that goes to slot 0 because confidence was below the floor.
    @ObservationIgnored public var onLowConfidence: (@MainActor (Frame, Classification) -> Void)?
    /// Called when auto-fill gives a headstamp an empty bin (headstamp, bin), before that case is sorted.
    @ObservationIgnored public var onAutoAssigned: (@MainActor (String, Int) -> Void)?
    /// Called for every classified frame (e.g. "store images during run").
    @ObservationIgnored public var onClassified: (@MainActor (Frame, Classification?, Int) -> Void)?

    @ObservationIgnored private let source: Source
    @ObservationIgnored private let classifier: Classifier
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var link: SorterLink?
    @ObservationIgnored private let clock = ContinuousClock()

    public init(source: Source, classifier: Classifier) {
        self.source = source
        self.classifier = classifier
    }

    /// Where the arm physically is (nil = unknown).
    public var armSlot: Int? { pipeline.armSlot }
    /// Where the arm goes on the next feed.
    public var queuedSlot: Int? { pipeline.queuedSlot }

    /// Zeroes one tray's count (emptied, or reassigned to a different headstamp).
    public func resetCount(forSlot slot: Int) {
        slotCounts[slot] = nil
        if slot == 0 { catchAllCounts = [:] }
    }

    public func resetCounters() {
        catchAllCounts = [:]
        slotCounts = [:]
        labelCounts = [:]
        totalSorted = 0
        lowConfidenceCount = 0
    }

    /// Starts sorting. Pass `resumingFrom` (see `SorterPipeline.resumedForRun()`) when the
    /// wheel state is known, so a case already in transit still reaches its queued bin;
    /// otherwise the run starts with `sortto:0` and any leftover case goes to the catch-all.
    public func start(link: SorterLink, settings: RunSettings, resumingFrom known: SorterPipeline? = nil) {
        guard !phase.isActive else { return }
        self.link = link
        stopRequested = false
        endReason = nil
        autoAssigned = [:]
        interCyclePause = settings.interCyclePause
        phase = .preparing
        task = Task { await self.run(link: link, settings: settings, resumingFrom: known) }
    }

    /// Finishes the current cycle, then drops the cases still on the wheel into their bins.
    public func stop() {
        guard phase.isActive else { return }
        stopRequested = true
        if let link { Task { await link.requestStop() } }
    }

    /// Waits until the loop has fully stopped.
    public func waitUntilFinished() async {
        await task?.value
    }

    private func run(link: SorterLink, settings: RunSettings, resumingFrom known: SorterPipeline?) async {
        var settings = settings  // auto-fill adds bindings as new headstamps show up
        do {
            await link.clearStopRequest()
            if let known {
                pipeline = known
            } else {
                try await link.send(.sortTo(0))
                pipeline = SorterPipeline()
                pipeline.didSortTo(0)
            }
            var lastMotion = clock.now
            var emptyInARow = 0
            phase = .running

            cycle: while !stopRequested {
                let frame = try await source.frame(after: lastMotion + settings.settleDelay)
                if stopRequested { break }
                let result = try await classifier.classify(frame)
                if stopRequested { break }
                lastClassification = result
                if result == nil {
                    emptyInARow += 1
                    if !settings.useBrassSensor && emptyInARow >= settings.emptyPocketLimit {
                        endReason = "Out of brass: \(emptyInARow) empty pockets in a row"
                        break cycle
                    }
                } else {
                    emptyInARow = 0
                }
                if let result, let bin = settings.autoBind(result) {
                    autoAssigned[bin] = result.label
                    slotCounts[bin] = nil  // a fresh tray for the new headstamp
                    onAutoAssigned?(result.label, bin)
                }
                let (slot, lowConfidence) = settings.slot(for: result)
                pipeline.classifyCamera(label: result?.label, slot: slot, lowConfidence: lowConfidence)
                onClassified?(frame, result, slot)
                if lowConfidence, let result {
                    lowConfidenceCount += 1
                    onLowConfidence?(frame, result)
                }

                let command: SorterCommand = settings.useBrassSensor ? .sortAndFeed(slot) : .forceFeed(slot)
                switch try await link.send(command) {
                case .stopped:
                    pipeline.didStopWithoutFeed(command: slot)
                    break cycle
                default:
                    record(pipeline.didFeed(command: slot))
                    lastMotion = clock.now
                }
                if interCyclePause > .zero {
                    try await Task.sleep(for: interCyclePause)
                }
            }

            phase = .stopping
            try await drain(link: link)
            await link.clearStopRequest()
            phase = .idle
        } catch is CancellationError {
            phase = .idle
        } catch {
            phase = .faulted(error.localizedDescription)
        }
    }

    private func drain(link: SorterLink) async throws {
        for command in pipeline.drainPlan() {
            try await link.send(command)
            switch command {
            case .sortTo(let slot): pipeline.didSortTo(slot)
            case .forceFeed(let slot): record(pipeline.didFeed(command: slot))
            default: break
            }
        }
    }

    private func record(_ drop: SorterPipeline.Drop?) {
        // A nil label means the pocket was photographed empty: nothing actually dropped.
        guard let drop, let label = drop.label else { return }
        slotCounts[drop.bin, default: 0] += 1
        labelCounts[label, default: 0] += 1
        if drop.bin == 0 && !drop.lowConfidence { catchAllCounts[label, default: 0] += 1 }
        totalSorted += 1
    }
}
