//
//  CasePipeline.swift
//  SorterKit
//
//  Pipeline v2: locate → canonical raw crop (stored) → render (at train/run time).
//
//  Canonical crop: 512×512, rim center at (256, 256), scaled so the rim radius is 192 px,
//  unmasked, black outside the camera frame. Because every stored image has the same
//  geometry, masks/processing can change later with only a retrain.
//

import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers

// MARK: - Settings

public enum RenderMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case color = "Color"
    case grayscale = "Grayscale"
    /// Grayscale minus a large blur: keeps stamping, suppresses tarnish and lighting gradients.
    case relief = "Relief"
    public var id: String { rawValue }
}

public enum PhotometricMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// One gain for all channels so the face reaches a standard brightness (color is kept).
    case brightness = "Normalize Brightness"
    case off = "Off"
    public var id: String { rawValue }
}

public enum PrimerMaskStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Detected primer (or the model's calibrated ratio) + 8%, else 50% of the rim.
    case auto = "Auto"
    case fixed = "Fixed %"
    case off = "Off"
    case primerOnly = "Primer Only"
    public var id: String { rawValue }
}

public struct RenderSettings: Codable, Equatable, Hashable, Sendable {
    public var mode: RenderMode = .color
    public var photometric: PhotometricMode = .brightness
    public var primerMask: PrimerMaskStyle = .auto
    /// Primer mask radius as % of the rim radius (Fixed / Primer Only).
    public var primerPercent: Int = 50
    /// Outer mask radius as % of the rim radius.
    public var rimMaskPercent: Int = 98

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RenderSettings()
        mode = c.value(.mode, default: d.mode)
        photometric = c.value(.photometric, default: d.photometric)
        primerMask = c.value(.primerMask, default: d.primerMask)
        primerPercent = c.value(.primerPercent, default: d.primerPercent)
        rimMaskPercent = c.value(.rimMaskPercent, default: d.rimMaskPercent)
    }
}

// MARK: - Calibration

public struct CalibrationSample: Codable, Equatable, Sendable {
    public var rimRadius: Double
    public var primerRatio: Double?
    public var contrast: Double
    public init(rimRadius: Double, primerRatio: Double?, contrast: Double) {
        self.rimRadius = rimRadius
        self.primerRatio = primerRatio
        self.contrast = contrast
    }
}

/// What a model learned about its case size and look (per caliber).
public struct CaseCalibration: Codable, Equatable, Sendable {
    public var rimRadius: Double
    public var rimMAD: Double
    public var primerRatio: Double?
    public var contrast: Double
    public var samples: Int
    public var cameraModel: String?
    public var date: Date

    public var locatorConfig: LocatorConfig {
        LocatorConfig(calibratedRadius: rimRadius, calibratedContrast: contrast)
    }
}

public enum Calibrator {
    public static let samplesNeeded = 10

    /// Median-based calibration; samples more than 4 MAD (min 2 px) from the median are dropped.
    public static func calibrate(_ samples: [CalibrationSample], cameraModel: String?) -> CaseCalibration? {
        guard samples.count >= 5 else { return nil }
        let r0 = median(samples.map(\.rimRadius))
        let mad0 = median(samples.map { abs($0.rimRadius - r0) })
        let kept = samples.filter { abs($0.rimRadius - r0) <= max(2, 4 * mad0) }
        guard kept.count >= 5 else { return nil }
        let r = median(kept.map(\.rimRadius))
        let ratios = kept.compactMap(\.primerRatio)
        return CaseCalibration(
            rimRadius: r,
            rimMAD: median(kept.map { abs($0.rimRadius - r) }),
            primerRatio: ratios.count >= 3 ? median(ratios) : nil,
            contrast: median(kept.map(\.contrast)),
            samples: kept.count,
            cameraModel: cameraModel,
            date: Date()
        )
    }

    static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}

// MARK: - Capture metadata (stored inside the PNG)

public struct CaptureMetadata: Codable, Equatable, Sendable {
    public var pipelineVersion = 2
    public var locatorVersion = 1
    public var captured = Date()
    /// Rim and primer circles in camera-frame pixels.
    public var rim: Circle
    public var primer: Circle?
    public var frameWidth: Int
    public var frameHeight: Int
    public var confidence: Double
    public var contrast: Double
    public var rms: Double
    public var inlierFraction: Double
    public var sharpness: Double
    public var coverage: Double
    public var faceLuma: Double?
    public var clippedFraction: Double?
    public var ledLevel: Int?
    public var prediction: String?
    public var predictionConfidence: Double?

    public init(location: CaseLocation, rim: Circle) {
        self.rim = rim
        primer = location.primer
        frameWidth = location.frameWidth
        frameHeight = location.frameHeight
        confidence = location.confidence
        contrast = location.contrast
        rms = location.rms.isFinite ? location.rms : 99
        inlierFraction = location.inlierFraction
        sharpness = location.sharpness
        coverage = location.frameCoverage
    }

    /// Primer radius as a fraction of the rim radius, if a primer was found.
    public var primerRatio: Double? { primer.map { $0.r / rim.r } }

    public static func read(from url: URL) -> CaptureMetadata? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let png = props[kCGImagePropertyPNGDictionary] as? [CFString: Any],
              let comment = png[kCGImagePropertyPNGDescription] as? String,
              let data = comment.data(using: .utf8)
        else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CaptureMetadata.self, from: data)
    }

    /// Writes `image` as PNG with this metadata embedded as JSON in the PNG Description text chunk
    /// (ImageIO drops the Comment key on write).
    @discardableResult
    public func writePNG(_ image: CGImage, to url: URL) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        guard let json = try? encoder.encode(self), let text = String(data: json, encoding: .utf8),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        let props: [CFString: Any] = [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: text]]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }
}

// MARK: - Canonical crop

public enum CanonicalCrop {
    public static let size = 512
    public static let rimRadius = 192.0
    public static let outputSize = 384

    /// Draws `frame` so `rim` maps to the canonical circle. Areas outside the frame are black.
    public static func make(from frame: CGImage, rim: Circle) -> CGImage? {
        guard rim.r > 1,
              let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        let s = rimRadius / rim.r
        let half = Double(size) / 2
        // Frame pixel (x, y) with top-left origin → canonical (half + s(x−cx), half + s(y−cy)), top-left.
        // CG's origin is bottom-left, so flip both spaces.
        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: CGFloat(half - s * rim.x), y: CGFloat(half - s * rim.y))
        ctx.scaleBy(x: CGFloat(s), y: CGFloat(s))
        ctx.translateBy(x: 0, y: CGFloat(frame.height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(frame, in: CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
        return ctx.makeImage()
    }

    /// Median face luma (0.55–0.92 R) and the fraction of face pixels that are clipped (≥ 250).
    public static func faceStats(_ crop: CGImage) -> (luma: Double, clipped: Double)? {
        guard let luma = LumaImage(crop) else { return nil }
        let c = Double(luma.width) / 2, r = rimRadius * Double(luma.width) / Double(size)
        var values: [Float] = []
        values.reserveCapacity(20_000)
        var clipped = 0
        var y = c - r
        while y <= c + r {
            var x = c - r
            while x <= c + r {
                let d = hypot(x - c, y - c)
                if d >= 0.55 * r, d <= 0.92 * r, let v = luma.sample(x, y) {
                    values.append(v)
                    if v >= 250 { clipped += 1 }
                }
                x += 2
            }
            y += 2
        }
        guard !values.isEmpty else { return nil }
        values.sort()
        return (Double(values[values.count / 2]), Double(clipped) / Double(values.count))
    }
}

// MARK: - Renderer

/// Turns a canonical raw crop into the model's input (384×384). The one code path for
/// training, running, review and previews.
public final class CaseRenderer: @unchecked Sendable {
    public static let shared = CaseRenderer()
    private let context = CIContext(options: [.cacheIntermediates: false])
    /// Target median face luma for brightness normalization.
    public static let targetFaceLuma = 150.0

    public init() {}

    /// - Parameters:
    ///   - primerRatio: detected primer radius / rim radius for this image, if any.
    ///   - calibratedPrimerRatio: the model's typical primer ratio, used when none was detected.
    ///   - rotation: degrees, applied to the raw crop before any masking.
    public func render(_ raw: CGImage, settings: RenderSettings, primerRatio: Double? = nil,
                       calibratedPrimerRatio: Double? = nil, rotation: Double = 0,
                       faceLuma: Double? = nil) -> CGImage? {
        let size = CGFloat(raw.width)
        let center = CGPoint(x: size / 2, y: size / 2)
        let rim = CGFloat(CanonicalCrop.rimRadius) * size / CGFloat(CanonicalCrop.size)
        let extent = CGRect(x: 0, y: 0, width: size, height: size)
        var image = CIImage(cgImage: raw)

        if rotation.truncatingRemainder(dividingBy: 360) != 0 {
            let t = CGAffineTransform(translationX: center.x, y: center.y)
                .rotated(by: CGFloat(rotation * .pi / 180))
                .translatedBy(x: -center.x, y: -center.y)
            image = image.transformed(by: t).cropped(to: extent)
            image = image.composited(over: CIImage(color: .black).cropped(to: extent))
        }

        if settings.photometric == .brightness {
            let measured = faceLuma ?? CanonicalCrop.faceStats(raw)?.luma ?? Self.targetFaceLuma
            let gain = min(1.6, max(0.6, Self.targetFaceLuma / max(measured, 1)))
            image = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: gain, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: gain, w: 0),
            ])
        }

        switch settings.mode {
        case .color:
            break
        case .grayscale:
            image = image.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
        case .relief:
            let gray = image.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
            let blur = gray.clampedToExtent()
                .applyingGaussianBlur(sigma: Double(rim) / 12)
                .cropped(to: extent)
            // gray − blur + 0.5, stretched ×2 for contrast.
            let inverted = blur.applyingFilter("CIColorInvert")
            image = gray.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: inverted])
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 2, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: 2, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 2, w: 0),
                    "inputBiasVector": CIVector(x: -1.5, y: -1.5, z: -1.5, w: 0),
                ])
                .cropped(to: extent)
        }

        // Outer rim mask.
        let rimMask = rim * CGFloat(settings.rimMaskPercent) / 100
        image = Self.mask(image, center: center, radius: rimMask, keepInside: true, extent: extent)

        // Primer mask.
        let primerFraction: Double?
        switch settings.primerMask {
        case .off:
            primerFraction = nil
        case .fixed, .primerOnly:
            primerFraction = Double(settings.primerPercent) / 100
        case .auto:
            primerFraction = (primerRatio ?? calibratedPrimerRatio).map { $0 * 1.08 } ?? 0.50
        }
        if let fraction = primerFraction {
            let radius = rim * CGFloat(fraction)
            image = Self.mask(image, center: center, radius: radius,
                              keepInside: settings.primerMask == .primerOnly, extent: extent)
        }

        // Scale to the model's input size (square, so Vision's centerCrop only rescales).
        let scale = CGFloat(CanonicalCrop.outputSize) / size
        image = image.applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1,
        ])
        let outExtent = CGRect(x: 0, y: 0, width: CanonicalCrop.outputSize, height: CanonicalCrop.outputSize)
        return context.createCGImage(image.cropped(to: outExtent), from: outExtent,
                                     format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// Keeps pixels inside (or outside) a circle; the rest becomes black. 1.5 px soft edge.
    static func mask(_ image: CIImage, center: CGPoint, radius: CGFloat, keepInside: Bool, extent: CGRect) -> CIImage {
        guard let gradient = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: center.x, y: center.y),
            "inputRadius0": max(0, radius - 1.5),
            "inputRadius1": radius,
            "inputColor0": keepInside ? CIColor.white : CIColor.black,
            "inputColor1": keepInside ? CIColor.black : CIColor.white,
        ])?.outputImage?.cropped(to: extent) else { return image }
        let black = CIImage(color: .black).cropped(to: extent)
        return image.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: black, kCIInputMaskImageKey: gradient,
        ])
    }
}
