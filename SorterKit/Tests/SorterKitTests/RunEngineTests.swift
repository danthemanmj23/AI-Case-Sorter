import Foundation
import Testing
@testable import SorterKit

@Suite struct PipelineTests {
    @Test func caseLandsInItsSlotOneFeedLater() {
        var p = SorterPipeline()
        p.didSortTo(0)
        p.classifyCamera(label: "A", slot: 3)
        #expect(p.didFeed(command: 3) == nil)          // unknown transit case dropped into 0
        p.classifyCamera(label: "B", slot: 5)
        #expect(p.didFeed(command: 5) == .init(label: "A", bin: 3))
        #expect(p.armSlot == 3)
        #expect(p.queuedSlot == 5)
    }

    @Test func emptyPocketsAreNotDrained() {
        var p = SorterPipeline()
        p.didSortTo(0)
        p.classifyCamera(label: nil, slot: 0)          // empty pocket photographed at start
        p.didStopWithoutFeed(command: 0)               // waited for brass, then Stop
        #expect(p.drainPlan().isEmpty)                 // nothing real on the wheel: no feeds
    }

    @Test func drainAfterStoppedFeedReordersQueue() {
        var p = SorterPipeline()
        p.didSortTo(0)
        p.classifyCamera(label: "A", slot: 2); p.didFeed(command: 2)
        p.classifyCamera(label: "B", slot: 4); p.didFeed(command: 4)
        p.classifyCamera(label: "C", slot: 6); p.didStopWithoutFeed(command: 6)
        // B is in transit (slot 4) but the queue now holds 6.
        #expect(p.drainPlan() == [.sortTo(4), .forceFeed(6), .forceFeed(0)])
    }
}

@MainActor
@Suite(.serialized) struct RunEngineTests {
    typealias Engine = RunEngine<SimFrameSource, SimClassifier>

    static let labels = ["FC", "WIN", "PMC", "LC", "HRN", "FED", "TUL", "CBC", "PPU", "RARE"]

    func run(cases: [SimCase], bindings: [String: Int], lowConfidence: Set<String> = [],
             transit: SimCase? = nil, configure: ((SimulatedFirmware) async -> Void)? = nil)
        async throws -> (SimulatedFirmware, Engine) {
        let sim = fastSim(hopper: cases, transit: transit)
        let link = try await connected(sim)
        let engine = Engine(source: SimFrameSource(firmware: sim), classifier: SimClassifier(lowConfidence: lowConfidence))
        await configure?(sim)
        engine.start(link: link, settings: RunSettings(bindings: bindings, confidenceFloor: 0.3, settleDelay: .zero))
        // Run until the hopper is empty and the board is waiting for brass, then stop.
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline {
            if case .faulted = engine.phase { break }
            if await sim.hopper.isEmpty, await link.isWaitingForBrass { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        engine.stop()
        await engine.waitUntilFinished()
        await link.close()
        return (sim, engine)
    }

    @Test func fiveHundredCasesLandInTheirBins() async throws {
        var rng = SystemRandomNumberGenerator()
        let cases = (0..<500).map { SimCase(id: $0, label: Self.labels.randomElement(using: &rng)!) }
        // Random bindings for 7 labels; "PPU" and "RARE" stay unbound; "CBC" is low confidence.
        var bindings: [String: Int] = [:]
        for (i, label) in Self.labels.prefix(7).shuffled().enumerated() { bindings[label] = i + 1 }
        let (sim, engine) = try await run(cases: cases, bindings: bindings, lowConfidence: ["CBC"])

        #expect(engine.phase == .idle)
        let bins = await sim.bins
        var placed = 0
        for (bin, contents) in bins {
            for c in contents {
                #expect(bin == (bindings[c.label] ?? 0), "case \(c.id) \(c.label) landed in \(bin)")
                placed += 1
            }
        }
        #expect(placed == 500)
        #expect(engine.totalSorted == 500)
        #expect(engine.slotCounts.values.reduce(0, +) == 500)
        #expect(engine.lowConfidenceCount == cases.filter { $0.label == "CBC" }.count)
        // Catch-all candidates: confident unbound headstamps only (CBC was low confidence).
        let unbound = Set(Self.labels).subtracting(bindings.keys).subtracting(["CBC"])
        #expect(Set(engine.catchAllCounts.keys) == unbound.intersection(Set(cases.map(\.label))))
        for label in unbound { #expect(engine.catchAllCounts[label, default: 0] == cases.filter { $0.label == label }.count) }
    }

    @Test func catchAllTallyOutlivesStopAndClearsWhenTrayIsReset() async throws {
        let sim = fastSim()
        let link = try await connected(sim)
        let engine = Engine(source: SimFrameSource(firmware: sim), classifier: SimClassifier(lowConfidence: []))
        for (run, batch) in [5, 3].enumerated() {
            await sim.addToHopper((0..<batch).map { SimCase(id: run * 100 + $0, label: "PPU") })
            engine.start(link: link, settings: RunSettings(bindings: ["FC": 1], confidenceFloor: 0.3, settleDelay: .zero))
            let deadline = ContinuousClock.now + .seconds(30)
            while ContinuousClock.now < deadline {
                if await sim.hopper.isEmpty, await link.isWaitingForBrass { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            engine.stop()
            await engine.waitUntilFinished()
        }
        await link.close()
        #expect(engine.catchAllCounts["PPU"] == 8)   // both runs, not just the last
        engine.resetCount(forSlot: 3)
        #expect(engine.catchAllCounts["PPU"] == 8)
        engine.resetCount(forSlot: 0)                // catch-all tray emptied
        #expect(engine.catchAllCounts.isEmpty)
    }

    @Test func autoFillSortsEachNewHeadstampIntoItsOwnBin() async throws {
        // FC pinned to bin 1; bins 2–3 fill as headstamps show up; CBC is never sure enough.
        let order = ["FC", "PMC", "CBC", "LC", "PMC", "WIN", "FC", "LC", "WIN"]
        let sim = fastSim(hopper: order.enumerated().map { SimCase(id: $0.offset, label: $0.element) })
        let link = try await connected(sim)
        let engine = Engine(source: SimFrameSource(firmware: sim), classifier: SimClassifier(lowConfidence: ["CBC"]))
        var announced: [String] = []
        engine.onAutoAssigned = { label, bin in announced.append("\(label)→\(bin)") }
        engine.start(link: link, settings: RunSettings(bindings: ["FC": 1], confidenceFloor: 0.3,
                                                      autoFillBins: [2, 3], settleDelay: .zero))
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if await sim.hopper.isEmpty, await link.isWaitingForBrass { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        engine.stop()
        await engine.waitUntilFinished()
        await link.close()
        let bins = await sim.bins
        #expect(bins[1]?.map(\.label) == ["FC", "FC"])
        #expect(bins[2]?.map(\.label) == ["PMC", "PMC"])     // first new headstamp → first empty bin
        #expect(bins[3]?.map(\.label) == ["LC", "LC"])
        #expect(Set(bins[0]?.map(\.label) ?? []) == ["CBC", "WIN"])  // unsure, and no bin left
        #expect(announced == ["PMC→2", "LC→3"])
        #expect(engine.autoAssigned == [2: "PMC", 3: "LC"])
        #expect(engine.catchAllCounts == ["WIN": 2])
    }

    @Test func unknownCaseInTransitAtStartGoesToRejectBin() async throws {
        let stray = SimCase(id: 999, label: "FC")
        let cases = (0..<10).map { SimCase(id: $0, label: "WIN") }
        let (sim, engine) = try await run(cases: cases, bindings: ["FC": 1, "WIN": 2], transit: stray)
        let bins = await sim.bins
        #expect(bins[0] == [stray])
        #expect(bins[2]?.count == 10)
        #expect(engine.totalSorted == 10)  // the stray isn't counted
    }

    @Test func runResumesAfterSortWhileTraining() async throws {
        // Training fed a labeled case with `xf:3`: it's in transit, queued for slot 3.
        let labeled = SimCase(id: 77, label: "WIN")
        let sim = fastSim(hopper: (0..<5).map { SimCase(id: $0, label: "FC") }, camera: labeled)
        let link = try await connected(sim)
        var manual = SorterPipeline()
        manual.didSortTo(0)                       // board homed at boot
        try await link.send(.forceFeed(3))        // Sort While Training: camera case → bin 3
        manual.didFeed(command: 3)
        let engine = Engine(source: SimFrameSource(firmware: sim), classifier: SimClassifier())
        engine.start(link: link, settings: RunSettings(bindings: ["FC": 1], confidenceFloor: 0.3, settleDelay: .zero),
                     resumingFrom: manual.resumedForRun())
        while true {
            let empty = await sim.hopper.isEmpty
            let waiting = await link.isWaitingForBrass
            if empty && waiting { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        engine.stop()
        await engine.waitUntilFinished()
        let bins = await sim.bins
        #expect(bins[3] == [labeled])
        #expect(bins[1]?.count == 5)
        await link.close()
    }

    @Test func stopBeforeFirstHeartbeatStillStops() async throws {
        let sim = fastSim()   // empty hopper: the first feed will wait
        let link = try await connected(sim)
        let engine = Engine(source: SimFrameSource(firmware: sim), classifier: SimClassifier())
        engine.start(link: link, settings: RunSettings(bindings: [:], confidenceFloor: 0.3, settleDelay: .zero))
        // Stop right after the feed command is on the wire, before the first heartbeat.
        while !(await sim.received.contains(where: { $0.first?.isNumber == true })) {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(!(await link.isWaitingForBrass))
        engine.stop()
        let deadline = ContinuousClock.now + .seconds(2)
        while engine.phase.isActive && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.phase == .idle)
        #expect(await sim.feedCount == 0)
        await link.close()
    }

    @Test func forceFeedModeStopsWhenOutOfBrass() async throws {
        let cases = (0..<6).map { SimCase(id: $0, label: "FC") }
        let sim = fastSim(hopper: cases)
        let link = try await connected(sim)
        let engine = Engine(source: SimFrameSource(firmware: sim), classifier: SimClassifier())
        engine.start(link: link, settings: RunSettings(bindings: ["FC": 2], confidenceFloor: 0.3,
                                                       settleDelay: .zero, useBrassSensor: false))
        await engine.waitUntilFinished()
        #expect(engine.phase == .idle)
        #expect(engine.endReason?.contains("Out of brass") == true)
        #expect(await sim.bins[2]?.count == 6)   // every case reached its bin before it stopped
        #expect(engine.totalSorted == 6)
        await link.close()
    }

    @Test func overtravelFaultsTheRun() async throws {
        let cases = (0..<20).map { SimCase(id: $0, label: "FC") }
        let (_, engine) = try await run(cases: cases, bindings: ["FC": 1]) { sim in
            await sim.setOvertravelOnNextFeed(true)
        }
        guard case .faulted(let message) = engine.phase else {
            Issue.record("expected a fault, got \(engine.phase)")
            return
        }
        #expect(message.contains("overtravel"))
    }

    @Test func boardResetMidRunFaultsTheRun() async throws {
        let sim = fastSim(hopper: (0..<5).map { SimCase(id: $0, label: "FC") })
        let link = try await connected(sim)
        let engine = Engine(source: SimFrameSource(firmware: sim), classifier: SimClassifier())
        engine.start(link: link, settings: RunSettings(bindings: ["FC": 1], confidenceFloor: 0.3, settleDelay: .zero))
        while !(await link.isWaitingForBrass) { try await Task.sleep(for: .milliseconds(5)) }
        await sim.simulateReset()
        await engine.waitUntilFinished()
        #expect(engine.phase == .faulted(SorterError.boardReset.localizedDescription))
        await link.close()
    }
}
