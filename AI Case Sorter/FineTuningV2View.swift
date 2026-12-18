//
//  FineTuningV2View.swift
//  AICaseSorter
//
//  Fine Tuning for pipeline-v2 models: live rim/primer detection, the canonical crop,
//  "what the model sees", per-model render settings, and calibration.
//

import SorterKit
import SwiftUI

struct FineTuningV2View: View {
    @EnvironmentObject var appState: AppState
    @State private var live = true
    @State private var capture: CaseCapture?
    @State private var rendered: CGImage?
    @State private var rotations: [CGImage] = []
    @State private var loop: Task<Void, Never>?
    @State private var showCalibrate = false
    @State private var showAdvanced = false
    @State private var confirmResetCalibration = false

    private var model: HeadstampModel? { appState.selectedModel }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    cameraSection
                    Divider()
                    detectionSection
                    calibrationSection
                    processingSection
                    HStack {
                        Toggle("Live", isOn: $live)
                        Button("Capture") { Task { await analyzeOnce(withRotations: true) } }
                        Button("Feed") {
                            Task {
                                try? await appState.serial.feed()
                                try? await Task.sleep(for: .milliseconds(appState.serial.config.feedSettleDelay + 150))
                                await analyzeOnce(withRotations: true)
                            }
                        }
                        .disabled(!appState.serial.connectionState.isConnected || appState.runEngine.phase.isActive)
                    }
                }
                .padding()
            }
            .frame(width: 320)

            VStack(spacing: 10) {
                Group {
                    if let frame = capture?.frame ?? appState.camera.currentFrame {
                        RawCameraThumbnail(frame: frame,
                                           circle: capture?.location.rim.map(rect),
                                           frameSize: CGSize(width: frame.width, height: frame.height),
                                           primer: capture?.location.primer.map(rect),
                                           color: capture?.verdict == .present ? .green : .red)
                    } else {
                        placeholder("Start the camera in the Camera tab")
                    }
                }
                .frame(maxHeight: 260)

                HStack(spacing: 10) {
                    pane("Raw crop (stored)", capture?.rawCrop)
                    pane("What the model sees", rendered)
                }
                if !rotations.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Training rotations").font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            ForEach(rotations.indices, id: \.self) { i in
                                Image(decorative: rotations[i], scale: 1)
                                    .resizable().aspectRatio(1, contentMode: .fit)
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                        }
                    }
                }
            }
            .padding(.vertical)
            .padding(.trailing)
        }
        .onAppear { startLoop() }
        .onDisappear { loop?.cancel(); loop = nil }
        .onChange(of: live) { _, on in if on { startLoop() } else { loop?.cancel(); loop = nil } }
        .sheet(isPresented: $showCalibrate) {
            CalibrationSheet(isPresented: $showCalibrate).environmentObject(appState)
        }
    }

    // MARK: Sections

    @State private var selectedCameraID = ""

    private var cameraSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Camera").font(.headline)
            HStack {
                Picker("", selection: $selectedCameraID) {
                    Text("Choose…").tag("")
                    ForEach(appState.camera.availableCameras) { cam in Text(cam.name).tag(cam.id) }
                }
                .labelsHidden()
                Button { appState.camera.scanForCameras() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Look for cameras again")
            }
            if !appState.camera.isCapturing {
                Button("Start Camera") {
                    if let cam = appState.camera.availableCameras.first(where: { $0.id == selectedCameraID }) {
                        appState.camera.startCapture(with: cam)
                    } else {
                        appState.camera.startCapture()
                    }
                }
                .buttonStyle(.borderedProminent)
                if let error = appState.camera.lastError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
            }
            BoardSettingSlider(title: "Light", key: .cameraLEDLevel, value: \.ledBrightness, range: 0...255)
                .disabled(!appState.serial.connectionState.isConnected)
            if let clipped = capture?.clippedFraction, clipped > 0.02 {
                Label(String(format: "%.0f%% of the case face is overexposed — lower the light", clipped * 100),
                      systemImage: "sun.max.trianglebadge.exclamationmark")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Text("Exposure").foregroundStyle(.secondary)
                Text(appState.camera.imagingLock)
                Spacer()
                Button("Re-lock") { appState.camera.relockImaging(after: .milliseconds(500)) }
                    .controlSize(.small)
                    .disabled(!appState.camera.isCapturing)
            }
            .font(.callout)
            Text("Keep the light fixed once you start capturing; changing it later means retraining.")
                .font(.caption).foregroundStyle(.secondary)
            if model == nil {
                Text("Choose or create a model in the toolbar to edit its calibration and processing.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { selectedCameraID = appState.camera.rememberedCamera()?.id ?? "" }
        .onChange(of: selectedCameraID) { _, id in
            if !id.isEmpty, let cam = appState.camera.availableCameras.first(where: { $0.id == id }),
               !appState.camera.isActive(id) {
                appState.camera.startCapture(with: cam)
            }
        }
    }

    private var detectionSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Detection").font(.headline)
            if let c = capture {
                let loc = c.location
                HStack {
                    Circle().fill(verdictColor(c.verdict)).frame(width: 10, height: 10)
                    Text(verdictText(c.verdict)).bold()
                    Spacer()
                    Text(String(format: "%.0f%%", loc.confidence * 100)).monospacedDigit()
                }
                if let rim = loc.rim {
                    readout("Rim radius", String(format: "%.1f px", rim.r) + calibratedPercent(rim.r))
                }
                readout("Primer", loc.primerRatio.map { String(format: "%.0f%% of rim", $0 * 100) } ?? "not found (ok if deprimed)")
                readout("Contrast", String(format: "%.0f", loc.contrast))
                readout("Sharpness", String(format: "%.1f", loc.sharpness))
                readout("In frame", String(format: "%.0f%%", loc.frameCoverage * 100))
                readout("Time", String(format: "%.0f ms", loc.milliseconds))
            } else {
                Text("Waiting for a frame…").foregroundStyle(.secondary)
            }
        }
    }

    private var calibrationSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Calibration").font(.headline)
            if let m = model, m.isV2 {
                if let cal = m.calibration {
                    Text(String(format: "Rim %.1f px ±%.1f from %d cases", cal.rimRadius, cal.rimMAD, cal.samples))
                        .font(.callout)
                    if let p = cal.primerRatio {
                        Text(String(format: "Typical primer: %.0f%% of rim", p * 100)).font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Learning from captures: \(m.calibrationSamples.count)/\(Calibrator.samplesNeeded)")
                        .font(.callout).foregroundStyle(.orange)
                }
                HStack {
                    Button("Calibrate…") { showCalibrate = true }
                        .disabled(!appState.serial.connectionState.isConnected || appState.runEngine.phase.isActive)
                    if m.calibration != nil {
                        Button("Reset") { confirmResetCalibration = true }
                            .confirmationDialog("Forget \(m.name)'s calibration?", isPresented: $confirmResetCalibration) {
                                Button("Reset Calibration", role: .destructive) {
                                    var updated = m
                                    updated.calibration = nil
                                    updated.calibrationSamples = []
                                    appState.updateModel(updated)
                                }
                            } message: {
                                Text("It will be learned again from the next 10 captures, or you can run Calibrate.")
                            }
                    }
                }
                Text("Teaches the detector this caliber's case size so it ignores the wrong size and empty pockets more strictly.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(model == nil ? "Choose a model." : "Legacy models aren't calibrated.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var processingSection: some View {
        if let m = model, m.isV2 {
            VStack(alignment: .leading, spacing: 8) {
                Text("Processing").font(.headline)
                Picker("Mode", selection: renderBinding(\.mode)) {
                    ForEach(RenderMode.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Brightness", selection: renderBinding(\.photometric)) {
                    ForEach(PhotometricMode.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Primer mask", selection: renderBinding(\.primerMask)) {
                    ForEach(PrimerMaskStyle.allCases) { Text($0.rawValue).tag($0) }
                }
                if m.render.primerMask == .fixed || m.render.primerMask == .primerOnly {
                    HStack {
                        Slider(value: Binding(get: { Double(m.render.primerPercent) },
                                              set: { v in updateRender { $0.primerPercent = Int(v) } }),
                               in: 30...70, step: 1)
                        Text("\(m.render.primerPercent)%").monospacedDigit().frame(width: 40)
                    }
                }
                DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                    Stepper("Rim mask \(m.render.rimMaskPercent)%", value: renderBinding(\.rimMaskPercent), in: 90...104)
                }
                if m.needsRetrainForRender {
                    HStack {
                        Label("Changed since training — Run keeps the trained settings until you retrain.",
                              systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption).foregroundStyle(.orange)
                        Button("Train") { appState.navigation = .train }.controlSize(.small)
                    }
                }
                Text("Auto masks the detected primer (or the model's usual size) plus 8%, keeping the crimp ring and letters.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else if model != nil {
            Text("This is a legacy model. New models use the new pipeline.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Live analysis

    private func startLoop() {
        loop?.cancel()
        guard live else { return }
        loop = Task {
            var tick = 0
            while !Task.isCancelled {
                await analyzeOnce(withRotations: tick % 6 == 0)
                tick += 1
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func analyzeOnce(withRotations: Bool) async {
        let frames = appState.camera.frames
        let locator = appState.locator(for: model)
        let render = model?.render ?? RenderSettings()
        let calibrated = model?.calibration?.primerRatio
        let result = await Task.detached(priority: .userInitiated) { () -> (CaseCapture, CGImage?, [CGImage])? in
            guard let frame = frames.latestImage() else { return nil }
            let c = CaptureService.analyze(frame, locator: locator)
            guard let raw = c.rawCrop else { return (c, nil, []) }
            func draw(_ deg: Double) -> CGImage? {
                CaseRenderer.shared.render(raw, settings: render, primerRatio: c.location.primerRatio,
                                           calibratedPrimerRatio: calibrated, rotation: deg, faceLuma: c.faceLuma)
            }
            let strip = withRotations ? (0..<MLManager.trainingRotations).compactMap { draw(Double($0) * 360 / Double(MLManager.trainingRotations)) } : []
            return (c, draw(0), strip)
        }.value
        guard let result else { return }
        capture = result.0
        rendered = result.1
        if withRotations || result.1 == nil { rotations = result.2 }
    }

    // MARK: Helpers

    private func renderBinding<T>(_ keyPath: WritableKeyPath<RenderSettings, T>) -> Binding<T> {
        Binding(get: { (model?.render ?? RenderSettings())[keyPath: keyPath] },
                set: { value in updateRender { $0[keyPath: keyPath] = value } })
    }

    private func updateRender(_ change: (inout RenderSettings) -> Void) {
        guard var m = model, m.isV2 else { return }
        change(&m.render)
        appState.updateModel(m)
    }

    private func rect(_ c: SorterKit.Circle) -> CGRect {
        CGRect(x: c.x - c.r, y: c.y - c.r, width: 2 * c.r, height: 2 * c.r)
    }

    private func calibratedPercent(_ r: Double) -> String {
        guard let cal = model?.calibration?.rimRadius, cal > 0 else { return "" }
        return String(format: " (%+.1f%%)", (r / cal - 1) * 100)
    }

    private func verdictText(_ v: CaseLocation.Verdict) -> String {
        switch v {
        case .present: return "Case found"
        case .empty: return "Empty pocket"
        case .ambiguous: return "Unsure"
        case .wrongSize: return "Wrong size for this model"
        }
    }

    private func verdictColor(_ v: CaseLocation.Verdict) -> Color {
        switch v {
        case .present: return .green
        case .empty: return .gray
        case .ambiguous: return .orange
        case .wrongSize: return .red
        }
    }

    private func readout(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.callout)
    }

    private func pane(_ title: String, _ image: CGImage?) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            if let image {
                Image(decorative: image, scale: 1).resizable().aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                placeholder("No case")
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func placeholder(_ text: String) -> some View {
        RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1))
            .aspectRatio(1, contentMode: .fit)
            .overlay(Text(text).font(.caption).foregroundStyle(.secondary))
    }
}

/// Feeds cases one at a time and measures each to learn the model's case size.
struct CalibrationSheet: View {
    @EnvironmentObject var appState: AppState
    @Binding var isPresented: Bool
    @State private var samples: [(sample: CalibrationSample, crop: CGImage?)] = []
    @State private var running = false
    @State private var status = "Load at least 10 cases of this caliber in the hopper. They'll go to the catch-all."
    @State private var task: Task<Void, Never>?

    private var result: CaseCalibration? {
        Calibrator.calibrate(samples.map(\.sample), cameraModel: appState.camera.config.modelID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Calibrate \(appState.selectedModel?.name ?? "")").font(.headline)
            Text(status).font(.callout).foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(samples.indices, id: \.self) { i in
                        VStack(spacing: 2) {
                            if let crop = samples[i].crop {
                                Image(decorative: crop, scale: 1).resizable().frame(width: 64, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                                    .overlay(alignment: .topTrailing) {
                                        Button { samples.remove(at: i) } label: {
                                            Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .black.opacity(0.6))
                                        }
                                        .buttonStyle(.borderless)
                                        .help("Drop this measurement")
                                        .disabled(running)
                                    }
                            }
                            Text(String(format: "%.1f", samples[i].sample.rimRadius)).font(.caption2).monospacedDigit()
                        }
                    }
                }
            }
            .frame(height: 90)
            if let cal = result {
                Text(String(format: "Rim %.1f px ±%.1f (%d cases)", cal.rimRadius, cal.rimMAD, cal.samples)).bold()
            }
            HStack {
                Button(running ? "Stop" : "Start") { running ? stop() : start() }
                    .disabled(!appState.serial.connectionState.isConnected)
                Spacer()
                Button("Cancel") { stop(); isPresented = false }
                Button("Save") {
                    guard var m = appState.selectedModel, let cal = result else { return }
                    m.calibration = cal
                    m.calibrationSamples = []
                    appState.updateModel(m)
                    isPresented = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(result == nil || running)
            }
        }
        .padding()
        .frame(width: 520)
        .onDisappear { stop() }
    }

    private func start() {
        running = true
        let locator = CaseLocator()   // wide search: we're learning the size
        task = Task {
            var feeds = 0
            while samples.count < Calibrator.samplesNeeded && feeds < 25 && !Task.isCancelled {
                status = "Feeding… \(samples.count)/\(Calibrator.samplesNeeded) measured"
                do {
                    try await appState.serial.feed()
                    feeds += 1
                    let settle = Duration.milliseconds(appState.serial.config.feedSettleDelay)
                    let c = try await CaptureService.capture(from: appState.camera.frames, after: .now + settle, locator: locator)
                    if c.verdict == .present, let rim = c.location.rim {
                        samples.append((CalibrationSample(rimRadius: rim.r, primerRatio: c.location.primerRatio,
                                                          contrast: c.location.contrast), c.rawCrop))
                    }
                } catch {
                    status = error.localizedDescription
                    break
                }
            }
            running = false
            status = samples.count >= 5 ? "Done. Use ✕ to drop an odd measurement, then Save."
                                        : "Only \(samples.count) cases measured — add more cases and Start again."
        }
    }

    private func stop() {
        task?.cancel()
        task = nil
        running = false
    }
}
