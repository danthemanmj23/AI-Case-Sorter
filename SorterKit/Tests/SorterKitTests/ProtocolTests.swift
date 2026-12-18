import Foundation
import Testing
@testable import SorterKit

@Suite struct LineFramerTests {
    @Test func splitsAcrossChunksAndStripsCR() {
        var f = LineFramer()
        #expect(f.append(Array("do".utf8)).isEmpty)
        #expect(f.append(Array("ne\r\nwaiting for brass\r\n".utf8)) == ["done", "waiting for brass"])
        #expect(f.append(Array(" ok\n".utf8)) == ["ok"])
    }

    @Test func dropsGarbageAndBlankLines() {
        var f = LineFramer()
        let bytes: [UInt8] = [0xFF, 0x00, 0xFE] + Array("\n\nReady\n".utf8)
        #expect(f.append(bytes) == ["Ready"])
    }
}

@Suite struct FirmwareVersionTests {
    @Test func parsesCS72Versions() throws {
        let v17 = try #require(FirmwareVersion("7.2.260128.7.1"))
        #expect(v17.make == "7.2")
        #expect(v17.buildDate == "260128")
        #expect(v17.minimumBoard == 7)
        #expect(BoardVersion(firmware: v17) == .v1_7)

        let v16 = try #require(FirmwareVersion("7.2.250925.6.1"))
        #expect(v16.minimumBoard == 6)
        #expect(BoardVersion(firmware: v16) == .v1_6)

        #expect(FirmwareVersion("7.1.250531.1") == nil)  // CS7.1 strings have no board field
    }

    @Test func rejectsNonVersions() {
        #expect(FirmwareVersion("ok") == nil)
        #expect(FirmwareVersion("done") == nil)
        #expect(FirmwareVersion("{\"FeedMotorSpeed\":90}") == nil)
        #expect(FirmwareVersion("1.7") == nil)
    }
}

@Suite struct BoardSettingsTests {
    let firmwareLine = "{\"FeedMotorCurrent\":900,\"FeedMotorSpeed\":90,\"FeedCycleSteps\":60,\"SortMotorCurrent\":800,\"SortMotorSpeed\":94,\"SortSteps\":20,\"NotificationDelay\":120,\"SlotDropDelay\":300,\"AirDropEnabled\":0,\"AirDropPostDelay\":0,\"AirDropPreDelay\":0,\"AirDropSignalTime\":0,\"FeedHomingOffset\":5,\"SortHomingOffset\":0,\"AutoMotorStandbyTimeout\":0,\"CaseFanSpeedEnabled\":1,\"CaseFanLevel\":50,\"CameraLEDLevel\":200,\"DebounceTimeout\":1000,\"DebouncePauseTime\":0}"

    @Test func parsesGetConfig() throws {
        let s = try #require(BoardSettings.parse(firmwareLine))
        #expect(s.feedMotorSpeed == 90)
        #expect(s.sortSteps == 20)
        #expect(s.feedMotorCurrent == 900)
        #expect(s.cameraLEDLevel == 200)
        #expect(s.debouncePauseTime == 0)
    }

    @Test func toleratesBooleansAndMissingKeys() throws {
        let s = try #require(BoardSettings.parse("{\"AirDropEnabled\":true,\"FeedMotorSpeed\":70}"))
        #expect(s.airDropEnabled == 1)
        #expect(s.feedMotorSpeed == 70)
        #expect(s.sortSteps == nil)
    }

    @Test func profileRoundTripsThroughBoardSettings() throws {
        var profile = HardwareConfig()
        profile.adopt(try #require(BoardSettings.parse(firmwareLine)))
        #expect(profile.feedMotorCurrent == 900)
        #expect(profile.boardSettings.mismatches(against: try #require(BoardSettings.parse(firmwareLine))).isEmpty)
        profile.feedSpeed = 50
        #expect(profile.boardSettings.mismatches(against: try #require(BoardSettings.parse(firmwareLine))) == ["feedMotorSpeed: want 50, board 90"])
    }

    @Test func setterWireFormatUsesFirmwareKeysAndClamps() {
        #expect(SorterCommand.set(.autoMotorStandbyTimeout, 30).wire == "automotorstandbytimeout:30")
        #expect(SorterCommand.set(.debouncePauseTime, 5).wire == "debounceTime:5")
        #expect(SorterCommand.set(.feedSpeed, 250).wire == "feedspeed:100")
        #expect(SorterCommand.set(.feedMotorCurrent, 50).wire == "feedmotorcurrent:100")
        #expect(SorterCommand.sortAndFeed(3).wire == "3")
        #expect(SorterCommand.forceFeed(0).wire == "xf:0")
    }
}

@Suite struct RunModeTests {
    // Worked examples from the PC Application Guide.
    @Test func highestAverageMatchesGuide() throws {
        let samples = [("FC", 0.70), ("WIN", 0.75), ("FC", 0.72), ("WIN", 0.50)].map { Classification(label: $0.0, confidence: $0.1) }
        let r = try #require(RunMode.highestAverage.combine(samples))
        #expect(r.label == "FC")
        #expect(abs(r.confidence - 0.71) < 1e-9)
    }

    @Test func popularHighestAverageMatchesGuide() throws {
        let samples = [("FC", 0.50), ("FC", 0.51), ("FC", 0.55), ("WIN", 0.60), ("WIN", 0.60), ("CBC", 0.95)]
            .map { Classification(label: $0.0, confidence: $0.1) }
        #expect(RunMode.popularHighestAverage.combine(samples)?.label == "FC")
        #expect(RunMode.highestAverage.combine(samples)?.label == "CBC")
        #expect(RunMode.multiImageHighest.combine(samples)?.label == "CBC")
        #expect(RunMode.singleImage.combine(samples)?.label == "FC")
    }
}

@Suite struct BinDecisionTests {
    @Test func siblingHeadstampsShareABinAndAddUp() throws {
        // Split between FC 20 and FC 21: neither passes a 60% floor alone, the FC bin does.
        let d = ["FC 20": 0.45, "FC 21": 0.40, "WIN": 0.15]
        let r = try #require(BinDecision.decide([d], bins: ["FC 20": 2, "FC 21": 2, "WIN": 1]))
        #expect(r.label == "FC 20")
        #expect(abs(r.confidence - 0.85) < 1e-9)
    }

    @Test func separateBinsStaySeparate() throws {
        let d = ["FC 20": 0.45, "FC 21": 0.40, "WIN": 0.15]
        let r = try #require(BinDecision.decide([d], bins: ["FC 20": 2, "FC 21": 3, "WIN": 1]))
        #expect(r.label == "FC 20")
        #expect(abs(r.confidence - 0.45) < 1e-9)
    }

    @Test func catchAllReportsTheHeadstampsOwnConfidence() throws {
        // Unbinned PPU/LC together outweigh FC, but neither is individually confident.
        let d = ["PPU": 0.35, "LC": 0.30, "FC": 0.35]
        let r = try #require(BinDecision.decide([d], bins: ["FC": 2]))
        #expect(r.label == "PPU")
        #expect(abs(r.confidence - 0.35) < 1e-9)
    }

    @Test func rotationsAreAveraged() throws {
        let r = try #require(BinDecision.decide([["A": 0.9, "B": 0.1], ["A": 0.3, "B": 0.7]], bins: ["A": 1, "B": 2]))
        #expect(r.label == "A")
        #expect(abs(r.confidence - 0.6) < 1e-9)
    }
}

@Suite struct PerBinFloorTests {
    let settings = RunSettings(bindings: ["FC": 1, "WIN": 2], confidenceFloor: 0.30, binFloors: [2: 0.80])

    @Test func binWithoutItsOwnFloorUsesTheDefault() {
        #expect(settings.slot(for: Classification(label: "FC", confidence: 0.35)) == (1, false))
        #expect(settings.slot(for: Classification(label: "FC", confidence: 0.25)) == (0, true))
    }

    @Test func binsOwnFloorOverridesTheDefault() {
        #expect(settings.slot(for: Classification(label: "WIN", confidence: 0.75)) == (0, true))
        #expect(settings.slot(for: Classification(label: "WIN", confidence: 0.80)) == (2, false))
    }

    @Test func unboundHeadstampsAreJudgedByTheDefault() {
        #expect(settings.slot(for: Classification(label: "PPU", confidence: 0.40)) == (0, false))
        #expect(settings.slot(for: Classification(label: "PPU", confidence: 0.20)) == (0, true))
    }

    @Test func modelFloorsSurviveAndDefaultWhenMissing() throws {
        var m = HeadstampModel(name: "t")
        m.binFloors = [3: 70]
        let back = try JSONDecoder().decode(HeadstampModel.self, from: JSONEncoder().encode(m))
        #expect(back.floor(forBin: 3, default: 30) == 70)
        #expect(back.floor(forBin: 4, default: 30) == 30)
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(m)) as! [String: Any]
        legacy.removeValue(forKey: "binFloors")
        let old = try JSONDecoder().decode(HeadstampModel.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(old.binFloors.isEmpty)
    }
}

@Suite struct AutoFillTests {
    @Test func newHeadstampsTakeEmptyBinsInOrderAtThatBinsFloor() {
        var s = RunSettings(bindings: ["FC": 1], confidenceFloor: 0.30, binFloors: [3: 0.90], autoFillBins: [2, 3])
        #expect(s.autoBind(Classification(label: "FC", confidence: 0.99)) == nil)    // already pinned
        #expect(s.autoBind(Classification(label: "PMC", confidence: 0.20)) == nil)   // not sure enough
        #expect(s.autoBind(Classification(label: "PMC", confidence: 0.50)) == 2)
        #expect(s.slot(for: Classification(label: "PMC", confidence: 0.50)) == (2, false))
        #expect(s.autoBind(Classification(label: "PMC", confidence: 0.95)) == nil)   // has a bin now
        #expect(s.autoBind(Classification(label: "LC", confidence: 0.80)) == nil)    // bin 3 needs 90%
        #expect(s.autoBind(Classification(label: "LC", confidence: 0.92)) == 3)
        #expect(s.autoBind(Classification(label: "WIN", confidence: 0.99)) == nil)   // bins used up
        #expect(s.slot(for: Classification(label: "WIN", confidence: 0.99)) == (0, false))
    }

    @Test func offWhenNoBinsGiven() {
        var s = RunSettings(bindings: [:], confidenceFloor: 0.30)
        #expect(s.autoBind(Classification(label: "PMC", confidence: 0.99)) == nil)
    }
}
