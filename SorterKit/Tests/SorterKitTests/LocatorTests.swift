import Foundation
import CoreGraphics
import ImageIO
import Testing
@testable import SorterKit

/// Renders a synthetic head-on case image: dark housing, pocket lip at 1.12R, bright face with
/// a darker bevel, a primer with a ring, stamped letters, optional glare, noise and blur.
struct SyntheticHead {
    var width = 1920, height = 1080
    var center = CGPoint(x: 960, y: 540)
    var radius: CGFloat = 180
    var face: CGFloat = 175          // 0–255
    var background: CGFloat = 38
    var primerRatio: CGFloat = 0.46
    var letters = true
    var glare = false
    var caseVisible = true            // false = empty pocket
    var noise: Float = 4
    var seed: UInt64 = 1

    func image() -> LumaImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        // Top-left origin to match frame coordinates.
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        func gray(_ v: CGFloat) -> CGColor { CGColor(gray: v / 255, alpha: 1) }
        func disk(_ r: CGFloat, _ v: CGFloat, at c: CGPoint? = nil) {
            let c = c ?? center
            ctx.setFillColor(gray(v))
            ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        }
        func ring(_ r: CGFloat, _ v: CGFloat, width w: CGFloat) {
            ctx.setStrokeColor(gray(v))
            ctx.setLineWidth(w)
            ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
        }
        ctx.setFillColor(gray(background))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ring(radius * 1.12, background + 30, width: 5)           // pocket lip
        if caseVisible {
            disk(radius, face * 0.8)                                // bevel
            disk(radius * 0.94, face)                               // face
            disk(radius * primerRatio, face * 0.62)                 // primer
            ring(radius * primerRatio, face * 0.45, width: 3)       // primer pocket edge
            if letters {
                ctx.setStrokeColor(gray(face * 0.6))
                ctx.setLineWidth(radius * 0.035)
                var rng = SplitMix64(seed: seed)
                for k in 0..<10 {
                    let a = CGFloat(k) / 10 * 2 * .pi + CGFloat(rng.next() % 100) / 300
                    let r0 = radius * 0.66, r1 = radius * 0.84
                    ctx.move(to: CGPoint(x: center.x + cos(a) * r0, y: center.y + sin(a) * r0))
                    ctx.addLine(to: CGPoint(x: center.x + cos(a + 0.12) * r1, y: center.y + sin(a + 0.12) * r1))
                    ctx.strokePath()
                }
            }
            if glare {
                ctx.setFillColor(gray(252))
                ctx.fillEllipse(in: CGRect(x: center.x + radius * 0.2, y: center.y - radius * 0.7,
                                           width: radius * 0.45, height: radius * 0.22))
            }
        }
        let bytes = ctx.data!.bindMemory(to: UInt8.self, capacity: width * height)
        var data = [Float](repeating: 0, count: width * height)
        var rng = SplitMix64(seed: seed &* 7919)
        for i in 0..<data.count {
            // Approximate Gaussian noise from the sum of uniforms.
            let u = (Float(rng.next() % 1000) + Float(rng.next() % 1000) + Float(rng.next() % 1000)) / 1500 - 1
            data[i] = min(255, max(0, Float(bytes[i]) + u * noise * 1.7))
        }
        return LumaImage(width: width, height: height, data: data).blurred(sigma: 1.2)
    }
}

@Suite struct CircleFitTests {
    @Test func ransacIgnoresOutliers() throws {
        var points: [EdgePoint] = []
        for k in 0..<120 {
            let t = Double(k) / 120 * 2 * .pi
            points.append(EdgePoint(x: 500 + 180 * cos(t), y: 400 + 180 * sin(t), ray: k, strength: 10))
            if k % 3 == 0 {   // a weaker concentric distractor + random junk
                points.append(EdgePoint(x: 500 + 160 * cos(t), y: 400 + 160 * sin(t), ray: k, strength: 3))
                points.append(EdgePoint(x: Double(k * 7 % 900), y: Double(k * 13 % 700), ray: k, strength: 10))
            }
        }
        let fit = try #require(CircleFit.ransac(points))
        #expect(abs(fit.circle.x - 500) < 0.05 && abs(fit.circle.y - 400) < 0.05 && abs(fit.circle.r - 180) < 0.05)
    }

    @Test func algebraicFitOnArc() throws {
        let points = (0..<40).map { k -> EdgePoint in
            let t = Double(k) / 40 * .pi   // half circle only
            return EdgePoint(x: 10 + 50 * cos(t), y: -20 + 50 * sin(t), ray: k)
        }
        let c = try #require(CircleFit.algebraic(points))
        let g = CircleFit.geometric(points, initial: c)
        #expect(abs(g.x - 10) < 1e-6 && abs(g.y + 20) < 1e-6 && abs(g.r - 50) < 1e-6)
    }
}

@Suite struct CaseLocatorTests {
    func check(_ head: SyntheticHead, tolerance: Double = 0.5, sourceLocation: SourceLocation = #_sourceLocation) -> CaseLocation {
        let loc = CaseLocator().locate(full: head.image())
        #expect(loc.verdict == .present, "verdict \(loc.verdict) conf \(loc.confidence)", sourceLocation: sourceLocation)
        if let rim = loc.rim {
            // CoreGraphics pixel centers sit at +0.5; LumaImage pixel i is at coordinate i.
            let err = hypot(rim.x - (head.center.x - 0.5), rim.y - (head.center.y - 0.5))
            #expect(err < tolerance, "center off by \(err)", sourceLocation: sourceLocation)
            #expect(abs(rim.r - head.radius) < tolerance, "radius \(rim.r) vs \(head.radius)", sourceLocation: sourceLocation)
        } else {
            Issue.record("no rim", sourceLocation: sourceLocation)
        }
        return loc
    }

    @Test func centeredBrassHead() {
        let loc = check(SyntheticHead())
        #expect(loc.primer != nil)
        if let ratio = loc.primerRatio { #expect(abs(ratio - 0.46) < 0.02) }
        #expect(loc.frameCoverage == 1)
    }

    @Test func headsAnywhereInTheFrame() {
        for (i, c) in [CGPoint(x: 300, y: 250), CGPoint(x: 1600, y: 820), CGPoint(x: 1200, y: 300)].enumerated() {
            _ = check(SyntheticHead(center: c, seed: UInt64(i + 2)))
        }
    }

    @Test func headPartlyOffTheFrameEdge() {
        // ~30% of the rim is outside the frame; the visible arc must still pin the circle.
        let loc = check(SyntheticHead(center: CGPoint(x: 120, y: 540), seed: 9), tolerance: 1.0)
        #expect(loc.frameCoverage < 0.9)
    }

    @Test func darkSteelHeadWithGlareAndLetters() {
        _ = check(SyntheticHead(radius: 170, face: 95, glare: true, seed: 4))
    }

    @Test func otherCaliberSizes() {
        _ = check(SyntheticHead(radius: 120, seed: 5))   // e.g. 9mm-ish
        _ = check(SyntheticHead(radius: 260, seed: 6))   // e.g. .308/.45-ish
    }

    @Test func emptyPocketIsNotACase() {
        let loc = CaseLocator().locate(full: SyntheticHead(caseVisible: false, seed: 7).image())
        #expect(loc.verdict != .present)
        #expect(loc.confidence < 0.6)
    }

    @Test func calibratedModelFlagsWrongSize() {
        let locator = CaseLocator(config: LocatorConfig(calibratedRadius: 180))
        let loc = locator.locate(full: SyntheticHead(radius: 150, seed: 8).image())
        #expect(loc.verdict == .wrongSize || loc.verdict != .present)
        let ok = locator.locate(full: SyntheticHead(radius: 182, seed: 8).image())
        #expect(ok.verdict == .present)
    }

    @Test func reportsTiming() {
        let img = SyntheticHead(glare: true, seed: 11).image()
        let locator = CaseLocator()
        let times = (0..<5).map { _ in locator.locate(full: img).milliseconds }
        print("LOCATOR_MS", times.map { String(format: "%.1f", $0) }.joined(separator: " "))
    }

    /// Writes synthetic frames for a SorterEval smoke test when SORTER_SYNTH_DIR is set.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SORTER_SYNTH_DIR"] != nil))
    func writeSyntheticFrames() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SORTER_SYNTH_DIR"]!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var seq = 0
        func write(_ head: SyntheticHead, _ label: String, bursts: Int) {
            for b in 0..<bursts {
                var h = head
                h.seed = UInt64(seq * 31 + b + 1)
                let img = h.image()
                let bytes = img.data.map { UInt8(max(0, min(255, $0))) }
                let provider = CGDataProvider(data: Data(bytes) as CFData)!
                let cg = CGImage(width: img.width, height: img.height, bitsPerComponent: 8, bitsPerPixel: 8,
                                 bytesPerRow: img.width, space: CGColorSpaceCreateDeviceGray(),
                                 bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: nil,
                                 shouldInterpolate: false, intent: .defaultIntent)!
                seq += 1
                let url = dir.appendingPathComponent(String(format: "%05d_%@_%d.jpg", seq, label, b))
                let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
                CGImageDestinationAddImage(dest, cg, nil)
                CGImageDestinationFinalize(dest)
            }
        }
        write(SyntheticHead(), "FC-01", bursts: 4)
        write(SyntheticHead(center: CGPoint(x: 1500, y: 300), face: 95, glare: true), "wolf-01", bursts: 4)
        write(SyntheticHead(center: CGPoint(x: 130, y: 600)), "edge-01", bursts: 3)
        write(SyntheticHead(caseVisible: false), "empty", bursts: 3)
    }

    @Test func sharperImagesScoreHigher() {
        let head = SyntheticHead(seed: 3)
        let sharp = head.image()
        let soft = sharp.blurred(sigma: 3)
        let rim = Circle(x: 960, y: 540, r: 180)
        #expect(CaseLocator.sharpness(sharp, rim: rim) > CaseLocator.sharpness(soft, rim: rim) * 1.5)
    }
}
