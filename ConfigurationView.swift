//
//  ConfigurationView.swift
//  AICaseSorter
//

import SwiftUI
import UniformTypeIdentifiers

struct ConfigurationView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedPortId: String = ""
    @State private var selectedCameraId: String = ""
    @State private var showFineTuning = false
    @State private var showAdvancedSerial = false
    @State private var testSlot: Int = 0

    private var statusColor: Color {
        switch appState.serial.connectionState {
        case .connected: return .green
        case .connecting: return .yellow
        case .error: return .red
        case .disconnected: return .gray
        }
    }

    private var statusText: String {
        switch appState.serial.connectionState {
        case .connected: return "Connected"
        case .connecting: return "Connecting..."
        case .error(let msg): return "Error: \(msg)"
        case .disconnected: return "Disconnected"
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                // Hardware Connection
                GroupBox("Hardware Connection") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Picker("Serial Port", selection: $selectedPortId) {
                                Text("Select...").tag("")
                                ForEach(appState.serial.availablePorts) { port in
                                    Text(port.name.isEmpty ? port.path : port.name).tag(port.id)
                                }
                            }
                            .frame(maxWidth: 300)

                            Button(action: { appState.serial.scanForPorts() }) {
                                Image(systemName: "arrow.clockwise")
                            }
                        }

                        HStack {
                            Circle()
                                .fill(statusColor)
                                .frame(width: 10, height: 10)
                            Text(statusText)

                            Spacer()

                            if appState.serial.connectionState.isConnected {
                                Button("Disconnect") { appState.serial.disconnect() }
                            } else {
                                Button("Connect") {
                                    Task {
                                        if let port = appState.serial.availablePorts.first(where: { $0.id == selectedPortId }) {
                                            try? await appState.serial.connect(to: port)
                                        } else {
                                            await appState.serial.connectToFirstAvailable()
                                        }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }

                        if appState.serial.connectionState.isConnected {
                            HStack {
                                Text("Board: \(appState.serial.boardVersion.rawValue)")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding()
                }

                // Camera
                GroupBox("Camera") {
                    VStack(alignment: .leading, spacing: 12) {
                        if appState.camera.isCapturing {
                            if let frame = appState.camera.currentFrame {
                                Image(decorative: frame, scale: 1.0)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxHeight: 200)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            } else {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.black)
                                    .frame(height: 200)
                                    .overlay { ProgressView() }
                            }
                        }

                        HStack {
                            Picker("Camera", selection: $selectedCameraId) {
                                Text("Select...").tag("")
                                ForEach(appState.camera.availableCameras) { cam in
                                    Text(cam.name).tag(cam.id)
                                }
                            }
                            .frame(maxWidth: 300)

                            Button(action: { appState.camera.scanForCameras() }) {
                                Image(systemName: "arrow.clockwise")
                            }
                        }

                        HStack {
                            Label(appState.camera.isCapturing ? "Active" : "Inactive",
                                  systemImage: appState.camera.isCapturing ? "camera.fill" : "camera")

                            Spacer()

                            if appState.camera.isCapturing {
                                Button("Stop") { appState.camera.stopCapture() }
                            } else {
                                Button("Start Preview") {
                                    if let camera = appState.camera.availableCameras.first(where: { $0.id == selectedCameraId }) {
                                        appState.camera.startCapture(with: camera)
                                    } else {
                                        appState.camera.startCapture()
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                    .padding()
                }

                // Image Processing
                GroupBox("Image Processing") {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("Enable Image Processing", isOn: $appState.serial.imageProcessingConfig.enabled)

                        HStack {
                            Text("Rotations:")
                            Stepper("\(appState.serial.imageProcessingConfig.rotations)", value: $appState.serial.imageProcessingConfig.rotations, in: 1...16)
                        }

                        HStack {
                            Text("Camera Light:")
                            Slider(value: Binding(
                                get: { Double(appState.serial.config.ledBrightness) },
                                set: { appState.serial.config.ledBrightness = Int($0) }
                            ), in: 0...255)
                            .onChange(of: appState.serial.config.ledBrightness) { _, newValue in
                                Task { await appState.serial.setLED(newValue) }
                            }
                            Text("\(appState.serial.config.ledBrightness)").frame(width: 40)
                        }

                        Button("Fine Tuning...") {
                            showFineTuning = true
                        }
                    }
                    .padding()
                }

                // Motor Controls
                GroupBox("Motor Controls") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Feed Speed:")
                            Slider(value: Binding(
                                get: { Double(appState.serial.config.feedSpeed) },
                                set: { appState.serial.config.feedSpeed = Int($0) }
                            ), in: 1...100)
                            .onChange(of: appState.serial.config.feedSpeed) { _, newValue in
                                Task { await appState.serial.setFeedSpeed(newValue) }
                            }
                            Text("\(appState.serial.config.feedSpeed)%").frame(width: 45)
                        }

                        HStack {
                            Text("Sort Speed:")
                            Slider(value: Binding(
                                get: { Double(appState.serial.config.sortSpeed) },
                                set: { appState.serial.config.sortSpeed = Int($0) }
                            ), in: 1...100)
                            .onChange(of: appState.serial.config.sortSpeed) { _, newValue in
                                Task { await appState.serial.setSortSpeed(newValue) }
                            }
                            Text("\(appState.serial.config.sortSpeed)%").frame(width: 45)
                        }

                        HStack {
                            Text("Fan Speed:")
                            Slider(value: Binding(
                                get: { Double(appState.serial.config.fanSpeed) },
                                set: { appState.serial.config.fanSpeed = Int($0) }
                            ), in: 0...100)
                            .onChange(of: appState.serial.config.fanSpeed) { _, newValue in
                                Task { await appState.serial.setFan(newValue) }
                            }
                            Text("\(appState.serial.config.fanSpeed)%").frame(width: 45)
                        }

                        Divider()

                        // Test controls
                        HStack(spacing: 16) {
                            Button("Test Feed") {
                                Task { await appState.serial.testFeed() }
                            }
                            .disabled(!appState.serial.connectionState.isConnected)

                            HStack {
                                Text("Test Slot:")
                                Stepper("\(testSlot)", value: $testSlot, in: 0...7)
                                Button("Go") {
                                    Task { await appState.serial.testSorterSlot(testSlot) }
                                }
                                .disabled(!appState.serial.connectionState.isConnected)
                            }
                        }

                        HStack(spacing: 16) {
                            Button("Home Feed") {
                                Task { await appState.serial.homeFeed() }
                            }
                            .disabled(!appState.serial.connectionState.isConnected)

                            Button("Home Sorter") {
                                Task { await appState.serial.homeSorter() }
                            }
                            .disabled(!appState.serial.connectionState.isConnected)
                        }
                    }
                    .padding()
                }

                // Advanced Serial Settings (Collapsible)
                DisclosureGroup("Advanced Serial Settings", isExpanded: $showAdvancedSerial) {
                    VStack(alignment: .leading, spacing: 12) {
                        Group {
                            HStack {
                                Text("Feed Cycle Steps:")
                                Stepper("\(appState.serial.config.feedCycleSteps)", value: $appState.serial.config.feedCycleSteps, in: 1...200)
                            }
                            HStack {
                                Text("Feed Homing Offset:")
                                Stepper("\(appState.serial.config.feedHomingOffset)", value: $appState.serial.config.feedHomingOffset, in: 0...50)
                            }
                            HStack {
                                Text("Slot Step Inc:")
                                Stepper("\(appState.serial.config.slotStepInc)", value: $appState.serial.config.slotStepInc, in: 1...100)
                            }
                            HStack {
                                Text("Sort Homing Offset:")
                                Stepper("\(appState.serial.config.sortHomingOffset)", value: $appState.serial.config.sortHomingOffset, in: 0...50)
                            }
                        }

                        Divider()

                        Group {
                            HStack {
                                Text("Slot Drop Delay (ms):")
                                Stepper("\(appState.serial.config.slotDropDelay)", value: $appState.serial.config.slotDropDelay, in: 0...2000, step: 50)
                            }
                            HStack {
                                Text("Notification Delay (ms):")
                                Stepper("\(appState.serial.config.notificationDelay)", value: $appState.serial.config.notificationDelay, in: 0...500, step: 10)
                            }
                            HStack {
                                Text("Motor Standby (sec):")
                                Stepper("\(appState.serial.config.motorStandby)", value: $appState.serial.config.motorStandby, in: 0...60)
                            }
                            HStack {
                                Text("Slot Count:")
                                Stepper("\(appState.serial.config.slotCount)", value: $appState.serial.config.slotCount, in: 2...8)
                            }
                        }

                        Divider()

                        Toggle("Initialize Settings on Startup", isOn: $appState.serial.config.initializeOnStartup)

                        HStack {
                            Button("Save Settings") {
                                Task { await appState.serial.saveSettings() }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!appState.serial.connectionState.isConnected)
                        }
                    }
                    .padding(.top, 8)
                }
                .padding()
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding()
        }
        .navigationTitle("Configuration")
        .onChange(of: selectedPortId) { _, newValue in
            // Auto-connect when a port is selected
            if !newValue.isEmpty,
               let port = appState.serial.availablePorts.first(where: { $0.id == newValue }) {
                Task {
                    try? await appState.serial.connect(to: port)
                }
            }
        }
        .onChange(of: selectedCameraId) { _, newValue in
            // Auto-start preview when a camera is selected
            if !newValue.isEmpty,
               let camera = appState.camera.availableCameras.first(where: { $0.id == newValue }) {
                appState.camera.startCapture(with: camera)
            }
        }
        .sheet(isPresented: $showFineTuning) {
            FineTuningView()
                .environmentObject(appState)
        }
    }
}

// MARK: - Fine Tuning View

struct FineTuningView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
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
        VStack(spacing: 16) {
            HStack {
                Text("Fine Tuning").font(.headline)
                Spacer()
                Button("Done") { dismiss() }
            }
            .padding(.horizontal)

            HStack(spacing: 16) {
                // Left side - controls
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        // Action buttons - use VStack for better fit
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Button("Capture") {
                                    if let frame = appState.camera.currentFrame {
                                        originalImage = frame
                                        // Only run automatic detection in Automatic mode
                                        // Manual mode keeps the user's saved circle position
                                        if detectionMode == .automatic {
                                            detectCircle(in: frame)
                                        }
                                        // For Manual mode without any prior circle, center on image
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
                                Label("Start camera in Configuration first", systemImage: "exclamationmark.triangle")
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
                            Text("Scan Precision:")
                            Slider(value: Binding(
                                get: { Double(scanPrecision) },
                                set: { scanPrecision = Int($0) }
                            ), in: 1...20, step: 1)
                            .frame(width: 80)
                            Text("\(scanPrecision)").frame(width: 25)
                        }

                        HStack {
                            Text("Scan Sensitivity:")
                            Slider(value: $scanSensitivity, in: 0.1...10.0, step: 0.1)
                                .frame(width: 80)
                            Text(String(format: "%.1f", scanSensitivity)).frame(width: 25)
                        }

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
                                dismiss()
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

                                    // Circle overlay - show in all modes when we have detected a circle
                                    if shouldApplyCircleCrop {
                                        Circle()
                                            .stroke(Color.green, lineWidth: 2)
                                            .frame(width: circleRadius * 2 * scale, height: circleRadius * 2 * scale)
                                            .position(
                                                x: offsetX + circleX * scale,
                                                y: offsetY + circleY * scale
                                            )

                                        // Crosshair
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
                                    // Allow manual adjustment in Manual mode
                                    if showManualControls {
                                        // Convert tap location to image coordinates
                                        let tapX = (location.x - offsetX) / scale
                                        let tapY = (location.y - offsetY) / scale

                                        // Clamp to image bounds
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
        }
        .frame(width: 800, height: 600)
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
            // Re-run detection when threshold changes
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
        print("loadCurrentSettings called")
        detectionMode = appState.serial.imageProcessingConfig.detectionMode
        scanPrecision = appState.serial.imageProcessingConfig.scanPrecision
        scanSensitivity = appState.serial.imageProcessingConfig.scanSensitivity
        cropPadding = appState.serial.imageProcessingConfig.cropPadding
        bgCliff = appState.serial.imageProcessingConfig.bgCliff
        processingMode = appState.serial.imageProcessingConfig.processingMode
        circleX = appState.serial.imageProcessingConfig.circleX
        circleY = appState.serial.imageProcessingConfig.circleY
        circleRadius = appState.serial.imageProcessingConfig.circleRadius
        // Auto-detection settings
        brightnessThreshold = appState.serial.imageProcessingConfig.brightnessThreshold
        expectedBrassRadius = appState.serial.imageProcessingConfig.expectedBrassRadius
        // Primer mask
        primerMaskRadius = appState.serial.imageProcessingConfig.primerMaskRadius
        print("Loaded values: circleX=\(circleX), circleY=\(circleY), radius=\(circleRadius)")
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
            // Only run automatic detection in Automatic mode
            if detectionMode == .automatic {
                detectCircle(in: cgImage)
            }
            // For Manual mode without any prior circle, center on image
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

        // Create CIImage from CGImage
        var ciImage = CIImage(cgImage: original)
        var finalExtent = ciImage.extent

        // Crop to the circle area when we have a detected/set circle
        if shouldApplyCircleCrop {
            // Crop padding controls zoom: positive = zoom out (more context), negative = zoom in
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

        // Apply processing based on mode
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

        // Apply circular mask to black out corners when cropping
        if shouldApplyCircleCrop {
            outputImage = applyCircularMask(to: outputImage)
        }
        
        // Apply primer mask preview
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

        // Create a radial gradient for the circular mask
        // White in center (visible), black at edges (masked out)
        guard let radialGradient = CIFilter(name: "CIRadialGradient") else {
            return image
        }
        radialGradient.setValue(CIVector(x: centerX, y: centerY), forKey: "inputCenter")
        radialGradient.setValue(radius - 1, forKey: "inputRadius0")  // Inner radius (fully white)
        radialGradient.setValue(radius, forKey: "inputRadius1")      // Outer radius (transition to black)
        radialGradient.setValue(CIColor.white, forKey: "inputColor0")
        radialGradient.setValue(CIColor.black, forKey: "inputColor1")

        guard let gradientImage = radialGradient.outputImage?.cropped(to: extent) else {
            return image
        }

        // Create a black background
        let blackBackground = CIImage(color: .black).cropped(to: extent)

        // Blend the image with the black background using the circular mask
        guard let blendFilter = CIFilter(name: "CIBlendWithMask") else {
            return image
        }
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
        
        // Primer mask radius as percentage of image radius
        let primerRadius = imageRadius * Double(primerMaskRadius) / 100.0
        
        // Create radial gradient for primer mask (black center, white outside)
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
            // Fallback to center with reasonable radius
            circleX = Double(image.width) / 2
            circleY = Double(image.height) / 2
            circleRadius = min(Double(image.width), Double(image.height)) / 4
            hasDetectedCircle = true
        }
    }

    private func applyRecommendedSettings() {
        detectionMode = .manual
        scanPrecision = 1
        scanSensitivity = 1.0
        cropPadding = 1
        bgCliff = 0
        processingMode = .color
    }
    
    private func applySettings() {
        print("applySettings called - saving config")
        appState.serial.imageProcessingConfig.detectionMode = detectionMode
        appState.serial.imageProcessingConfig.scanPrecision = scanPrecision
        appState.serial.imageProcessingConfig.scanSensitivity = scanSensitivity
        appState.serial.imageProcessingConfig.cropPadding = cropPadding
        appState.serial.imageProcessingConfig.bgCliff = bgCliff
        appState.serial.imageProcessingConfig.processingMode = processingMode
        appState.serial.imageProcessingConfig.circleX = circleX
        appState.serial.imageProcessingConfig.circleY = circleY
        appState.serial.imageProcessingConfig.circleRadius = circleRadius
        // Auto-detection settings
        appState.serial.imageProcessingConfig.brightnessThreshold = brightnessThreshold
        appState.serial.imageProcessingConfig.expectedBrassRadius = expectedBrassRadius
        // Primer mask
        appState.serial.imageProcessingConfig.primerMaskRadius = primerMaskRadius
        print("Config values set: circleX=\(circleX), circleY=\(circleY), radius=\(circleRadius)")
        // Persist to disk
        appState.saveImageProcessingConfig()
    }
}
