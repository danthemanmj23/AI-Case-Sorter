//
//  CaptureService.swift
//  AICaseSorter
//
//  Pipeline v2 capture: burst → locate each frame → keep the sharpest confident one
//  (retry once if unsure) → canonical raw crop + metadata.
//

import SorterKit
import Foundation
import CoreGraphics

/// One analyzed camera frame.
nonisolated struct CaseCapture: @unchecked Sendable {
    let frame: CGImage
    let location: CaseLocation
    /// Canonical 512×512 crop (rim at the center, R = 192), when a rim was found.
    let rawCrop: CGImage?
    let faceLuma: Double?
    let clippedFraction: Double?

    var verdict: CaseLocation.Verdict { location.verdict }
    var isUsable: Bool { location.verdict == .present && rawCrop != nil && location.frameCoverage >= 0.97 }

    func metadata(ledLevel: Int?) -> CaptureMetadata? {
        guard let rim = location.rim else { return nil }
        var m = CaptureMetadata(location: location, rim: rim)
        m.faceLuma = faceLuma
        m.clippedFraction = clippedFraction
        m.ledLevel = ledLevel
        return m
    }
}

/// What the run loop and classifier pass around: the frame, plus its v2 analysis if any.
nonisolated struct CaptureFrame: @unchecked Sendable {
    let image: CGImage
    let capture: CaseCapture?
}

nonisolated enum CaptureService {
    /// Analyzes a single frame (live previews, Fine Tuning).
    static func analyze(_ frame: CGImage, locator: CaseLocator) -> CaseCapture {
        let location = locator.locate(frame)
        var crop: CGImage?
        var stats: (luma: Double, clipped: Double)?
        if let rim = location.rim, location.verdict != .empty {
            crop = CanonicalCrop.make(from: frame, rim: rim)
            stats = crop.flatMap { CanonicalCrop.faceStats($0) }
        }
        return CaseCapture(frame: frame, location: location, rawCrop: crop,
                           faceLuma: stats?.luma, clippedFraction: stats?.clipped)
    }

    /// Takes a short burst after `instant`, keeps the sharpest confident frame, and retries once
    /// (150 ms later) when nothing is confident.
    @concurrent
    static func capture(from store: FrameStore, after instant: ContinuousClock.Instant,
                        locator: CaseLocator, burst: Int = 3, retries: Int = 1) async throws -> CaseCapture {
        var after = instant
        var best: CaseCapture?
        for attempt in 0...retries {
            // Frame by frame: stop as soon as two consecutive usable frames agree on the rim
            // (the wheel has settled), keeping the sharper one. Usually 2 frames, at most `burst`.
            var analyzed: [CaseCapture] = []
            var next = after
            var margin = FrameStore.exposureMargin
            for _ in 0..<max(1, burst) {
                let timed = try await store.timedFrame(after: next, margin: margin)
                let current = analyze(timed.image, locator: locator)
                if let previous = analyzed.last, previous.isUsable, current.isUsable,
                   let a = previous.location.rim, let b = current.location.rim,
                   hypot(a.x - b.x, a.y - b.y) <= 0.6, abs(a.r - b.r) <= 0.6 {
                    return previous.location.sharpness >= current.location.sharpness ? previous : current
                }
                analyzed.append(current)
                next = timed.arrival
                margin = .milliseconds(1)
            }
            if let sharpest = analyzed.filter(\.isUsable).max(by: { $0.location.sharpness < $1.location.sharpness }) {
                return sharpest
            }
            let candidate = analyzed.max { $0.location.confidence < $1.location.confidence }
            if let candidate, candidate.location.confidence > (best?.location.confidence ?? -1) { best = candidate }
            // Empty pockets are certain; only retry when something case-like was seen.
            guard attempt < retries, analyzed.contains(where: { $0.verdict == .ambiguous || $0.verdict == .wrongSize }) else { break }
            try await Task.sleep(for: .milliseconds(150))
            after = .now
        }
        guard let best else { throw FrameStore.Timeout() }
        return best
    }
}
