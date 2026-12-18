//
//  LumaImage.swift
//  SorterKit
//
//  Single-channel float image (0–255), top-left origin, for the case locator.
//

import Foundation
import CoreGraphics

public struct LumaImage: Sendable {
    public let width: Int
    public let height: Int
    public var data: [Float]

    public init(width: Int, height: Int, data: [Float]) {
        precondition(data.count == width * height)
        self.width = width
        self.height = height
        self.data = data
    }

    public init(width: Int, height: Int, fill: Float = 0) {
        self.init(width: width, height: height, data: [Float](repeating: fill, count: width * height))
    }

    /// Converts a CGImage to luma, optionally downscaling so the width is at most `maxWidth`.
    public init?(_ image: CGImage, maxWidth: Int? = nil) {
        var w = image.width, h = image.height
        if let maxWidth, w > maxWidth {
            h = max(1, Int((Double(h) * Double(maxWidth) / Double(w)).rounded()))
            w = maxWidth
        }
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let raw = ctx.data else { return nil }
        let bytes = raw.bindMemory(to: UInt8.self, capacity: w * h)
        // Bitmap memory row 0 is the top of the image.
        var out = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) { out[i] = Float(bytes[i]) }
        self.init(width: w, height: h, data: out)
    }

    @inline(__always) public subscript(x: Int, y: Int) -> Float {
        data[y * width + x]
    }

    @inline(__always) public func contains(_ x: Double, _ y: Double) -> Bool {
        x >= 0 && y >= 0 && x <= Double(width - 1) && y <= Double(height - 1)
    }

    /// Bilinear sample; nil outside the image.
    @inline(__always) public func sample(_ x: Double, _ y: Double) -> Float? {
        guard contains(x, y) else { return nil }
        let x0 = min(Int(x), width - 2), y0 = min(Int(y), height - 2)
        let fx = Float(x - Double(x0)), fy = Float(y - Double(y0))
        let i = y0 * width + x0
        let a = data[i], b = data[i + 1], c = data[i + width], d = data[i + width + 1]
        return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
    }

    /// Separable Gaussian blur.
    public func blurred(sigma: Double) -> LumaImage {
        guard sigma > 0.1 else { return self }
        let radius = max(1, Int((sigma * 3).rounded(.up)))
        var kernel = (-radius...radius).map { Float(exp(-Double($0 * $0) / (2 * sigma * sigma))) }
        let sum = kernel.reduce(0, +)
        kernel = kernel.map { $0 / sum }
        var tmp = [Float](repeating: 0, count: data.count)
        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                var acc: Float = 0
                for k in -radius...radius {
                    let xx = min(max(x + k, 0), width - 1)
                    acc += data[row + xx] * kernel[k + radius]
                }
                tmp[row + x] = acc
            }
        }
        var out = [Float](repeating: 0, count: data.count)
        for y in 0..<height {
            for x in 0..<width {
                var acc: Float = 0
                for k in -radius...radius {
                    let yy = min(max(y + k, 0), height - 1)
                    acc += tmp[yy * width + x] * kernel[k + radius]
                }
                out[y * width + x] = acc
            }
        }
        return LumaImage(width: width, height: height, data: out)
    }

    /// Sobel gradients (gx, gy); borders are zero.
    public func sobel() -> (gx: [Float], gy: [Float]) {
        var gx = [Float](repeating: 0, count: data.count)
        var gy = [Float](repeating: 0, count: data.count)
        guard width > 2, height > 2 else { return (gx, gy) }
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let i = y * width + x
                let tl = data[i - width - 1], t = data[i - width], tr = data[i - width + 1]
                let l = data[i - 1], r = data[i + 1]
                let bl = data[i + width - 1], b = data[i + width], br = data[i + width + 1]
                gx[i] = (tr + 2 * r + br) - (tl + 2 * l + bl)
                gy[i] = (bl + 2 * b + br) - (tl + 2 * t + tr)
            }
        }
        return (gx, gy)
    }
}
