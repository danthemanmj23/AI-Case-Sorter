import Foundation
import CoreGraphics
import ImageIO
import Testing
@testable import SorterKit

@Suite struct PipelineV2Tests {
    func cgImage(_ luma: LumaImage) -> CGImage {
        let bytes = luma.data.map { UInt8(max(0, min(255, $0))) }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: luma.width, height: luma.height, bitsPerComponent: 8, bitsPerPixel: 8,
                       bytesPerRow: luma.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    func lumaAt(_ image: CGImage, _ x: Double, _ y: Double) -> Float {
        LumaImage(image)!.sample(x, y)!
    }

    @Test func existingModelsDecodeAsLegacyAndNewModelsAreV2() throws {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/models.json", withExtension: nil))
        let models = try JSONDecoder().decode([HeadstampModel].self, from: Data(contentsOf: url))
        #expect(models.allSatisfy { $0.pipelineVersion == 1 && !$0.isV2 })
        #expect(HeadstampModel(name: "New").isV2)
    }

    @Test func canonicalCropCentersAndScalesTheRim() throws {
        let head = SyntheticHead(center: CGPoint(x: 700, y: 400), radius: 160, primerRatio: 0.46, letters: false, noise: 0)
        let frame = cgImage(head.image())
        let rim = Circle(x: 699.5, y: 399.5, r: 160)
        let crop = try #require(CanonicalCrop.make(from: frame, rim: rim))
        #expect(crop.width == 512 && crop.height == 512)
        // Re-locate the rim inside the crop: it must sit at (256, 256) with r = 192.
        let loc = CaseLocator(config: LocatorConfig(radiusRange: 150...230)).locate(full: LumaImage(crop)!)
        let found = try #require(loc.rim)
        #expect(abs(found.x - 255.5) < 1 && abs(found.y - 255.5) < 1, "rim at \(found.x), \(found.y)")
        #expect(abs(found.r - 192) < 1, "r \(found.r)")
    }

    @Test func edgeOfFrameCropStaysSquareWithBlackOutside() throws {
        let head = SyntheticHead(center: CGPoint(x: 100, y: 540), radius: 170, letters: false, noise: 0)
        let crop = try #require(CanonicalCrop.make(from: cgImage(head.image()), rim: Circle(x: 99.5, y: 539.5, r: 170)))
        #expect(crop.width == 512 && crop.height == 512)
        #expect(lumaAt(crop, 20, 256) < 5)       // left of the frame edge → black
        #expect(lumaAt(crop, 440, 256) > 100)    // inside the face on the right
    }

    @Test func primerMaskIsMeasuredFromTheRim() throws {
        let head = SyntheticHead(center: CGPoint(x: 960, y: 540), radius: 180, primerRatio: 0.30, letters: false, noise: 0)
        let crop = try #require(CanonicalCrop.make(from: cgImage(head.image()), rim: Circle(x: 959.5, y: 539.5, r: 180)))
        var settings = RenderSettings()
        settings.primerMask = .fixed
        settings.primerPercent = 50
        settings.photometric = .off
        let out = try #require(CaseRenderer.shared.render(crop, settings: settings))
        #expect(out.width == 384 && out.height == 384)
        let c = 192.0, rimOut = 144.0   // 192 px rim in 512 → 144 px in 384
        #expect(lumaAt(out, c + rimOut * 0.45, c) < 8, "0.45R should be masked")
        #expect(lumaAt(out, c + rimOut * 0.60, c) > 60, "0.60R should be visible")
        #expect(lumaAt(out, c + rimOut * 1.02, c) < 8, "outside the rim mask")
    }

    @Test func rotationKeepsTheMaskCentered() throws {
        let head = SyntheticHead(center: CGPoint(x: 960, y: 540), radius: 180, letters: true, noise: 0)
        let crop = try #require(CanonicalCrop.make(from: cgImage(head.image()), rim: Circle(x: 959.5, y: 539.5, r: 180)))
        var settings = RenderSettings()
        settings.primerMask = .fixed
        settings.primerPercent = 50
        for angle in [0.0, 45, 135, 270] {
            let out = try #require(CaseRenderer.shared.render(crop, settings: settings, rotation: angle))
            for a in stride(from: 0.0, to: 360, by: 45) {
                let t = a * .pi / 180
                #expect(lumaAt(out, 192 + cos(t) * 144 * 0.45, 192 + sin(t) * 144 * 0.45) < 8)
                #expect(lumaAt(out, 192 + cos(t) * 144 * 1.03, 192 + sin(t) * 144 * 1.03) < 8)
            }
        }
    }

    @Test func metadataRoundTripsThroughPNG() throws {
        let head = SyntheticHead(noise: 0)
        let frame = cgImage(head.image())
        let loc = CaseLocator().locate(full: head.image())
        let rim = try #require(loc.rim)
        var meta = CaptureMetadata(location: loc, rim: rim)
        meta.ledLevel = 200
        meta.prediction = "FC"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meta-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let crop = try #require(CanonicalCrop.make(from: frame, rim: rim))
        #expect(meta.writePNG(crop, to: url))
        let back = try #require(CaptureMetadata.read(from: url))
        #expect(back.rim == meta.rim && back.ledLevel == 200 && back.prediction == "FC")
        #expect(abs(back.captured.timeIntervalSince(meta.captured)) < 1)
    }

    @Test func calibrationUsesMedianAndDropsOutliers() throws {
        var samples = (0..<9).map { CalibrationSample(rimRadius: 180 + Double($0 % 3) * 0.5, primerRatio: 0.45, contrast: 150) }
        samples.append(CalibrationSample(rimRadius: 260, primerRatio: nil, contrast: 20))   // stray
        let cal = try #require(Calibrator.calibrate(samples, cameraModel: "test"))
        #expect(abs(cal.rimRadius - 180.5) < 0.6)
        #expect(cal.samples == 9)
        #expect(cal.primerRatio == 0.45)
        #expect(cal.locatorConfig.calibratedRadius == cal.rimRadius)
    }
}
