//
//  SorterVisualizationView.swift
//  AICaseSorter
//

import SwiftUI

struct SorterVisualizationView: View {
    @EnvironmentObject var appState: AppState
    @State private var isSorting = false
    @State private var lastPrediction: (String, Double)?
    @State private var sortedCounts: [String: Int] = [:]
    @State private var slotCounts: [Int: Int] = [:]
    @State private var totalRunCount = 0
    @State private var unclassifiedCount = 0
    @State private var runConfig = RunConfig()
    @State private var showCameraPreview = false
    @State private var targetSlot = 0

    private var trainedModels: [HeadstampModel] {
        appState.models.filter { $0.isTrained }
    }

    private var canSort: Bool {
        appState.selectedModel != nil &&
        appState.ml.isModelLoaded &&
        appState.serial.connectionState.isConnected &&
        appState.camera.isCapturing
    }

    private var slotLabels: [Int: String] {
        guard let model = appState.selectedModel else { return [:] }
        var labels: [Int: String] = [:]
        for hs in model.headstamps {
            if let slot = hs.slotAssignment {
                labels[slot] = hs.name
            }
        }
        return labels
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top bar: model picker + prediction display + camera toggle
            HStack(spacing: 16) {
                // Model picker
                HStack(spacing: 8) {
                    Text("Model:")
                        .foregroundStyle(.secondary)
                    Picker("", selection: $appState.selectedModel) {
                        Text("Choose...").tag(nil as HeadstampModel?)
                        ForEach(trainedModels) { m in
                            Text(m.name).tag(m as HeadstampModel?)
                        }
                    }
                    .frame(maxWidth: 200)
                    .labelsHidden()
                }

                Spacer()

                // Prediction display
                if let (classification, confidence) = lastPrediction {
                    HStack(spacing: 8) {
                        Text(classification)
                            .font(.headline)
                            .bold()

                        Text("\(Int(confidence * 100))%")
                            .font(.headline)
                            .bold()
                            .foregroundStyle(confidence >= Double(runConfig.confidenceFloor) / 100 ? .green : .orange)

                        // Confidence bar
                        RoundedRectangle(cornerRadius: 2)
                            .fill(confidence >= Double(runConfig.confidenceFloor) / 100 ? Color.green : Color.orange)
                            .frame(width: 60 * confidence, height: 8)
                            .background(
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color.secondary.opacity(0.2))
                                    .frame(width: 60, height: 8),
                                alignment: .leading
                            )
                    }
                }

                if appState.serial.waitingForBrass {
                    Label("Waiting", systemImage: "hourglass")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                // Camera toggle
                Button {
                    showCameraPreview.toggle()
                } label: {
                    Image(systemName: showCameraPreview ? "camera.fill" : "camera")
                }
                .help("Toggle camera preview in wheel center")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)

            Divider()

            // Center: Sorter wheel visualization
            SorterWheelView(
                slotCount: appState.serial.config.slotCount,
                targetSlot: targetSlot,
                slotCounts: slotCounts,
                slotLabels: slotLabels,
                showCameraPreview: showCameraPreview
            )
            .padding(24)

            Divider()

            // Bottom bar: controls
            HStack(spacing: 20) {
                // Start/Stop
                Button {
                    if isSorting {
                        isSorting = false
                    } else {
                        startSorting()
                    }
                } label: {
                    Label(isSorting ? "Stop" : "Start",
                          systemImage: isSorting ? "stop.fill" : "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(isSorting ? .red : .green)
                .disabled(!canSort)
                .controlSize(.large)

                Divider()
                    .frame(height: 20)

                // Speed
                HStack(spacing: 6) {
                    Text("Speed:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(value: Binding(
                        get: { Double(runConfig.speed) },
                        set: { runConfig.speed = Int($0) }
                    ), in: 1...100)
                    .frame(width: 100)
                }

                // Confidence floor
                HStack(spacing: 6) {
                    Text("Conf:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Stepper("\(runConfig.confidenceFloor)%", value: $runConfig.confidenceFloor, in: 10...95, step: 5)
                }

                Spacer()

                // Utility buttons
                HStack(spacing: 8) {
                    Button("Clear Slots") { clearSlots() }
                        .font(.caption)
                    Button("Reset") { resetCounters() }
                        .font(.caption)
                    Button("Feed") {
                        Task { await appState.serial.feedNext() }
                    }
                    .font(.caption)
                    .disabled(!appState.serial.connectionState.isConnected)
                }

                Divider()
                    .frame(height: 20)

                // Total count
                VStack(alignment: .trailing, spacing: 1) {
                    Text("Total")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("\(totalRunCount)")
                        .font(.title2)
                        .bold()
                        .monospacedDigit()
                }

                if unclassifiedCount > 0 {
                    Divider()
                        .frame(height: 20)

                    VStack(alignment: .trailing, spacing: 1) {
                        Text("Unclassified")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                        Text("\(unclassifiedCount)")
                            .font(.title2)
                            .bold()
                            .monospacedDigit()
                            .foregroundStyle(.orange)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .onDisappear { isSorting = false }
        .onAppear {
            if let m = appState.selectedModel, let path = m.trainedModelPath, !appState.ml.isModelLoaded {
                try? appState.ml.loadModel(from: URL(fileURLWithPath: path))
            }
        }
        .onChange(of: appState.selectedModel) { _, newModel in
            if let m = newModel, let path = m.trainedModelPath {
                try? appState.ml.loadModel(from: URL(fileURLWithPath: path))
            }
            sortedCounts = [:]
            slotCounts = [:]
            totalRunCount = 0
            unclassifiedCount = 0
        }
    }

    // MARK: - Sorting Logic

    private func clearSlots() {
        guard var model = appState.selectedModel else { return }
        for i in 0..<model.headstamps.count {
            model.headstamps[i].slotAssignment = nil
        }
        appState.updateModel(model)
        appState.selectedModel = model
    }

    private func startSorting() {
        isSorting = true
        Task {
            while isSorting {
                await sortOne()
            }
        }
    }

    private func sortOne() async {
        guard let frame = appState.camera.currentFrame else { return }

        var circleX = appState.serial.imageProcessingConfig.circleX
        var circleY = appState.serial.imageProcessingConfig.circleY
        var circleRadius = appState.serial.imageProcessingConfig.circleRadius

        if appState.serial.imageProcessingConfig.detectionMode == .automatic {
            let detectionConfig = ImageProcessor.DetectionConfig.from(
                imageConfig: appState.serial.imageProcessingConfig
            )
            if let detected = appState.imageProcessor.detectBrassCircle(in: frame, config: detectionConfig) {
                circleX = detected.x
                circleY = detected.y
                circleRadius = detected.radius
            }
        }

        var processingConfig = ImageProcessor.ProcessingConfig()
        processingConfig.circleX = circleX
        processingConfig.circleY = circleY
        processingConfig.circleRadius = circleRadius
        processingConfig.cropPadding = appState.serial.imageProcessingConfig.cropPadding
        processingConfig.processingMode = appState.serial.imageProcessingConfig.processingMode
        processingConfig.primerMaskRadius = appState.serial.imageProcessingConfig.primerMaskRadius

        if let model = appState.selectedModel {
            processingConfig.blurSize = model.blurSize
            processingConfig.blurAmount = model.blurAmount
            processingConfig.threshold = model.threshold
            processingConfig.primerMaskMode = model.primerMaskMode
        }

        let imageForPrediction = appState.imageProcessor.process(image: frame, config: processingConfig) ?? frame

        do {
            let result = try await appState.ml.predict(image: imageForPrediction)
            lastPrediction = (result.classification, result.confidence)

            let confidenceThreshold = Double(runConfig.confidenceFloor) / 100.0
            let slot: Int
            if result.confidence >= confidenceThreshold,
               let s = appState.selectedModel?.headstamps.first(where: { $0.name == result.classification })?.slotAssignment {
                slot = s
            } else {
                slot = 0
                // Save for later review
                if let model = appState.selectedModel {
                    _ = appState.storage.saveUnclassifiedImage(
                        imageForPrediction,
                        prediction: result.classification,
                        confidence: result.confidence,
                        in: model
                    )
                    unclassifiedCount += 1
                }
            }

            targetSlot = slot
            sortedCounts[result.classification, default: 0] += 1
            slotCounts[slot, default: 0] += 1
            totalRunCount += 1

            try await appState.serial.feedAndSort(slot: slot)

            let settleMs = appState.serial.config.feedSettleDelay
            try? await Task.sleep(for: .milliseconds(settleMs))
        } catch {
            appState.showError(error.localizedDescription)
        }
    }

    private func resetCounters() {
        sortedCounts = [:]
        slotCounts = [:]
        totalRunCount = 0
        unclassifiedCount = 0
    }
}
