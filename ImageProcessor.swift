//
//  ImageProcessor.swift
//  AICaseSorter
//

import SorterKit
import Foundation
import CoreImage
import CoreGraphics

/// Shared image processor for consistent processing across Fine Tuning, Train, and Run.
/// Stateless apart from a thread-safe CIContext, so it is safe to use off the main thread.
nonisolated final class ImageProcessor: @unchecked Sendable {
    private let ciContext = CIContext()
    
    struct ProcessingConfig {
        // Circle crop settings
        var circleX: Double
        var circleY: Double
        var circleRadius: Double
        var cropPadding: Int
        
        // Processing mode
        var processingMode: ProcessingMode
        var blurSize: Int
        var blurAmount: Int
        var threshold: Int  // For B&W mode
        
        // Primer masking
        var primerMaskMode: PrimerMaskMode
        var primerMaskRadius: Int
        
        init() {
            circleX = 320
            circleY = 240
            circleRadius = 150
            cropPadding = 0
            processingMode = .color
            blurSize = 30
            blurAmount = 3
            threshold = 128
            primerMaskMode = .normal
            primerMaskRadius = 35  // Percentage of brass radius
        }
        
        /// Rig settings (where the case is) + the model's processing settings.
        static func from(imageConfig: ImageProcessingConfig, model: HeadstampModel?) -> ProcessingConfig {
            let processing = model?.processing
                ?? ProcessingSettings(processingMode: imageConfig.processingMode,
                                      primerMaskRadius: imageConfig.primerMaskRadius)
            return from(imageConfig: imageConfig, processing: processing)
        }

        static func from(imageConfig: ImageProcessingConfig, processing: ProcessingSettings,
                         circle: (x: Double, y: Double, radius: Double)? = nil) -> ProcessingConfig {
            var config = ProcessingConfig()
            config.circleX = circle?.x ?? imageConfig.circleX
            config.circleY = circle?.y ?? imageConfig.circleY
            config.circleRadius = circle?.radius ?? imageConfig.circleRadius
            config.cropPadding = imageConfig.cropPadding
            config.processingMode = processing.processingMode
            config.primerMaskMode = processing.primerMaskMode
            config.primerMaskRadius = processing.primerMaskRadius
            config.blurSize = processing.blurSize
            config.blurAmount = processing.blurAmount
            config.threshold = processing.threshold
            return config
        }
    }

    struct DetectionConfig {
        var expectedBrassRadius: Double
        var brightnessThreshold: Int  // 0-255, pixels brighter than this are "brass"

        static func from(imageConfig: ImageProcessingConfig) -> DetectionConfig {
            return DetectionConfig(
                expectedBrassRadius: imageConfig.expectedBrassRadius,
                brightnessThreshold: imageConfig.brightnessThreshold
            )
        }
    }
    
    struct PreparedCase: @unchecked Sendable {
        let image: CGImage
        let circle: (x: Double, y: Double, radius: Double)
        /// False when Manual mode (fixed circle) was used.
        let detected: Bool
        /// Size of the camera frame the circle refers to (pixels, top-left origin).
        var frameSize: CGSize = .zero
    }

    /// The one pipeline used by Train, Run, Review and Fine Tuning:
    /// locate the case (Automatic or Manual) → crop → process → circular mask → primer mask.
    /// Returns nil in Automatic mode when no case is visible (empty pocket).
    func prepareCase(from frame: CGImage, rig: ImageProcessingConfig, processing: ProcessingSettings) -> PreparedCase? {
        var circle = (x: rig.circleX, y: rig.circleY, radius: rig.circleRadius)
        var detected = false
        if rig.detectionMode == .automatic {
            guard let found = detectBrassCircle(in: frame, config: .from(imageConfig: rig)) else { return nil }
            circle = found
            detected = true
        }
        let config = ProcessingConfig.from(imageConfig: rig, processing: processing, circle: circle)
        guard let image = process(image: frame, config: config) else { return nil }
        return PreparedCase(image: image, circle: circle, detected: detected,
                            frameSize: CGSize(width: frame.width, height: frame.height))
    }

    /// Rotates an image about its center, keeping its size (corners are cropped).
    static func rotate(_ image: CGImage, degrees: Double) -> CGImage? {
        if degrees.truncatingRemainder(dividingBy: 360) == 0 { return image }
        let radians = degrees * .pi / 180.0
        let size = CGSize(width: image.width, height: image.height)
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.translateBy(x: size.width / 2, y: size.height / 2)
        context.rotate(by: radians)
        context.translateBy(x: -size.width / 2, y: -size.height / 2)
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }

    /// Process an image with the given configuration
    func process(image: CGImage, config: ProcessingConfig) -> CGImage? {
        var ciImage = CIImage(cgImage: image)
        let imageWidth = Double(image.width)
        let imageHeight = Double(image.height)
        
        // Step 1: Crop to circle (with bounds checking)
        let effectiveRadius = config.circleRadius + Double(config.cropPadding)
        
        // Clamp crop rect to image bounds
        let cropX = max(0, config.circleX - effectiveRadius)
        let cropY = max(0, imageHeight - config.circleY - effectiveRadius)
        let cropRight = min(imageWidth, config.circleX + effectiveRadius)
        let cropTop = min(imageHeight, imageHeight - config.circleY + effectiveRadius)
        
        let cropRect = CGRect(
            x: cropX,
            y: cropY,
            width: cropRight - cropX,
            height: cropTop - cropY
        )
        
        // Ensure valid crop rect
        guard cropRect.width > 0 && cropRect.height > 0 else {
            return nil
        }
        
        ciImage = ciImage.cropped(to: cropRect)
        
        // Check if crop produced valid image
        guard !ciImage.extent.isEmpty else {
            return nil
        }
        
        // Step 2: Apply processing mode
        ciImage = applyProcessingMode(to: ciImage, mode: config.processingMode, config: config)
        
        // Step 3: Apply circular mask (black corners)
        ciImage = applyCircularMask(to: ciImage)
        
        // Step 4: Apply primer masking
        ciImage = applyPrimerMask(to: ciImage, mode: config.primerMaskMode, radius: config.primerMaskRadius)
        
        // Render final image
        return ciContext.createCGImage(ciImage, from: ciImage.extent)
    }
    
    /// Detect brass circle in image using brightness thresholding.
    /// Brass is the brightest region against the dark housing background.
    /// Returns the centroid and radius of the largest bright blob, or nil if nothing found.
    func detectBrassCircle(in image: CGImage, config: DetectionConfig) -> (x: Double, y: Double, radius: Double)? {
        let width = image.width
        let height = image.height

        guard width > 0, height > 0 else { return nil }

        // Get raw pixel data
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        guard let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)

        // Step 1: Compute brightness for each pixel and apply threshold.
        // Use adaptive threshold if no explicit one is set: Otsu-style between
        // dark background and bright brass.
        let threshold = config.brightnessThreshold > 0
            ? config.brightnessThreshold
            : computeAdaptiveThreshold(pixels: pixels, width: width, height: height)

        // Step 2: Build a binary mask (true = bright pixel = potential brass)
        // We downsample by 2x to speed up connected component analysis
        let dsScale = 2
        let dsWidth = width / dsScale
        let dsHeight = height / dsScale

        var mask = [Bool](repeating: false, count: dsWidth * dsHeight)
        for dsY in 0..<dsHeight {
            for dsX in 0..<dsWidth {
                let srcX = dsX * dsScale
                let srcY = dsY * dsScale
                let i = (srcY * width + srcX) * 4
                let brightness = (Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2])) / 3
                mask[dsY * dsWidth + dsX] = brightness >= threshold
            }
        }

        // Step 3: Connected component labeling (two-pass) to find the largest bright blob
        var labels = [Int](repeating: 0, count: dsWidth * dsHeight)
        var nextLabel = 1
        var equivalences = [Int: Int]()  // Union-Find parent map

        func find(_ x: Int) -> Int {
            var root = x
            while let parent = equivalences[root], parent != root {
                root = parent
            }
            // Path compression
            var current = x
            while current != root {
                let parent = equivalences[current] ?? current
                equivalences[current] = root
                current = parent
            }
            return root
        }

        func union(_ a: Int, _ b: Int) {
            let ra = find(a)
            let rb = find(b)
            if ra != rb {
                equivalences[max(ra, rb)] = min(ra, rb)
            }
        }

        // First pass: assign labels
        for y in 0..<dsHeight {
            for x in 0..<dsWidth {
                let idx = y * dsWidth + x
                guard mask[idx] else { continue }

                let leftLabel = x > 0 ? labels[idx - 1] : 0
                let topLabel = y > 0 ? labels[idx - dsWidth] : 0

                if leftLabel == 0 && topLabel == 0 {
                    labels[idx] = nextLabel
                    equivalences[nextLabel] = nextLabel
                    nextLabel += 1
                } else if leftLabel != 0 && topLabel == 0 {
                    labels[idx] = leftLabel
                } else if leftLabel == 0 && topLabel != 0 {
                    labels[idx] = topLabel
                } else {
                    labels[idx] = min(leftLabel, topLabel)
                    if leftLabel != topLabel {
                        union(leftLabel, topLabel)
                    }
                }
            }
        }

        // Second pass: resolve labels and compute component stats
        struct BlobStats {
            var count: Int = 0
            var sumX: Double = 0
            var sumY: Double = 0
            var minX: Int = Int.max
            var maxX: Int = 0
            var minY: Int = Int.max
            var maxY: Int = 0
        }

        var blobMap = [Int: BlobStats]()

        for y in 0..<dsHeight {
            for x in 0..<dsWidth {
                let idx = y * dsWidth + x
                guard labels[idx] != 0 else { continue }
                let root = find(labels[idx])
                labels[idx] = root

                var stats = blobMap[root] ?? BlobStats()
                stats.count += 1
                stats.sumX += Double(x)
                stats.sumY += Double(y)
                stats.minX = min(stats.minX, x)
                stats.maxX = max(stats.maxX, x)
                stats.minY = min(stats.minY, y)
                stats.maxY = max(stats.maxY, y)
                blobMap[root] = stats
            }
        }

        // Find the largest blob
        guard let largest = blobMap.max(by: { $0.value.count < $1.value.count }) else {
            return nil
        }

        let blob = largest.value

        // Minimum size filter: blob must be at least 1% of the image area
        let minPixels = (dsWidth * dsHeight) / 100
        guard blob.count >= minPixels else { return nil }

        // Calculate centroid in downsampled coordinates, then scale back up
        let centroidDsX = blob.sumX / Double(blob.count)
        let centroidDsY = blob.sumY / Double(blob.count)

        // Convert to full-resolution coordinates (top-left origin for CGImage)
        let centroidX = (centroidDsX + 0.5) * Double(dsScale)
        let centroidY = (centroidDsY + 0.5) * Double(dsScale)

        // Estimate radius from the blob's bounding box
        let blobWidth = Double(blob.maxX - blob.minX + 1) * Double(dsScale)
        let blobHeight = Double(blob.maxY - blob.minY + 1) * Double(dsScale)
        let estimatedRadius = max(blobWidth, blobHeight) / 2.0

        // Use the expected brass radius if configured, otherwise use the estimated one
        let radius = config.expectedBrassRadius > 0 ? config.expectedBrassRadius : estimatedRadius

        return (centroidX, centroidY, radius)
    }

    /// Compute an adaptive brightness threshold using Otsu's method.
    /// Finds the threshold that minimizes within-class variance between dark (background)
    /// and bright (brass) pixels.
    private func computeAdaptiveThreshold(pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int) -> Int {
        // Build brightness histogram (sample every 4th pixel for speed)
        var histogram = [Int](repeating: 0, count: 256)
        let step = 4
        var totalSamples = 0

        for y in stride(from: 0, to: height, by: step) {
            for x in stride(from: 0, to: width, by: step) {
                let i = (y * width + x) * 4
                let brightness = (Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2])) / 3
                histogram[brightness] += 1
                totalSamples += 1
            }
        }

        guard totalSamples > 0 else { return 80 }

        // Otsu's method
        var sumTotal: Double = 0
        for i in 0..<256 {
            sumTotal += Double(i) * Double(histogram[i])
        }

        var sumBg: Double = 0
        var weightBg: Int = 0
        var maxVariance: Double = 0
        var bestThreshold = 80

        for t in 0..<256 {
            weightBg += histogram[t]
            let weightFg = totalSamples - weightBg
            guard weightBg > 0, weightFg > 0 else { continue }

            sumBg += Double(t) * Double(histogram[t])
            let meanBg = sumBg / Double(weightBg)
            let meanFg = (sumTotal - sumBg) / Double(weightFg)

            let variance = Double(weightBg) * Double(weightFg) * (meanBg - meanFg) * (meanBg - meanFg)
            if variance > maxVariance {
                maxVariance = variance
                bestThreshold = t
            }
        }

        // Add a small margin above the Otsu threshold to be more selective
        return min(bestThreshold + 15, 255)
    }
    
    // MARK: - Private Methods
    
    private func applyProcessingMode(to image: CIImage, mode: ProcessingMode, config: ProcessingConfig) -> CIImage {
        var output = image
        let extent = image.extent
        
        switch mode {
        case .color:
            return image
            
        case .grayscaleBlur:
            // Convert to grayscale
            if let grayscale = CIFilter(name: "CIColorControls") {
                grayscale.setValue(output, forKey: kCIInputImageKey)
                grayscale.setValue(0.0, forKey: kCIInputSaturationKey)
                if let result = grayscale.outputImage {
                    output = result
                }
            }
            // Apply Gaussian blur
            if let blur = CIFilter(name: "CIGaussianBlur") {
                blur.setValue(output, forKey: kCIInputImageKey)
                blur.setValue(Double(config.blurAmount), forKey: kCIInputRadiusKey)
                if let result = blur.outputImage {
                    output = result.cropped(to: extent)
                }
            }
            
        case .blackAndWhite:
            // Convert to grayscale
            if let grayscale = CIFilter(name: "CIColorControls") {
                grayscale.setValue(output, forKey: kCIInputImageKey)
                grayscale.setValue(0.0, forKey: kCIInputSaturationKey)
                if let result = grayscale.outputImage {
                    output = result
                }
            }
            // Apply threshold
            let threshold = Double(config.threshold) / 255.0
            if let thresholdFilter = CIFilter(name: "CIColorMatrix") {
                thresholdFilter.setValue(output, forKey: kCIInputImageKey)
                thresholdFilter.setValue(CIVector(x: 10, y: 0, z: 0, w: 0), forKey: "inputRVector")
                thresholdFilter.setValue(CIVector(x: 0, y: 10, z: 0, w: 0), forKey: "inputGVector")
                thresholdFilter.setValue(CIVector(x: 0, y: 0, z: 10, w: 0), forKey: "inputBVector")
                thresholdFilter.setValue(CIVector(x: -threshold * 10 + 0.5, y: -threshold * 10 + 0.5, z: -threshold * 10 + 0.5, w: 0), forKey: "inputBiasVector")
                if let result = thresholdFilter.outputImage {
                    output = result
                }
            }
            
        case .edgesOnly:
            // Convert to grayscale
            if let grayscale = CIFilter(name: "CIColorControls") {
                grayscale.setValue(output, forKey: kCIInputImageKey)
                grayscale.setValue(0.0, forKey: kCIInputSaturationKey)
                if let result = grayscale.outputImage {
                    output = result
                }
            }
            // Apply edge detection
            if let edges = CIFilter(name: "CIEdges") {
                edges.setValue(output, forKey: kCIInputImageKey)
                edges.setValue(5.0, forKey: kCIInputIntensityKey)
                if let result = edges.outputImage {
                    output = result
                }
            }
        }
        
        return output
    }
    
    private func applyCircularMask(to image: CIImage) -> CIImage {
        let extent = image.extent
        let centerX = extent.midX
        let centerY = extent.midY
        let radius = min(extent.width, extent.height) / 2
        
        guard let radialGradient = CIFilter(name: "CIRadialGradient") else { return image }
        radialGradient.setValue(CIVector(x: centerX, y: centerY), forKey: "inputCenter")
        radialGradient.setValue(radius - 1, forKey: "inputRadius0")
        radialGradient.setValue(radius, forKey: "inputRadius1")
        radialGradient.setValue(CIColor.white, forKey: "inputColor0")
        radialGradient.setValue(CIColor.black, forKey: "inputColor1")
        
        guard let gradientImage = radialGradient.outputImage?.cropped(to: extent) else { return image }
        
        let blackBackground = CIImage(color: .black).cropped(to: extent)
        
        guard let blend = CIFilter(name: "CIBlendWithMask") else { return image }
        blend.setValue(image, forKey: kCIInputImageKey)
        blend.setValue(blackBackground, forKey: kCIInputBackgroundImageKey)
        blend.setValue(gradientImage, forKey: kCIInputMaskImageKey)
        
        return blend.outputImage ?? image
    }
    
    private func applyPrimerMask(to image: CIImage, mode: PrimerMaskMode, radius: Int) -> CIImage {
        let extent = image.extent
        let centerX = extent.midX
        let centerY = extent.midY
        let imageRadius = min(extent.width, extent.height) / 2
        
        // Interpret primer mask radius as a percentage of the image radius (0-100)
        // e.g., radius of 30 means primer mask is 30% of the brass radius
        let primerRadius = imageRadius * Double(radius) / 100.0
        
        switch mode {
        case .normal:
            // No masking
            return image
            
        case .maskPrimer:
            // Black out the primer (center circle)
            guard let radialGradient = CIFilter(name: "CIRadialGradient") else { return image }
            radialGradient.setValue(CIVector(x: centerX, y: centerY), forKey: "inputCenter")
            radialGradient.setValue(primerRadius - 2, forKey: "inputRadius0")
            radialGradient.setValue(primerRadius, forKey: "inputRadius1")
            radialGradient.setValue(CIColor.black, forKey: "inputColor0")  // Center is black (masked)
            radialGradient.setValue(CIColor.white, forKey: "inputColor1")  // Outside is white (visible)
            
            guard let gradientImage = radialGradient.outputImage?.cropped(to: extent) else { return image }
            
            let blackBackground = CIImage(color: .black).cropped(to: extent)
            
            guard let blend = CIFilter(name: "CIBlendWithMask") else { return image }
            blend.setValue(image, forKey: kCIInputImageKey)
            blend.setValue(blackBackground, forKey: kCIInputBackgroundImageKey)
            blend.setValue(gradientImage, forKey: kCIInputMaskImageKey)
            
            return blend.outputImage ?? image
            
        case .primerOnly:
            // Show only the primer (black out everything outside)
            guard let radialGradient = CIFilter(name: "CIRadialGradient") else { return image }
            radialGradient.setValue(CIVector(x: centerX, y: centerY), forKey: "inputCenter")
            radialGradient.setValue(primerRadius - 2, forKey: "inputRadius0")
            radialGradient.setValue(primerRadius, forKey: "inputRadius1")
            radialGradient.setValue(CIColor.white, forKey: "inputColor0")  // Center is white (visible)
            radialGradient.setValue(CIColor.black, forKey: "inputColor1")  // Outside is black (masked)
            
            guard let gradientImage = radialGradient.outputImage?.cropped(to: extent) else { return image }
            
            let blackBackground = CIImage(color: .black).cropped(to: extent)
            
            guard let blend = CIFilter(name: "CIBlendWithMask") else { return image }
            blend.setValue(image, forKey: kCIInputImageKey)
            blend.setValue(blackBackground, forKey: kCIInputBackgroundImageKey)
            blend.setValue(gradientImage, forKey: kCIInputMaskImageKey)
            
            return blend.outputImage ?? image
        }
    }
}
