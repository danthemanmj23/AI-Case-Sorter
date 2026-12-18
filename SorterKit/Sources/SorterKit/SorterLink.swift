//
//  SorterLink.swift
//  SorterKit
//
//  One serial conversation with the sorter board. Commands are sent strictly one
//  at a time; each completes on its own terminator (`ok`, `done`, JSON, version)
//  or times out. Every caller is resumed exactly once: only `finish(_:)` resumes,
//  and it first clears the in-flight slot.
//

import Foundation

public actor SorterLink {

    public enum Event: Sendable, Equatable {
        case sent(String)
        case received(String)
        case waitingForBrass
        /// The board printed `Ready` (booted or reset).
        case ready
        /// Unsolicited error/stall line from the firmware.
        case fault(String)
        case disconnected
    }

    public struct Timing: Sendable {
        /// No motion commands this long after `Ready` (boot homing has no completion message).
        public var motionHoldoffAfterReady: Duration = .seconds(3)
        /// After sending `stop`, how long to wait for a second `done` that would mean a feed did happen.
        public var stopDoneWindow: Duration = .milliseconds(600)
        /// Quiet period before the resync `ping` after a timeout.
        public var resyncDrain: Duration = .milliseconds(300)
        /// The CS7.2 board prints `Ready` ~2.5 s after the port opens (bootloader + setup).
        public var readyTimeout: Duration = .seconds(5)
        /// Multiplier for every command timeout.
        public var timeoutScale: Double = 1
        public init() {}
    }

    public nonisolated let events: AsyncStream<Event>
    private let eventSink: AsyncStream<Event>.Continuation
    private let transport: any SorterTransport
    private let timing: Timing
    private let clock = ContinuousClock()

    private struct Job {
        let id: UInt64
        var command: SorterCommand
        var continuation: CheckedContinuation<SorterReply, any Error>?
        var isResync = false
    }

    private struct InFlight {
        var job: Job
        var deadline: ContinuousClock.Instant
        var stopSent = false
        var firstDoneAfterStop = false
        /// The board reported "waiting for brass" for this feed.
        var waitingForBrass = false
    }

    /// Set by `requestStop()`: any feed that is (or starts) waiting for brass gets `stop`.
    private var stopPending = false
    private var stopDoneWindow: Duration
    private var queue: [Job] = []
    private var inFlight: InFlight?
    private var nextID: UInt64 = 0
    private var isOpen = false
    private var needsResync = false
    private var readyAt: ContinuousClock.Instant?
    private var motionNotBefore: ContinuousClock.Instant?
    private var readyWaiters: [CheckedContinuation<Bool, Never>] = []
    private var handshakeComplete = false
    private var framer = LineFramer()
    private var readerTask: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var holdoffTask: Task<Void, Never>?

    public init(transport: any SorterTransport, timing: Timing = Timing()) {
        self.transport = transport
        self.timing = timing
        self.stopDoneWindow = timing.stopDoneWindow
        (events, eventSink) = AsyncStream<Event>.makeStream(bufferingPolicy: .bufferingNewest(1000))
    }

    // MARK: Lifecycle

    public func open() async throws {
        guard !isOpen else { return }
        let stream = try await transport.open()
        isOpen = true
        readerTask = Task { [weak self] in
            do {
                for try await chunk in stream {
                    await self?.ingest(chunk)
                }
            } catch {}
            await self?.transportEnded()
        }
    }

    public func close() async {
        guard isOpen else { return }
        isOpen = false
        failEverything(with: SorterError.disconnected)
        readerTask?.cancel()
        readerTask = nil
        await transport.close()
        eventSink.yield(.disconnected)
        eventSink.finish()
    }

    /// Waits for `Ready` (or pings if the board didn't reset), then reads version and config.
    public func handshake() async throws -> (version: FirmwareVersion?, settings: BoardSettings?) {
        let sawReady = await waitForReady(timeout: timing.readyTimeout)
        if !sawReady {
            do { _ = try await send(.ping) } catch {
                throw SorterError.handshakeFailed("no reply from the board — is this the sorter's port?")
            }
        }
        var version: FirmwareVersion?
        if case .version(let v)? = try? await send(.version) { version = v }
        var settings: BoardSettings?
        if case .config(let s)? = try? await send(.getConfig) { settings = s }
        handshakeComplete = true
        return (version, settings)
    }

    // MARK: Sending

    /// Sends `command` after all earlier commands have completed and returns its reply.
    @discardableResult
    public func send(_ command: SorterCommand) async throws -> SorterReply {
        guard isOpen else { throw SorterError.notConnected }
        let id = nextID
        nextID += 1
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<SorterReply, any Error>) in
                enqueue(Job(id: id, command: command, continuation: c))
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    /// Asks the board to abandon a feed that is waiting for brass. Sticky: if the current
    /// feed hasn't reported "waiting for brass" yet, `stop` is sent as soon as it does.
    /// The pending feed then completes with `.stopped` (or `.done` if a case was fed after all).
    /// Call `clearStopRequest()` before starting a new run.
    public func requestStop() async {
        stopPending = true
        await sendStopIfWaiting()
    }

    public func clearStopRequest() { stopPending = false }

    /// Kept for callers that only want to stop a feed that is already waiting.
    public func stopWaitingFeed() async { await requestStop() }

    /// How long after the first `done` following `stop` to wait for a second one. The board
    /// prints the stop's `done` after its notification delay, so this must exceed it.
    public func setNotificationDelay(_ milliseconds: Int) {
        stopDoneWindow = max(timing.stopDoneWindow, .milliseconds(milliseconds) + timing.stopDoneWindow)
    }

    private func sendStopIfWaiting() async {
        guard isOpen, stopPending, var flight = inFlight, flight.job.command.terminator == .done,
              flight.waitingForBrass, !flight.stopSent else { return }
        flight.stopSent = true
        // If no `done` ever comes (e.g. a latched feed error), treat it as stopped, not a timeout.
        flight.deadline = clock.now + stopDoneWindow + .seconds(2) * timing.timeoutScale
        inFlight = flight
        armWatchdog(flight.job.id)
        await writeLine("stop")
    }

    public var isBusy: Bool { inFlight != nil || !queue.isEmpty }

    /// True while the in-flight feed is waiting for brass (hopper empty).
    public var isWaitingForBrass: Bool { inFlight?.waitingForBrass ?? false }

    // MARK: Queue

    private func enqueue(_ job: Job) {
        guard isOpen else {
            job.continuation?.resume(throwing: SorterError.notConnected)
            return
        }
        // Coalesce setters: a newer value for the same key replaces a queued older one.
        if case .set(let key, _) = job.command,
           let index = queue.firstIndex(where: { if case .set(key, _) = $0.command { return true }; return false }) {
            queue[index].continuation?.resume(returning: .ok)
            queue[index] = job
        } else {
            queue.append(job)
        }
        pump()
    }

    private func pump() {
        guard isOpen, inFlight == nil else { return }
        if needsResync {
            needsResync = false
            let job = Job(id: nextID, command: .ping, continuation: nil, isResync: true)
            nextID += 1
            start(job, delay: timing.resyncDrain)
            return
        }
        guard let next = queue.first else { return }
        if next.command.isMotion, let notBefore = motionNotBefore, clock.now < notBefore {
            if holdoffTask == nil {
                holdoffTask = Task { [weak self] in
                    try? await Task.sleep(until: notBefore, clock: .continuous)
                    await self?.holdoffElapsed()
                }
            }
            return
        }
        queue.removeFirst()
        start(next, delay: nil)
    }

    private func holdoffElapsed() {
        holdoffTask = nil
        pump()
    }

    private func start(_ job: Job, delay: Duration?) {
        let timeout = job.command.timeout * timing.timeoutScale
        inFlight = InFlight(job: job, deadline: clock.now + (delay ?? .zero) + timeout)
        let id = job.id
        Task {
            if let delay { try? await Task.sleep(for: delay) }
            await self.transmit(id)
        }
    }

    private func transmit(_ id: UInt64) async {
        guard let flight = inFlight, flight.job.id == id else { return }
        do {
            try await transport.write(Array((flight.job.command.wire + "\n").utf8))
            eventSink.yield(.sent(flight.job.command.wire))
        } catch {
            finish(id, .failure(SorterError.disconnected))
            return
        }
        guard inFlight?.job.id == id else { return }  // already answered while we were writing
        if flight.job.command.terminator == .none {
            finish(id, .success(.none))
        } else {
            armWatchdog(id)
        }
    }

    private func writeLine(_ line: String) async {
        do {
            try await transport.write(Array((line + "\n").utf8))
            eventSink.yield(.sent(line))
        } catch {}
    }

    private func finish(_ id: UInt64, _ result: Result<SorterReply, any Error>) {
        guard let flight = inFlight, flight.job.id == id else { return }
        inFlight = nil
        watchdog?.cancel()
        watchdog = nil
        if case .failure(let error) = result, case SorterError.timeout = error {
            needsResync = true
        }
        flight.job.continuation?.resume(with: result)
        pump()
    }

    private func cancel(_ id: UInt64) {
        if let index = queue.firstIndex(where: { $0.id == id }) {
            let job = queue.remove(at: index)
            job.continuation?.resume(throwing: CancellationError())
        } else if var flight = inFlight, flight.job.id == id, let c = flight.job.continuation {
            // Already on the wire: answer the caller now, but keep the slot until the
            // board replies so the next command can't consume this command's reply.
            flight.job.continuation = nil
            inFlight = flight
            c.resume(throwing: CancellationError())
        }
    }

    private func failEverything(with error: any Error) {
        let pending = queue
        queue.removeAll()
        if let flight = inFlight {
            inFlight = nil
            flight.job.continuation?.resume(throwing: error)
        }
        for job in pending { job.continuation?.resume(throwing: error) }
        watchdog?.cancel()
        watchdog = nil
        holdoffTask?.cancel()
        holdoffTask = nil
        for waiter in readyWaiters { waiter.resume(returning: false) }
        readyWaiters.removeAll()
    }

    // MARK: Timeouts

    private func armWatchdog(_ id: UInt64) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                guard let deadline = await self?.deadline(for: id) else { return }
                try? await Task.sleep(until: deadline, clock: .continuous)
                if Task.isCancelled { return }
                if await self?.expireIfDue(id) ?? true { return }
            }
        }
    }

    private func deadline(for id: UInt64) -> ContinuousClock.Instant? {
        guard let flight = inFlight, flight.job.id == id else { return nil }
        return flight.deadline
    }

    /// Returns true when the job is finished (timed out or gone), false if the deadline moved.
    private func expireIfDue(_ id: UInt64) -> Bool {
        guard let flight = inFlight, flight.job.id == id else { return true }
        guard clock.now >= flight.deadline else { return false }
        if flight.stopSent {
            // Only the `stop` reply arrived (or none, if the board had a latched feed error):
            // the feed never happened.
            if !flight.firstDoneAfterStop { needsResync = true }
            finish(id, .success(.stopped))
        } else if flight.job.isResync {
            finish(id, .success(.none))
        } else {
            finish(id, .failure(SorterError.timeout(flight.job.command.wire)))
        }
        return true
    }

    // MARK: Ready

    private func waitForReady(timeout: Duration) async -> Bool {
        if readyAt != nil { return true }
        guard isOpen else { return false }
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            readyWaiters.append(c)
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                await self?.readyWaitTimedOut()
            }
        }
    }

    private func readyWaitTimedOut() {
        for waiter in readyWaiters { waiter.resume(returning: readyAt != nil) }
        readyWaiters.removeAll()
    }

    // MARK: Receiving

    private func ingest(_ bytes: [UInt8]) {
        for line in framer.append(bytes) {
            eventSink.yield(.received(line))
            handle(line)
        }
    }

    private func handle(_ line: String) {
        let lower = line.lowercased()

        if lower == "ready" {
            readyAt = clock.now
            motionNotBefore = clock.now + timing.motionHoldoffAfterReady
            for waiter in readyWaiters { waiter.resume(returning: true) }
            readyWaiters.removeAll()
            eventSink.yield(.ready)
            if handshakeComplete, let flight = inFlight {
                finish(flight.job.id, .failure(SorterError.boardReset))
            }
            return
        }

        if lower.contains("waiting for brass") {
            eventSink.yield(.waitingForBrass)
            if var flight = inFlight, case .sortAndFeed = flight.job.command, !flight.stopSent {
                flight.deadline = clock.now + flight.job.command.timeout * timing.timeoutScale
                flight.waitingForBrass = true
                inFlight = flight
                if stopPending { Task { await self.sendStopIfWaiting() } }
            }
            return
        }

        if lower.hasPrefix("error:") {
            let message = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            if let flight = inFlight, flight.job.command.terminator == .done {
                needsResync = true
                finish(flight.job.id, .failure(SorterError.device(message)))
            } else {
                eventSink.yield(.fault(message))
            }
            return
        }

        if lower.hasPrefix("stall") {
            eventSink.yield(.fault(line))
            return
        }

        guard var flight = inFlight else { return }  // stray reply; already logged
        let id = flight.job.id
        switch flight.job.command.terminator {
        case .ok:
            if lower == "ok" { finish(id, .success(.ok)) }
        case .done:
            guard lower == "done" else { return }
            if flight.stopSent {
                if flight.firstDoneAfterStop {
                    // Second `done`: the first was a real feed, this one is the stop's.
                    finish(id, .success(.done))
                } else {
                    flight.firstDoneAfterStop = true
                    flight.deadline = clock.now + stopDoneWindow
                    inFlight = flight
                    armWatchdog(id)  // the deadline moved earlier: re-arm so it fires on time
                }
            } else {
                finish(id, .success(.done))
            }
        case .json:
            if line.hasPrefix("{") {
                if let settings = BoardSettings.parse(line) {
                    finish(id, .success(.config(settings)))
                } else {
                    finish(id, .failure(SorterError.device("unreadable config: \(line)")))
                }
            }
        case .version:
            if let version = FirmwareVersion(line) { finish(id, .success(.version(version))) }
        case .none:
            break
        }
    }

    private func transportEnded() {
        guard isOpen else { return }
        isOpen = false
        failEverything(with: SorterError.disconnected)
        eventSink.yield(.disconnected)
        eventSink.finish()
    }
}
