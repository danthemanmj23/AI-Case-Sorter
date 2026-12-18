import Foundation
import Testing
@testable import SorterKit

/// Fast timings so the suite runs in seconds.
func fastTiming() -> SorterLink.Timing {
    var t = SorterLink.Timing()
    t.motionHoldoffAfterReady = .milliseconds(5)
    t.stopDoneWindow = .milliseconds(80)
    t.resyncDrain = .milliseconds(10)
    t.readyTimeout = .milliseconds(300)
    t.timeoutScale = 0.05   // 10 s feed → 0.5 s, 2 s setter → 0.1 s
    return t
}

func fastSim(hopper: [SimCase] = [], camera: SimCase? = nil, transit: SimCase? = nil) -> SimulatedFirmware {
    var c = SimulatedFirmware.Config()
    c.bootDelay = .milliseconds(5)
    c.feedDuration = .milliseconds(1)
    c.sortDuration = .zero
    c.doneDelay = .zero
    c.heartbeatInterval = .milliseconds(20)
    return SimulatedFirmware(config: c, hopper: hopper, camera: camera, transit: transit)
}

func connected(_ sim: SimulatedFirmware) async throws -> SorterLink {
    let link = SorterLink(transport: sim, timing: fastTiming())
    try await link.open()
    _ = try await link.handshake()
    return link
}

@Suite struct SorterLinkTests {
    @Test func handshakeReadsVersionAndConfig() async throws {
        let sim = fastSim()
        let link = SorterLink(transport: sim, timing: fastTiming())
        try await link.open()
        let (version, settings) = try await link.handshake()
        #expect(version?.minimumBoard == 6)
        let reported = try #require(settings)
        #expect(SimulatedFirmware.defaultSettings.mismatches(against: reported).isEmpty)
        #expect(reported.feedMotorSpeed == 90)
        await link.close()
    }

    @Test func pushedProfileIsReportedBack() async throws {
        let sim = fastSim()
        let link = try await connected(sim)
        var profile = HardwareConfig()
        profile.feedSpeed = 42
        profile.motorStandby = 30
        for command in profile.boardSettings.setterCommands { try await link.send(command) }
        let reply = try await link.send(.getConfig)
        guard case .config(let reported) = reply else { Issue.record("no config"); return }
        #expect(profile.boardSettings.mismatches(against: reported).isEmpty)
        #expect(await sim.settings.autoMotorStandbyTimeout == 30)
        await link.close()
    }

    @Test func settersForTheSameKeyCoalesce() async throws {
        let sim = fastSim()
        let link = try await connected(sim)
        // Occupy the link so the setters queue up behind a feed that waits for brass.
        async let feed = link.send(.sortAndFeed(1))
        try await Task.sleep(for: .milliseconds(30))
        async let a = link.send(.set(.cameraLEDLevel, 10))
        async let b = link.send(.set(.cameraLEDLevel, 20))
        async let c = link.send(.set(.cameraLEDLevel, 30))
        try await Task.sleep(for: .milliseconds(30))
        await sim.addToHopper([SimCase(id: 1, label: "FC")])
        _ = try await (feed, a, b, c)
        let sent = await sim.received.filter { $0.hasPrefix("cameraledlevel") }
        #expect(sent.count < 3)
        #expect(sent.last == "cameraledlevel:30")
        await link.close()
    }

    @Test func strayDoneIsNotMatchedToTheNextCommand() async throws {
        let sim = fastSim(hopper: (0..<3).map { SimCase(id: $0, label: "FC") })
        let link = try await connected(sim)
        // `stop` while idle yields a stray `done` the link never asked for.
        try await link.send(.raw("stop"))
        try await Task.sleep(for: .milliseconds(20))
        let reply = try await link.send(.ping)
        #expect(reply == .ok)
        let feed = try await link.send(.sortAndFeed(2))
        #expect(feed == .done)
        #expect(await sim.feedCount == 1)
        await link.close()
    }

    @Test func timeoutThenResyncRecovers() async throws {
        let sim = fastSim()
        let link = try await connected(sim)
        await sim.setUnresponsive(true)
        await #expect(throws: SorterError.timeout("ping")) { try await link.send(.ping) }
        await sim.setUnresponsive(false)
        #expect(try await link.send(.version) != .ok)  // resync ping runs first, then version
        await link.close()
    }

    @Test func overtravelFailsTheFeed() async throws {
        let sim = fastSim(hopper: [SimCase(id: 1, label: "FC")])
        let link = try await connected(sim)
        await sim.setOvertravelOnNextFeed(true)
        await #expect(throws: SorterError.device("feed overtravel detected")) { try await link.send(.sortAndFeed(1)) }
        #expect(try await link.send(.ping) == .ok)
        await link.close()
    }

    @Test func stopWhileWaitingForBrassReportsStopped() async throws {
        let sim = fastSim()
        var timing = fastTiming()
        timing.timeoutScale = 1  // real 10 s feed timeout
        let link = SorterLink(transport: sim, timing: timing)
        try await link.open()
        _ = try await link.handshake()
        async let feed = link.send(.sortAndFeed(3))
        while !(await link.isWaitingForBrass) { try await Task.sleep(for: .milliseconds(5)) }
        let stoppedAt = ContinuousClock.now
        await link.stopWaitingFeed()
        #expect(try await feed == .stopped)
        // Must resolve after the stop window, not after the (much longer) feed timeout.
        #expect(ContinuousClock.now - stoppedAt < .milliseconds(300))
        #expect(await sim.feedCount == 0)
        await link.close()
    }

    @Test func boardResetFailsTheInFlightCommand() async throws {
        let sim = fastSim()
        let link = try await connected(sim)
        let feed = Task { try await link.send(.sortAndFeed(1)) }  // waits for brass
        try await Task.sleep(for: .milliseconds(30))
        await sim.simulateReset()
        await #expect(throws: SorterError.boardReset) { try await feed.value }
        await link.close()
    }

    @Test func unplugFailsPendingCommands() async throws {
        let sim = fastSim()
        let link = try await connected(sim)
        let feed = Task { try await link.send(.sortAndFeed(1)) }
        try await Task.sleep(for: .milliseconds(30))
        await sim.unplug()
        await #expect(throws: SorterError.disconnected) { try await feed.value }
        await #expect(throws: SorterError.notConnected) { try await link.send(.ping) }
    }
}
