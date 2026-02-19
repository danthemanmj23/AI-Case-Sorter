//
//  FineTuningSettingsTab.swift
//  AICaseSorter
//

import SwiftUI
import UniformTypeIdentifiers

struct FineTuningSettingsTab: View {
    @EnvironmentObject var appState: AppState
    @State private var originalImage: CGImage?
    @State private var processedImage: CGImage?
    @State private var processingTime: Double = 0
    @State private var showImagePicker = false

    // Local copies for real-time preview
    @State private var detectionMode: DetectionMode = .automatic
    @State private var scanPrecision: Int = 4
    @State private var scanSensitivity: Double = 3.0
    @State private var cropPadding: Int = 1
    @State private var bgCliff: Int = 0
    @State private var processingMode: ProcessingMode = .color

    // Manual circle positioning
    @State private var circleX: Double = 320
    @State private var circleY: Double = 240
    @State private var circleRadius: Double = 150
    @State private var hasDetectedCircle: Bool = false

    // Auto-detection settings
    @State private var brightnessThreshold: Int = 0
    @State private var expectedBrassRadius: Double = 175

    // Primer mask settings
    @State private var primerMaskRadius: Int = 35

    // Show manual X/Y/Radius sliders only in Manual mode
    private var showManualControls: Bool {
        detectionMode == .manual
    }

    // Apply circle crop in ALL modes when we have detected/set a circle
    private var shouldApplyCircleCrop: Bool {
        hasDetectedCircle || detectionMode != .automatic
    }

    var body: some View {
        HStack(spacing: 16) {
            // Left side - controls
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    // Action buttons
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Button("Capture") {
                                if let frame = appState.camera.currentFrame {
                                    originalImage = frame
                                    if detectionMode == .automatic {
                                        detectCircle(in: frame)
                                    }
                                    if detectionMode == .manual && !hasDetectedCircle && circleX == 320 && circleY == 240 {
                                        circleX = Double(frame.width) / 2
                                        circleY = Double(frame.height) / 2
                                    }
                                    hasDetectedCircle = true
                                    processImage()
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!appState.camera.isCapturing)

                            Button("Load...") {
                                showImagePicker = true
                            }

                            Button("Feed") {
                                Task { await appState.serial.feedNext() }
                            }
                            .disabled(!appState.serial.connectionState.isConnected)
                        }

                        if detectionMode == .automatic {
                            Button("Re-detect Circle") {
                                if let frame = originalImage {
                                    detectCircle(in: frame)
                                    processImage()
                                }
                            }
                            .disabled(originalImage == nil)
                        }

                        if !appState.camera.isCapturing {
                            Label("Start camera in Settings first", systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }

                    Divider()

                    Picker("Detection Mode", selection: $detectionMode) {
                        ForEach(DetectionMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }

                    // Manual circle controls
                    if showManualControls {
                        GroupBox("Circle Position") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Click on the image to set center")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)

                                HStack(spacing: 4) {
                                    Text("X:").frame(width: 45, alignment: .leading)
                                    Button(action: { circleX = max(0, circleX - 1) }) {
                                        Image(systemName: "chevron.left")
                                    }
                                    .buttonStyle(.borderless)
                                    Slider(value: $circleX, in: 0...Double(originalImage?.width ?? 640))
                                        .frame(width: 80)
                                    Button(action: { circleX = min(Double(originalImage?.width ?? 640), circleX + 1) }) {
                                        Image(systemName: "chevron.right")
                                    }
                                    .buttonStyle(.borderless)
                                    Text("\(Int(circleX))").frame(width: 45).monospacedDigit()
                                }

                                HStack(spacing: 4) {
                                    Text("Y:").frame(width: 45, alignment: .leading)
                                    Button(action: { circleY = max(0, circleY - 1) }) {
                                        Image(systemName: "chevron.left")
                                    }
                                    .buttonStyle(.borderless)
                                    Slider(value: $circleY, in: 0...Double(originalImage?.height ?? 480))
                                        .frame(width: 80)
                                    Button(action: { circleY = min(Double(originalImage?.height ?? 480), circleY + 1) }) {
                                        Image(systemName: "chevron.right")
                                    }
                                    .buttonStyle(.borderless)
                                    Text("\(Int(circleY))").frame(width: 45).monospacedDigit()
                                }

                                HStack(spacing: 4) {
                                    Text("Radius:").frame(width: 45, alignment: .leading)
                                    Button(action: { circleRadius = max(20, circleRadius - 1) }) {
                                        Image(systemName: "chevron.left")
                                    }
                                    .buttonStyle(.borderless)
                                    Slider(value: $circleRadius, in: 20...500)
                                        .frame(width: 80)
                                    Button(action: { circleRadius = min(500, circleRadius + 1) }) {
                                        Image(systemName: "chevron.right")
                                    }
                                    .buttonStyle(.borderless)
                                    Text("\(Int(circleRadius))").frame(width: 45).monospacedDigit()
                                }

                                Button("Center") {
                                    if let img = originalImage {
                                        circleX = Double(img.width) / 2
                                        circleY = Double(img.height) / 2
                                    }
                                }
                                .font(.caption)
                            }
                            .padding(6)
                        }
                    }

                    Divider()

                    HStack {
                        Text("Crop Padding:")
                        Slider(value: Binding(
                            get: { Double(cropPadding) },
                            set: { cropPadding = Int($0) }
                        ), in: 0...50, step: 1)
                        .frame(width: 80)
                        Text("\(cropPadding)").frame(width: 25)
                    }

                    HStack {
                        Text("BG Cliff:")
                        Slider(value: Binding(
                            get: { Double(bgCliff) },
                            set: { bgCliff = Int($0) }
                        ), in: 0...255, step: 1)
                        .frame(width: 80)
                        Text("\(bgCliff)").frame(width: 25)
                    }

                    Picker("Processing Mode", selection: $processingMode) {
                        ForEach(ProcessingMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }

                    HStack {
                        Text("Primer Mask %:")
                        Slider(value: Binding(
                            get: { Double(primerMaskRadius) },
                            set: { primerMaskRadius = Int($0) }
                        ), in: 10...60, step: 1)
                        .frame(width: 80)
                        Text("\(primerMaskRadius)").frame(width: 25)
                    }

                    Divider()

                    // Auto-Detection Settings
                    if detectionMode == .automatic {
                        GroupBox("Auto-Detection Settings") {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("Threshold:")
                                    Slider(value: Binding(
                                        get: { Double(brightnessThreshold) },
                                        set: { brightnessThreshold = Int($0) }
                                    ), in: 0...255, step: 1)
                                    .frame(width: 80)
                                    Text(brightnessThreshold == 0 ? "Auto" : "\(brightnessThreshold)")
                                        .frame(width: 35)
                                }

                                Text(brightnessThreshold == 0
                                     ? "Adaptive threshold (recommended)"
                                     : "Fixed brightness threshold")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)

                                HStack(spacing: 4) {
                                    Text("Brass R:").frame(width: 55, alignment: .leading)
                                    Slider(value: $expectedBrassRadius, in: 50...400)
                                        .frame(width: 80)
                                    Text("\(Int(expectedBrassRadius))").frame(width: 35)
                                }

                                Text("Expected brass radius for cropping (0 = use detected size)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(6)
                        }
                    }

                    Spacer(minLength: 16)

                    HStack {
                        Button("Recommended") {
                            applyRecommendedSettings()
                        }
                        .font(.caption)

                        Spacer()

                        Button("Save Changes") {
                            applySettings()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding()
            }
            .frame(width: 300)

            // Right side - image previews
            VStack(spacing: 12) {
                // Original image with circle overlay
                VStack(spacing: 4) {
                    HStack {
                        Text("Original").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if showManualControls {
                            Text("Click to set center").font(.caption2).foregroundStyle(.green)
                        }
                    }

                    if let img = originalImage {
                        GeometryReader { geo in
                            let imageSize = CGSize(width: img.width, height: img.height)
                            let displaySize = aspectFitSize(imageSize, in: geo.size)
                            let scale = displaySize.width / imageSize.width
                            let offsetX = (geo.size.width - displaySize.width) / 2
                            let offsetY = (geo.size.height - displaySize.height) / 2

                            ZStack {
                                Image(decorative: img, scale: 1.0)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: displaySize.width, height: displaySize.height)
                                    .position(x: geo.size.width / 2, y: geo.size.height / 2)

                                if shouldApplyCircleCrop {
                                    Circle()
                                        .stroke(Color.green, lineWidth: 2)
                                        .frame(width: circleRadius * 2 * scale, height: circleRadius * 2 * scale)
                                        .position(
                                            x: offsetX + circleX * scale,
                                            y: offsetY + circleY * scale
                                        )

                                    Path { path in
                                        let cx = offsetX + circleX * scale
                                        let cy = offsetY + circleY * scale
                                        path.move(to: CGPoint(x: cx - 8, y: cy))
                                        path.addLine(to: CGPoint(x: cx + 8, y: cy))
                                        path.move(to: CGPoint(x: cx, y: cy - 8))
                                        path.addLine(to: CGPoint(x: cx, y: cy + 8))
                                    }
                                    .stroke(Color.green, lineWidth: 1)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { location in
                                if showManualControls {
                                    let tapX = (location.x - offsetX) / scale
                                    let tapY = (location.y - offsetY) / scale
                                    circleX = max(0, min(Double(img.width), tapX))
                                    circleY = max(0, min(Double(img.height), tapY))
                                    processImage()
                                }
                            }
                        }
                        .frame(height: 220)
                        .background(Color.gray.opacity(0.2))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.gray.opacity(0.3))
                            .frame(height: 220)
                            .overlay {
                                Text("Capture or load an image")
                                    .foregroundStyle(.secondary)
                            }
                    }
                }

                // Processed image
                VStack(spacing: 4) {
                    HStack {
                        Text("Processed").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if processingTime > 0 {
                            Text("\(Int(processingTime)) ms")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                    if let img = processedImage {
                        Image(decorative: img, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(height: 220)
                            .background(Color.gray.opacity(0.2))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.gray.opacity(0.3))
                            .frame(height: 220)
                            .overlay {
                                Text(showManualControls ? "Cropped to circle area" : "Adjust settings to preview")
                                    .foregroundStyle(.secondary)
                            }
                    }
                }
            }
            .frame(minWidth: 380)
            .padding()
        }
        .padding()
        .onAppear {
            loadCurrentSettings()
        }
        .onChange(of: detectionMode) { _, _ in processImage() }
        .onChange(of: scanPrecision) { _, _ in processImage() }
        .onChange(of: scanSensitivity) { _, _ in processImage() }
        .onChange(of: cropPadding) { _, _ in processImage() }
        .onChange(of: bgCliff) { _, _ in processImage() }
        .onChange(of: processingMode) { _, _ in processImage() }
        .onChange(of: circleX) { _, _ in processImage() }
        .onChange(of: circleY) { _, _ in processImage() }
        .onChange(of: circleRadius) { _, _ in processImage() }
        .onChange(of: primerMaskRadius) { _, _ in processImage() }
        .onChange(of: brightnessThreshold) { _, _ in
            if detectionMode == .automatic, let frame = originalImage {
                detectCircle(in: frame)
                processImage()
            }
        }
        .onChange(of: expectedBrassRadius) { _, _ in
            if detectionMode == .automatic, let frame = originalImage {
                detectCircle(in: frame)
                processImage()
            }
        }
        .fileImporter(isPresented: $showImagePicker, allowedContentTypes: [.image]) { result in
            if case .success(let url) = result {
                loadImage(from: url)
            }
        }
    }

    private func loadCurrentSettings() {
        detectionMode = appState.serial.imageProcessingConfig.detectionMode
        cropPadding = appState.serial.imageProcessingConfig.cropPadding
        bgCliff = appState.serial.imageProcessingConfig.bgCliff
        processingMode = appState.serial.imageProcessingConfig.processingMode
        circleX = appState.serial.imageProcessingConfig.circleX
        circleY = appState.serial.imageProcessingConfig.circleY
        circleRadius = appState.serial.imageProcessingConfig.circleRadius
        brightnessThreshold = appState.serial.imageProcessingConfig.brightnessThreshold
        expectedBrassRadius = appState.serial.imageProcessingConfig.expectedBrassRadius
        primerMaskRadius = appState.serial.imageProcessingConfig.primerMaskRadius
    }

    private func aspectFitSize(_ imageSize: CGSize, in containerSize: CGSize) -> CGSize {
        let widthRatio = containerSize.width / imageSize.width
        let heightRatio = containerSize.height / imageSize.height
        let scale = min(widthRatio, heightRatio)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    private func loadImage(from url: URL) {
        guard url.startAccessingSecurityScopedResource() else { return }
        defer { url.stopAccessingSecurityScopedResource() }

        if let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil),
           let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) {
            originalImage = cgImage
            if detectionMode == .automatic {
                detectCircle(in: cgImage)
            }
            if detectionMode == .manual && !hasDetectedCircle && circleX == 320 && circleY == 240 {
                circleX = Double(cgImage.width) / 2
                circleY = Double(cgImage.height) / 2
            }
            hasDetectedCircle = true
            processImage()
        }
    }

    private func processImage() {
        guard let original = originalImage else {
            processedImage = nil
            return
        }

        let startTime = CFAbsoluteTimeGetCurrent()

        var ciImage = CIImage(cgImage: original)
        var finalExtent = ciImage.extent

        if shouldApplyCircleCrop {
            let effectiveRadius = circleRadius + Double(cropPadding)
            let cropRect = CGRect(
                x: circleX - effectiveRadius,
                y: Double(original.height) - circleY - effectiveRadius,
                width: effectiveRadius * 2,
                height: effectiveRadius * 2
            )
            ciImage = ciImage.cropped(to: cropRect)
            finalExtent = ciImage.extent
        }

        var outputImage = ciImage

        switch processingMode {
        case .color:
            outputImage = ciImage

        case .grayscaleBlur:
            if let grayscaleFilter = CIFilter(name: "CIColorControls") {
                grayscaleFilter.setValue(outputImage, forKey: kCIInputImageKey)
                grayscaleFilter.setValue(0.0, forKey: kCIInputSaturationKey)
                if let result = grayscaleFilter.outputImage {
                    outputImage = result
                }
            }
            if let blurFilter = CIFilter(name: "CIGaussianBlur") {
                blurFilter.setValue(outputImage, forKey: kCIInputImageKey)
                blurFilter.setValue(scanSensitivity, forKey: kCIInputRadiusKey)
                if let result = blurFilter.outputImage {
                    outputImage = result.cropped(to: finalExtent)
                }
            }

        case .blackAndWhite:
            if let grayscaleFilter = CIFilter(name: "CIColorControls") {
                grayscaleFilter.setValue(outputImage, forKey: kCIInputImageKey)
                grayscaleFilter.setValue(0.0, forKey: kCIInputSaturationKey)
                if let result = grayscaleFilter.outputImage {
                    outputImage = result
                }
            }
            let threshold = Double(bgCliff) / 255.0
            if let thresholdFilter = CIFilter(name: "CIColorMatrix") {
                thresholdFilter.setValue(outputImage, forKey: kCIInputImageKey)
                thresholdFilter.setValue(CIVector(x: 10, y: 0, z: 0, w: 0), forKey: "inputRVector")
                thresholdFilter.setValue(CIVector(x: 0, y: 10, z: 0, w: 0), forKey: "inputGVector")
                thresholdFilter.setValue(CIVector(x: 0, y: 0, z: 10, w: 0), forKey: "inputBVector")
                thresholdFilter.setValue(CIVector(x: -threshold * 10 + 0.5, y: -threshold * 10 + 0.5, z: -threshold * 10 + 0.5, w: 0), forKey: "inputBiasVector")
                if let result = thresholdFilter.outputImage {
                    outputImage = result
                }
            }

        case .edgesOnly:
            if let grayscaleFilter = CIFilter(name: "CIColorControls") {
                grayscaleFilter.setValue(outputImage, forKey: kCIInputImageKey)
                grayscaleFilter.setValue(0.0, forKey: kCIInputSaturationKey)
                if let result = grayscaleFilter.outputImage {
                    outputImage = result
                }
            }
            if let edgeFilter = CIFilter(name: "CIEdges") {
                edgeFilter.setValue(outputImage, forKey: kCIInputImageKey)
                edgeFilter.setValue(scanSensitivity * 2, forKey: kCIInputIntensityKey)
                if let result = edgeFilter.outputImage {
                    outputImage = result
                }
            }
        }

        if shouldApplyCircleCrop {
            outputImage = applyCircularMask(to: outputImage)
        }

        outputImage = applyPrimerMaskPreview(to: outputImage)

        let context = CIContext()
        if let cgOutput = context.createCGImage(outputImage, from: outputImage.extent) {
            processedImage = cgOutput
        }

        processingTime = (CFAbsoluteTimeGetCurrent() - startTime) * 1000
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

        guard let blendFilter = CIFilter(name: "CIBlendWithMask") else { return image }
        blendFilter.setValue(image, forKey: kCIInputImageKey)
        blendFilter.setValue(blackBackground, forKey: kCIInputBackgroundImageKey)
        blendFilter.setValue(gradientImage, forKey: kCIInputMaskImageKey)

        return blendFilter.outputImage ?? image
    }

    private func applyPrimerMaskPreview(to image: CIImage) -> CIImage {
        let extent = image.extent
        let centerX = extent.midX
        let centerY = extent.midY
        let imageRadius = min(extent.width, extent.height) / 2

        let primerRadius = imageRadius * Double(primerMaskRadius) / 100.0

        guard let radialGradient = CIFilter(name: "CIRadialGradient") else { return image }
        radialGradient.setValue(CIVector(x: centerX, y: centerY), forKey: "inputCenter")
        radialGradient.setValue(primerRadius - 2, forKey: "inputRadius0")
        radialGradient.setValue(primerRadius, forKey: "inputRadius1")
        radialGradient.setValue(CIColor.black, forKey: "inputColor0")
        radialGradient.setValue(CIColor.white, forKey: "inputColor1")

        guard let gradientImage = radialGradient.outputImage?.cropped(to: extent) else { return image }

        let blackBackground = CIImage(color: .black).cropped(to: extent)

        guard let blend = CIFilter(name: "CIBlendWithMask") else { return image }
        blend.setValue(image, forKey: kCIInputImageKey)
        blend.setValue(blackBackground, forKey: kCIInputBackgroundImageKey)
        blend.setValue(gradientImage, forKey: kCIInputMaskImageKey)

        return blend.outputImage ?? image
    }

    private func detectCircle(in image: CGImage) {
        let detectionConfig = ImageProcessor.DetectionConfig(
            expectedBrassRadius: expectedBrassRadius,
            brightnessThreshold: brightnessThreshold
        )

        if let detected = appState.imageProcessor.detectBrassCircle(in: image, config: detectionConfig) {
            circleX = detected.x
            circleY = detected.y
            circleRadius = detected.radius
            hasDetectedCircle = true
        } else {
            circleX = Double(image.width) / 2
            circleY = Double(image.height) / 2
            circleRadius = min(Double(image.width), Double(image.height)) / 4
            hasDetectedCircle = true
        }
    }

    private func applyRecommendedSettings() {
        detectionMode = .manual
        cropPadding = 1
        bgCliff = 0
        processingMode = .color
    }

    private func applySettings() {
        appState.serial.imageProcessingConfig.detectionMode = detectionMode
        appState.serial.imageProcessingConfig.cropPadding = cropPadding
        appState.serial.imageProcessingConfig.bgCliff = bgCliff
        appState.serial.imageProcessingConfig.processingMode = processingMode
        appState.serial.imageProcessingConfig.circleX = circleX
        appState.serial.imageProcessingConfig.circleY = circleY
        appState.serial.imageProcessingConfig.circleRadius = circleRadius
        appState.serial.imageProcessingConfig.brightnessThreshold = brightnessThreshold
        appState.serial.imageProcessingConfig.expectedBrassRadius = expectedBrassRadius
        appState.serial.imageProcessingConfig.primerMaskRadius = primerMaskRadius
        appState.saveImageProcessingConfig()
    }
}
