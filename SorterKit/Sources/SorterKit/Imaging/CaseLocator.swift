//
//  CaseLocator.swift
//  SorterKit
//
//  Finds a case head's rim (center + radius, sub-pixel) anywhere in a camera frame,
//  plus the primer circle, a confidence score and a sharpness score.
//
//  Stage A (coarse, ~480 px wide): gradient-direction circular Hough votes for centers;
//  candidate radii come from a radial edge histogram; candidates are scored by
//  "bright face inside vs dark outside" contrast × angular coverage, which rejects the
//  pocket lip.
//  Stage B (full resolution): 360 rays around the coarse circle find outward
//  bright→dark edges (≤2 per ray, sub-pixel); RANSAC + least squares fit the rim.
//  Rays that leave the frame are dropped, so a head at the edge still fits.
//

import Foundation
import CoreGraphics

public struct LocatorConfig: Sendable, Equatable {
    /// Rim radius search range in full-resolution pixels (uncalibrated).
    public var radiusRange: ClosedRange<Double> = 100...320
    /// Learned rim radius for this model (enables the tight ±6% window and `wrongSize`).
    public var calibratedRadius: Double?
    /// Learned face/background contrast for this model (luma units).
    public var calibratedContrast: Double?
    public var coarseWidth = 480
    public var rayCount = 360

    public init(radiusRange: ClosedRange<Double> = 100...320, calibratedRadius: Double? = nil,
                calibratedContrast: Double? = nil) {
        self.radiusRange = radiusRange
        self.calibratedRadius = calibratedRadius
        self.calibratedContrast = calibratedContrast
    }

    var searchRange: ClosedRange<Double> {
        guard let r = calibratedRadius else { return radiusRange }
        // Search a bit wider than the accept window so a wrong-size head is still found and reported.
        return (r * 0.75)...(r * 1.25)
    }
}

public struct CaseLocation: Sendable, Equatable {
    public enum Verdict: String, Sendable, Codable {
        /// A case head was found with good confidence.
        case present
        /// Nothing case-like: an empty pocket.
        case empty
        /// Something was found but not confidently; retake.
        case ambiguous
        /// A clear circle, but not this model's case size (other caliber / foreign object).
        case wrongSize
    }

    public var verdict: Verdict
    public var confidence: Double
    /// Rim circle in frame pixels (top-left origin).
    public var rim: Circle?
    /// Primer circle in frame pixels, if found.
    public var primer: Circle?
    public var rms: Double = .infinity
    /// Fraction of in-frame rays with an inlier rim edge.
    public var inlierFraction: Double = 0
    /// Largest angular gap between inlier rays (degrees).
    public var maxGapDegrees: Double = 360
    /// Fraction of the rim circumference inside the frame.
    public var frameCoverage: Double = 0
    /// Mean luma just inside the rim minus just outside.
    public var contrast: Double = 0
    /// Exposure-normalized gradient energy over the lettering band (higher = sharper).
    public var sharpness: Double = 0
    public var milliseconds: Double = 0
    public var frameWidth: Int = 0
    public var frameHeight: Int = 0

    public var primerRatio: Double? {
        guard let p = primer, let r = rim, r.r > 0 else { return nil }
        return p.r / r.r
    }

    static func nothing(_ frame: LumaImage, ms: Double) -> CaseLocation {
        CaseLocation(verdict: .empty, confidence: 0, rim: nil, primer: nil, milliseconds: ms,
                     frameWidth: frame.width, frameHeight: frame.height)
    }
}

public struct CaseLocator: Sendable {
    public var config: LocatorConfig

    public init(config: LocatorConfig = LocatorConfig()) {
        self.config = config
    }

    public func locate(_ image: CGImage) -> CaseLocation {
        let start = ContinuousClock.now
        guard let full = LumaImage(image), let small = LumaImage(image, maxWidth: config.coarseWidth) else {
            return CaseLocation(verdict: .empty, confidence: 0)
        }
        var result = locate(full: full, small: small)
        result.milliseconds = (ContinuousClock.now - start).milliseconds
        return result
    }

    /// Core entry point (tests can pass synthetic images directly).
    public func locate(full: LumaImage, small: LumaImage? = nil) -> CaseLocation {
        let start = ContinuousClock.now
        let small = small ?? downscale(full, to: config.coarseWidth)
        let scale = Double(full.width) / Double(small.width)

        guard let coarse = coarseCandidates(small, scale: scale).first else {
            return .nothing(full, ms: (ContinuousClock.now - start).milliseconds)
        }
        let rough = Circle(x: coarse.circle.x * scale, y: coarse.circle.y * scale, r: coarse.circle.r * scale)

        // Stage B: refine twice (wide window, then tight around the first fit).
        guard var fit = refine(full, around: rough, window: (0.85, 1.15), tolerance: 1.0) else {
            var weak = CaseLocation.nothing(full, ms: (ContinuousClock.now - start).milliseconds)
            weak.rim = rough
            weak.contrast = coarse.contrast
            weak.verdict = coarse.score > 0.5 ? .ambiguous : .empty
            weak.confidence = min(0.3, coarse.score / 4)
            return weak
        }
        let tight = 6.0 / max(fit.circle.r, 1)
        if let second = refine(full, around: fit.circle, window: (1 - tight, 1 + tight), tolerance: 1.0),
           second.inlierFraction >= fit.inlierFraction * 0.9 {
            fit = second
        }

        let rim = fit.circle
        var location = CaseLocation(verdict: .ambiguous, confidence: 0, rim: rim)
        location.rms = fit.rms
        location.inlierFraction = fit.inlierFraction
        location.maxGapDegrees = fit.maxGapDegrees
        location.frameCoverage = circumferenceCoverage(rim, in: full)
        location.contrast = bandContrast(full, rim)
        location.primer = findPrimer(full, rim: rim)
        location.sharpness = Self.sharpness(full, rim: rim)
        location.frameWidth = full.width
        location.frameHeight = full.height
        score(&location)
        location.milliseconds = (ContinuousClock.now - start).milliseconds
        return location
    }

    // MARK: - Scoring

    private func score(_ loc: inout CaseLocation) {
        guard let rim = loc.rim else { loc.verdict = .empty; return }
        func ramp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(1, max(0, (x - lo) / (hi - lo))) }

        let arc = ramp(loc.inlierFraction, 0.3, 0.7)
        let fit = 1 - ramp(loc.rms, 0.7, 2.2)
        let contrast: Double
        if let cal = config.calibratedContrast, cal > 0 {
            contrast = ramp(loc.contrast, 0.25 * cal, 0.5 * cal)
        } else {
            contrast = ramp(loc.contrast, 12, 35)
        }
        var radiusOK = config.radiusRange.contains(rim.r)
        var wrongSize = false
        if let cal = config.calibratedRadius {
            radiusOK = abs(rim.r / cal - 1) <= 0.06
            wrongSize = !radiusOK
        }
        // The primer is informational only: deprimed and primed cases both occur, and on real
        // frames rim contrast (cases ≥120 vs empty pockets ≤17) and arc support (≥0.84 vs ≤0.23)
        // already separate cases from the pocket by a wide margin.
        let shape = min(arc, fit, contrast)
        let confidence = min(shape, radiusOK ? 1 : 0)
        loc.confidence = confidence

        if wrongSize && shape >= 0.6 {
            loc.verdict = .wrongSize
        } else if confidence >= 0.6 {
            loc.verdict = .present
        } else if confidence <= 0.25 {
            loc.verdict = .empty
        } else {
            loc.verdict = .ambiguous
        }
    }

    // MARK: - Stage A: coarse Hough

    struct Candidate {
        var circle: Circle   // small-image coordinates
        var contrast: Double
        var coverage: Double
        var score: Double
    }

    func coarseCandidates(_ small: LumaImage, scale: Double) -> [Candidate] {
        let img = small.blurred(sigma: 1)
        let (gx, gy) = img.sobel()
        let w = img.width, h = img.height
        var mag = [Float](repeating: 0, count: gx.count)
        var maxMag: Float = 0
        for i in 0..<mag.count {
            mag[i] = (gx[i] * gx[i] + gy[i] * gy[i]).squareRoot()
            maxMag = max(maxMag, mag[i])
        }
        guard maxMag > 1 else { return [] }

        // Keep roughly the strongest 8% of gradients.
        var hist = [Int](repeating: 0, count: 256)
        for m in mag { hist[min(255, Int(m / maxMag * 255))] += 1 }
        var cumulative = 0, cutBin = 255
        let target = Int(Double(mag.count) * 0.08)
        for b in stride(from: 255, through: 0, by: -1) {
            cumulative += hist[b]
            if cumulative >= target { cutBin = b; break }
        }
        let threshold = max(Float(cutBin) / 255 * maxMag, 8)

        let range = config.searchRange
        let rMin = max(4, range.lowerBound / scale), rMax = range.upperBound / scale
        let margin = Int(0.3 * rMax)
        let aw = w + 2 * margin, ah = h + 2 * margin
        var acc = [Float](repeating: 0, count: aw * ah)
        var edges: [(x: Int, y: Int, ux: Float, uy: Float, m: Float)] = []
        edges.reserveCapacity(target + 16)
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                let m = mag[i]
                guard m >= threshold else { continue }
                let ux = gx[i] / m, uy = gy[i] / m
                edges.append((x, y, ux, uy, m))
                // The gradient points toward brighter pixels: inward for a bright face, so the
                // inward vote gets full weight and the outward one half.
                let fx = Float(x), fy = Float(y), half = m * 0.5
                var r = Float(rMin)
                let rEnd = Float(rMax)
                acc.withUnsafeMutableBufferPointer { a in
                    while r <= rEnd {
                        let dx = r * ux, dy = r * uy
                        let ix = Int((fx + dx).rounded()) + margin, iy = Int((fy + dy).rounded()) + margin
                        if ix >= 0, iy >= 0, ix < aw, iy < ah { a[iy * aw + ix] += m }
                        let ox = Int((fx - dx).rounded()) + margin, oy = Int((fy - dy).rounded()) + margin
                        if ox >= 0, oy >= 0, ox < aw, oy < ah { a[oy * aw + ox] += half }
                        r += 1
                    }
                }
            }
        }

        // Smooth the accumulator (3×3 box) and pick up to 3 well-separated peaks.
        var smooth = [Float](repeating: 0, count: acc.count)
        for y in 1..<(ah - 1) {
            for x in 1..<(aw - 1) {
                var s: Float = 0
                for dy in -1...1 { for dx in -1...1 { s += acc[(y + dy) * aw + x + dx] } }
                smooth[y * aw + x] = s
            }
        }
        var peaks: [(x: Double, y: Double, v: Float)] = []
        let separation = max(3.0, rMin / 2)
        // Local maxima only (3×3), then strongest first.
        var maxima: [Int] = []
        for y in 2..<(ah - 2) {
            for x in 2..<(aw - 2) {
                let i = y * aw + x
                let v = smooth[i]
                guard v > 0 else { continue }
                if v >= smooth[i - 1] && v > smooth[i + 1] && v >= smooth[i - aw] && v > smooth[i + aw]
                    && v >= smooth[i - aw - 1] && v > smooth[i + aw + 1] && v >= smooth[i - aw + 1] && v > smooth[i + aw - 1] {
                    maxima.append(i)
                }
            }
        }
        maxima.sort { smooth[$0] > smooth[$1] }
        for idx in maxima.prefix(400) {
            let v = smooth[idx]
            let px = Double(idx % aw - margin), py = Double(idx / aw - margin)
            if peaks.contains(where: { hypot($0.x - px, $0.y - py) < separation }) { continue }
            peaks.append((px, py, v))
            if peaks.count == 3 { break }
        }

        var candidates: [Candidate] = []
        for peak in peaks {
            for r in radiusPeaks(edges: edges, cx: peak.x, cy: peak.y, rMin: rMin, rMax: rMax) {
                let circle = Circle(x: peak.x, y: peak.y, r: r)
                let (contrast, coverage) = coarseContrast(img, circle)
                let score = max(0, contrast) / 10 * coverage
                candidates.append(Candidate(circle: circle, contrast: contrast, coverage: coverage, score: score))
            }
        }
        return candidates.filter { $0.score > 0.2 }.sorted { $0.score > $1.score }
    }

    /// Up to two radii around a center supported by radially aligned edges.
    private func radiusPeaks(edges: [(x: Int, y: Int, ux: Float, uy: Float, m: Float)],
                             cx: Double, cy: Double, rMin: Double, rMax: Double) -> [Double] {
        let bins = Int(rMax.rounded(.up)) + 2
        var hist = [Double](repeating: 0, count: bins)
        for e in edges {
            let dx = Double(e.x) - cx, dy = Double(e.y) - cy
            let d = hypot(dx, dy)
            guard d >= rMin, d <= rMax, d > 0 else { continue }
            let align = abs((dx * Double(e.ux) + dy * Double(e.uy)) / d)
            guard align > 0.8 else { continue }
            hist[Int(d.rounded())] += Double(e.m) / d  // normalize by circumference
        }
        var smooth = hist
        for i in 1..<(bins - 1) { smooth[i] = 0.25 * hist[i - 1] + 0.5 * hist[i] + 0.25 * hist[i + 1] }
        var peaks: [(r: Double, v: Double)] = []
        for i in 1..<(bins - 1) where smooth[i] > 0 && smooth[i] >= smooth[i - 1] && smooth[i] >= smooth[i + 1] {
            // Parabolic interpolation for a sub-bin radius.
            let a = smooth[i - 1], b = smooth[i], c = smooth[i + 1]
            let denom = a - 2 * b + c
            let offset = denom == 0 ? 0 : 0.5 * (a - c) / denom
            peaks.append((Double(i) + offset, b))
        }
        return peaks.sorted { $0.v > $1.v }.prefix(2).map(\.r)
    }

    /// Mean luma just inside minus just outside the circle, and the fraction of angles where
    /// that local contrast is clearly positive.
    private func coarseContrast(_ img: LumaImage, _ c: Circle) -> (Double, Double) {
        var total = 0.0, counted = 0, positive = 0
        for k in 0..<72 {
            let t = Double(k) / 72 * 2 * .pi
            let cs = cos(t), sn = sin(t)
            var inner = 0.0, outer = 0.0, ni = 0, no = 0
            for f in [0.90, 0.935, 0.97] {
                if let v = img.sample(c.x + cs * c.r * f, c.y + sn * c.r * f) { inner += Double(v); ni += 1 }
            }
            for f in [1.03, 1.065, 1.10] {
                if let v = img.sample(c.x + cs * c.r * f, c.y + sn * c.r * f) { outer += Double(v); no += 1 }
            }
            guard ni > 0, no > 0 else { continue }
            let d = inner / Double(ni) - outer / Double(no)
            total += d
            counted += 1
            if d > 8 { positive += 1 }
        }
        guard counted > 0 else { return (0, 0) }
        return (total / Double(counted), Double(positive) / 72)
    }

    // MARK: - Stage B: radial refinement

    struct Refined {
        var circle: Circle
        var rms: Double
        var inlierFraction: Double
        var maxGapDegrees: Double
    }

    func refine(_ full: LumaImage, around c: Circle, window: (Double, Double), tolerance: Double) -> Refined? {
        let rays = config.rayCount
        let step = 0.5
        var points: [EdgePoint] = []
        var raysInFrame = 0
        for k in 0..<rays {
            let t = Double(k) / Double(rays) * 2 * .pi
            let cs = cos(t), sn = sin(t)
            let r0 = c.r * window.0, r1 = c.r * window.1
            let n = Int(((r1 - r0) / step).rounded()) + 1
            guard n >= 7 else { continue }
            var profile = [Double](repeating: 0, count: n)
            var complete = true
            for i in 0..<n {
                let r = r0 + Double(i) * step
                guard let v = full.sample(c.x + cs * r, c.y + sn * r) else { complete = false; break }
                profile[i] = Double(v)
            }
            guard complete else { continue }
            raysInFrame += 1
            let smooth = Self.gaussian1D(profile, sigma: 3)
            // Derivative: negative = getting darker going outward.
            var deriv = [Double](repeating: 0, count: n)
            for i in 1..<(n - 1) { deriv[i] = (smooth[i + 1] - smooth[i - 1]) / 2 }
            let minD = deriv.min() ?? 0
            guard minD < -1.0 else { continue }
            var edges: [(i: Double, s: Double)] = []
            for i in 2..<(n - 2) where deriv[i] < deriv[i - 1] && deriv[i] <= deriv[i + 1] && deriv[i] < minD * 0.35 {
                let a = deriv[i - 1], b = deriv[i], cc = deriv[i + 1]
                let denom = a - 2 * b + cc
                let offset = denom == 0 ? 0 : 0.5 * (a - cc) / denom
                edges.append((Double(i) + offset, -b))
            }
            for e in edges.sorted(by: { $0.s > $1.s }).prefix(2) {
                let r = r0 + e.i * step
                points.append(EdgePoint(x: c.x + cs * r, y: c.y + sn * r, ray: k, strength: e.s))
            }
        }
        guard raysInFrame >= rays / 4,
              let fit = CircleFit.ransac(points, tolerance: tolerance, iterations: 300,
                                          radiusRange: (c.r * window.0)...(c.r * window.1))
        else { return nil }
        let inlierRays = fit.inliers.map(\.ray).sorted()
        var maxGap = 0
        for (a, b) in zip(inlierRays, inlierRays.dropFirst() + [inlierRays.first! + rays]) {
            maxGap = max(maxGap, b - a)
        }
        return Refined(circle: fit.circle, rms: fit.rms,
                       inlierFraction: Double(fit.inliers.count) / Double(raysInFrame),
                       maxGapDegrees: Double(maxGap) * 360 / Double(rays))
    }

    // MARK: - Primer

    func findPrimer(_ full: LumaImage, rim: Circle) -> Circle? {
        let rays = 180
        let step = 0.5
        var points: [EdgePoint] = []
        var raysInFrame = 0
        for k in 0..<rays {
            let t = Double(k) / Double(rays) * 2 * .pi
            let cs = cos(t), sn = sin(t)
            let r0 = rim.r * 0.30, r1 = rim.r * 0.62
            let n = Int(((r1 - r0) / step).rounded()) + 1
            var profile = [Double](repeating: 0, count: n)
            var complete = true
            for i in 0..<n {
                let r = r0 + Double(i) * step
                guard let v = full.sample(rim.x + cs * r, rim.y + sn * r) else { complete = false; break }
                profile[i] = Double(v)
            }
            guard complete, n >= 7 else { continue }
            raysInFrame += 1
            let smooth = Self.gaussian1D(profile, sigma: 3)
            var deriv = [Double](repeating: 0, count: n)
            for i in 1..<(n - 1) { deriv[i] = abs(smooth[i + 1] - smooth[i - 1]) / 2 }
            let peak = deriv.max() ?? 0
            guard peak > 1.5 else { continue }
            // Several concentric rings can compete (primer cup, pocket wall, crimp ring):
            // keep up to 3 local maxima per ray and let RANSAC pick the consistent circle.
            var peaks: [(i: Int, s: Double)] = []
            for i in 2..<(n - 2) where deriv[i] >= deriv[i - 1] && deriv[i] > deriv[i + 1] && deriv[i] > peak * 0.35 {
                peaks.append((i, deriv[i]))
            }
            for p in peaks.sorted(by: { $0.s > $1.s }).prefix(3) {
                let r = r0 + Double(p.i) * step
                points.append(EdgePoint(x: rim.x + cs * r, y: rim.y + sn * r, ray: k, strength: p.s))
            }
        }
        guard raysInFrame >= rays / 3,
              let fit = CircleFit.ransac(points, tolerance: 1.2, iterations: 200,
                                          radiusRange: (rim.r * 0.36)...(rim.r * 0.56), seed: 0xC0FFEE)
        else { return nil }
        let concentric = hypot(fit.circle.x - rim.x, fit.circle.y - rim.y) <= 0.06 * rim.r
        let support = Double(fit.inliers.count) / Double(raysInFrame)
        return concentric && support >= 0.35 ? fit.circle : nil
    }

    // MARK: - Measurements

    private func circumferenceCoverage(_ c: Circle, in img: LumaImage) -> Double {
        var inside = 0
        for k in 0..<360 {
            let t = Double(k) / 360 * 2 * .pi
            if img.contains(c.x + cos(t) * c.r, c.y + sin(t) * c.r) { inside += 1 }
        }
        return Double(inside) / 360
    }

    private func bandContrast(_ img: LumaImage, _ c: Circle) -> Double {
        var inner = 0.0, outer = 0.0, ni = 0, no = 0
        for k in 0..<180 {
            let t = Double(k) / 180 * 2 * .pi
            let cs = cos(t), sn = sin(t)
            for f in stride(from: 0.90, through: 0.97, by: 0.01) {
                if let v = img.sample(c.x + cs * c.r * f, c.y + sn * c.r * f) { inner += Double(v); ni += 1 }
            }
            for f in stride(from: 1.03, through: 1.10, by: 0.01) {
                if let v = img.sample(c.x + cs * c.r * f, c.y + sn * c.r * f) { outer += Double(v); no += 1 }
            }
        }
        guard ni > 0, no > 0 else { return 0 }
        return inner / Double(ni) - outer / Double(no)
    }

    /// Mean squared gradient over the lettering band (0.55–0.92 R), divided by mean luma²
    /// so exposure changes don't look like focus changes.
    public static func sharpness(_ img: LumaImage, rim: Circle) -> Double {
        var energy = 0.0, luma = 0.0, n = 0
        let step = max(1.0, rim.r / 90)
        var y = rim.y - rim.r * 0.92
        while y <= rim.y + rim.r * 0.92 {
            var x = rim.x - rim.r * 0.92
            while x <= rim.x + rim.r * 0.92 {
                let d = hypot(x - rim.x, y - rim.y)
                if d >= rim.r * 0.55, d <= rim.r * 0.92,
                   let c = img.sample(x, y), let l = img.sample(x - 1, y), let r = img.sample(x + 1, y),
                   let u = img.sample(x, y - 1), let dn = img.sample(x, y + 1) {
                    let gx = Double(r - l) / 2, gy = Double(dn - u) / 2
                    energy += gx * gx + gy * gy
                    luma += Double(c)
                    n += 1
                }
                x += step
            }
            y += step
        }
        guard n > 0, luma > 0 else { return 0 }
        let mean = luma / Double(n)
        return (energy / Double(n)) / (mean * mean) * 1000
    }

    // MARK: - Helpers

    private func downscale(_ full: LumaImage, to width: Int) -> LumaImage {
        guard full.width > width else { return full }
        let factor = Double(full.width) / Double(width)
        let h = max(1, Int((Double(full.height) / factor).rounded()))
        var out = LumaImage(width: width, height: h)
        // Box filter: average all source pixels covering each destination pixel.
        for y in 0..<h {
            let y0 = Int(Double(y) * factor), y1 = min(full.height, max(y0 + 1, Int(Double(y + 1) * factor)))
            for x in 0..<width {
                let x0 = Int(Double(x) * factor), x1 = min(full.width, max(x0 + 1, Int(Double(x + 1) * factor)))
                var s: Float = 0
                for yy in y0..<y1 { for xx in x0..<x1 { s += full[xx, yy] } }
                out.data[y * width + x] = s / Float((y1 - y0) * (x1 - x0))
            }
        }
        return out
    }

    static func gaussian1D(_ v: [Double], sigma: Double) -> [Double] {
        let radius = max(1, Int((sigma * 2.5).rounded(.up)))
        let kernel = (-radius...radius).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        let sum = kernel.reduce(0, +)
        var out = [Double](repeating: 0, count: v.count)
        for i in 0..<v.count {
            var acc = 0.0
            for k in -radius...radius {
                let j = min(max(i + k, 0), v.count - 1)
                acc += v[j] * kernel[k + radius]
            }
            out[i] = acc / sum
        }
        return out
    }
}

extension Duration {
    var milliseconds: Double {
        Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
    }
}
