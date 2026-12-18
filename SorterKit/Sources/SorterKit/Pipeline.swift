//
//  Pipeline.swift
//  SorterKit
//
//  App-side model of what is physically on the feed wheel and where the sorter
//  arm is, mirroring the firmware's slot queue (qPos1 = arm, qPos2 = queued).
//
//  Wheel model: a case is photographed in the camera pocket; the next feed moves
//  it to the transit pocket; the feed after that drops it down the chute into
//  the bin under the arm. A feed command for slot N first moves the arm to the
//  previously queued slot, then queues N — so the slot sent with a case's photo
//  is the slot that case lands in one feed later.
//

import Foundation

public struct SorterPipeline: Sendable, Equatable {
    public struct Case: Sendable, Equatable {
        /// Classified label, nil if unknown or the pocket was empty.
        public var label: String?
        /// Target slot, nil if not classified yet.
        public var slot: Int?
        /// The pocket was photographed and no case was visible.
        public var isEmpty: Bool
        /// Classified below the confidence floor (label is a weak guess).
        public var lowConfidence: Bool
        public init(label: String? = nil, slot: Int? = nil, isEmpty: Bool = false, lowConfidence: Bool = false) {
            self.label = label
            self.slot = slot
            self.isEmpty = isEmpty
            self.lowConfidence = lowConfidence
        }

        /// A case worth feeding out at the end of a run: it has a destination and isn't an empty pocket.
        var needsDrain: Bool { slot != nil && !isEmpty }
    }

    public struct Drop: Sendable, Equatable {
        public var label: String?
        public var bin: Int
        public var lowConfidence: Bool = false
    }

    /// Where the arm is (firmware qPos1). Nil until known.
    public private(set) var armSlot: Int?
    /// Where the arm goes on the next feed (firmware qPos2). Nil until known.
    public private(set) var queuedSlot: Int?
    /// Case in the transit pocket. Nil = unknown contents.
    public private(set) var transit: Case?
    /// Case in the camera pocket. Nil = unknown contents.
    public private(set) var camera: Case?

    public init() {}

    /// `sortto:N` or homing: arm and queue both set to `slot`.
    public mutating func didSortTo(_ slot: Int) {
        armSlot = slot
        queuedSlot = slot
    }

    /// Records the classification of the case under the camera. `label == nil` means the
    /// pocket was empty (it still "goes" to `slot`, but nothing will drop).
    public mutating func classifyCamera(label: String?, slot: Int, lowConfidence: Bool = false) {
        camera = Case(label: label, slot: slot, isEmpty: label == nil, lowConfidence: lowConfidence)
    }

    /// A feed command for `slot` completed and the wheel advanced one pocket.
    /// Returns what dropped (if the transit pocket held a known case).
    @discardableResult
    public mutating func didFeed(command slot: Int) -> Drop? {
        let bin = queuedSlot
        armSlot = queuedSlot
        queuedSlot = slot
        let dropped = transit
        transit = camera
        camera = Case()  // a new, not-yet-classified case (or an empty pocket)
        guard let dropped, let bin, dropped.slot != nil, !dropped.isEmpty else { return nil }
        return Drop(label: dropped.label, bin: bin, lowConfidence: dropped.lowConfidence)
    }

    /// A feed command for `slot` was cancelled by `stop` while waiting for brass:
    /// the arm moved and the queue shifted, but no case moved.
    public mutating func didStopWithoutFeed(command slot: Int) {
        armSlot = queuedSlot
        queuedSlot = slot
    }

    /// State to start a run from, given what manual commands (e.g. Sort While Training)
    /// left on the wheel: the transit case drops into the queued slot on the next feed.
    /// Nil if the queue isn't known (then the run starts with `sortto:0`).
    public func resumedForRun() -> SorterPipeline? {
        guard let queued = queuedSlot, armSlot != nil else { return nil }
        var p = self
        p.transit = Case(label: nil, slot: queued)  // label unknown: not counted
        p.camera = Case()
        return p
    }

    /// Commands that drop every classified case still on the wheel into its slot.
    /// Pockets photographed empty are never fed out.
    public func drainPlan() -> [SorterCommand] {
        let cameraSlot = camera?.needsDrain == true ? camera?.slot : nil
        guard transit?.needsDrain == true, let transitSlot = transit?.slot else {
            // Transit is unknown or empty. A real case under the camera can only be reached by
            // feeding the transit pocket first; whatever is there goes to the catch-all (0).
            guard let cameraSlot else { return [] }
            if transit?.isEmpty == true {
                // Transit is known to be empty: one feed moves the camera case into transit.
                return (queuedSlot == nil ? [.sortTo(0)] : []) + [.forceFeed(cameraSlot), .forceFeed(0)]
            }
            return queuedSlot == 0 ? [.forceFeed(cameraSlot), .forceFeed(0)]
                                   : [.sortTo(0), .forceFeed(cameraSlot), .forceFeed(0)]
        }
        var commands: [SorterCommand] = []
        if queuedSlot != transitSlot { commands.append(.sortTo(transitSlot)) }
        if let cameraSlot {
            commands.append(.forceFeed(cameraSlot))
            commands.append(.forceFeed(0))
        } else {
            commands.append(.forceFeed(0))
        }
        return commands
    }
}
