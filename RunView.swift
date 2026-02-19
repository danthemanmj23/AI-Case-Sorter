//
//  RunView.swift
//  AICaseSorter
//

import SwiftUI

struct RunView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedModel: HeadstampModel?
    @State private var isSorting = false
    @State private var lastPrediction: (String, Double)?
    @State private var sortedCounts: [String: Int] = [:]
    @State private var slotCounts: [Int: Int] = [:]
    @State private var totalRunCount = 0
    @State private var runConfig = RunConfig()

    var body: some View {
        HStack(spacing: 0) {
            // Left side - Slot Assignment
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(0..<appState.serial.config.slotCount, id: \.self) { slot in
                        SlotRow(
                            slot: slot,
                            selectedModel: selectedModel,
                            slotBinding: slotBinding(for: slot),
                            count: slotCounts[slot] ?? 0
                        )
                    }
                }
                .padding()
            }
            .frame(width: 300)

            Divider()

            // Right side - Controls and Preview
            ScrollView {
                VStack(spacing: 16) {
                    // Controls Row
                    HStack(spacing: 12) {
                        Toggle("Auto Select Trays", isOn: $runConfig.autoSelectTrays)
                            .toggleStyle(.checkbox)

                        Spacer()

                        Button(isSorting ? "Stop" : "Start") {
                            if isSorting {
                                isSorting = false
                            } else {
                                startSorting()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(isSorting ? .red : .green)
                        .disabled(!canSort)

                        Button("Clear Slots") { clearSlots() }
                        Button("Reset Counters") { resetCounters() }
                        Button("Feed") {
                            Task { await appState.serial.feedNext() }
                        }
                        .disabled(!appState.serial.connectionState.isConnected)
                    }

                    // Settings Row
                    HStack(spacing: 20) {
                        HStack {
                            Text("Speed:")
                            Slider(value: Binding(
                                get: { Double(runConfig.speed) },
                                set: { runConfig.speed = Int($0) }
                            ), in: 1...100)
                            .frame(width: 100)
                        }

                        Toggle("Package Mode", isOn: $runConfig.packageMode)
                            .toggleStyle(.checkbox)

                        HStack {
                            Text("Confidence Floor:")
                            Stepper("\(runConfig.confidenceFloor)%", value: $runConfig.confidenceFloor, in: 10...95, step: 5)
                        }

                        Spacer()

                        VStack(alignment: .trailing) {
                            Text("Total Run Count").font(.caption).foregroundStyle(.secondary)
                            Text("\(totalRunCount)").font(.title).bold()
                        }
                    }

                    // Run Mode and Processing Settings
                    HStack(spacing: 20) {
                        Picker("Run Mode", selection: $runConfig.runMode) {
                            ForEach(RunMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .frame(maxWidth: 280)

                        HStack {
                            Text("Sample Rotations:")
                            Stepper("\(runConfig.sampleRotations)", value: $runConfig.sampleRotations, in: 1...8)
                        }

                        Picker("Mode", selection: $runConfig.processingMode) {
                            ForEach(RunProcessingMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .frame(width: 100)

                        Button("Recommended") {
                            runConfig.confidenceFloor = 40
                            runConfig.runMode = .popularHighestAverage
                            runConfig.sampleRotations = 3
                            runConfig.processingMode = .serial
                        }
                        .font(.caption)

                        Spacer()
                    }

                    Divider()

                    // Current Prediction Display
                    HStack(spacing: 40) {
                        VStack(alignment: .leading) {
                            Text("Headstamp:").font(.caption).foregroundStyle(.secondary)
                            if let (classification, _) = lastPrediction {
                                Text(classification).font(.title).bold()
                            } else {
                                Text("Unknown Case").font(.title).foregroundStyle(.secondary)
                            }
                        }

                        VStack(alignment: .leading) {
                            Text("Confidence:").font(.caption).foregroundStyle(.secondary)
                            if let (_, confidence) = lastPrediction {
                                Text("\(Int(confidence * 100))")
                                    .font(.title)
                                    .bold()
                                    .foregroundStyle(confidence >= Double(runConfig.confidenceFloor) / 100 ? .green : .orange)
                            } else {
                                Text("0").font(.title).foregroundStyle(.secondary)
                            }
                        }

                        Spacer()
                    }

                    // Image Preview
                    if let frame = appState.camera.currentFrame {
                        Image(decorative: frame, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxHeight: 300)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.gray.opacity(0.2))
                            .frame(height: 300)
                            .overlay {
                                ContentUnavailableView("Camera Inactive", systemImage: "camera",
                                    description: Text("Start camera in Configuration"))
                            }
                    }

                    // Model Selection
                    HStack {
                        Text("Model:")
                        Picker("", selection: $selectedModel) {
                            Text("Choose...").tag(nil as HeadstampModel?)
                            ForEach(trainedModels) { m in
                                Text(m.name).tag(m as HeadstampModel?)
                            }
                        }
                        .frame(maxWidth: 250)
                        .onChange(of: selectedModel) { _, newModel in
                            if let m = newModel, let path = m.trainedModelPath {
                                try? appState.ml.loadModel(from: URL(fileURLWithPath: path))
                            }
                        }
                        Spacer()
                    }
                }
                .padding()
            }
        }
        .navigationTitle("Run")
        .onDisappear { isSorting = false }
    }

    private var trainedModels: [HeadstampModel] {
        appState.models.filter { $0.isTrained }
    }

    private var canSort: Bool {
        selectedModel != nil &&
        appState.ml.isModelLoaded &&
        appState.serial.connectionState.isConnected &&
        appState.camera.isCapturing
    }

    private func slotBinding(for slot: Int) -> Binding<UUID?> {
        Binding(
            get: { selectedModel?.headstamps.first { $0.slotAssignment == slot }?.id },
            set: { newId in
                guard var model = selectedModel else { return }
                // Clear existing assignment for this slot
                for i in 0..<model.headstamps.count {
                    if model.headstamps[i].slotAssignment == slot {
                        model.headstamps[i].slotAssignment = nil
                    }
                }
                // Set new assignment
                if let id = newId, let idx = model.headstamps.firstIndex(where: { $0.id == id }) {
                    model.headstamps[idx].slotAssignment = slot
                }
                appState.updateModel(model)
                selectedModel = model
            }
        )
    }

    private func clearSlots() {
        guard var model = selectedModel else { return }
        for i in 0..<model.headstamps.count {
            model.headstamps[i].slotAssignment = nil
        }
        appState.updateModel(model)
        selectedModel = model
    }

    private func startSorting() {
        isSorting = true
        Task {
            while isSorting {
                await sortOne()
                let delay = 100 - runConfig.speed + 10 // Faster speed = less delay
                try? await Task.sleep(for: .milliseconds(delay))
            }
        }
    }

    private func sortOne() async {
        guard let frame = appState.camera.currentFrame else { return }

        // Detect brass position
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

        // Build processing config matching how training images were processed
        var processingConfig = ImageProcessor.ProcessingConfig()
        processingConfig.circleX = circleX
        processingConfig.circleY = circleY
        processingConfig.circleRadius = circleRadius
        processingConfig.cropPadding = appState.serial.imageProcessingConfig.cropPadding
        processingConfig.processingMode = appState.serial.imageProcessingConfig.processingMode
        processingConfig.primerMaskRadius = appState.serial.imageProcessingConfig.primerMaskRadius

        if let model = selectedModel {
            processingConfig.blurSize = model.blurSize
            processingConfig.blurAmount = model.blurAmount
            processingConfig.threshold = model.threshold
            processingConfig.primerMaskMode = model.primerMaskMode
        }

        // Process image the same way as training
        let imageForPrediction = appState.imageProcessor.process(image: frame, config: processingConfig) ?? frame

        do {
            let result = try await appState.ml.predict(image: imageForPrediction)
            lastPrediction = (result.classification, result.confidence)

            let confidenceThreshold = Double(runConfig.confidenceFloor) / 100.0
            let slot: Int
            if result.confidence >= confidenceThreshold,
               let s = selectedModel?.headstamps.first(where: { $0.name == result.classification })?.slotAssignment {
                slot = s
            } else {
                slot = 0  // Catch-all
            }

            await appState.serial.sortTo(slot)
            sortedCounts[result.classification, default: 0] += 1
            slotCounts[slot, default: 0] += 1
            totalRunCount += 1
            await appState.serial.feedNext()
        } catch {
            appState.showError(error.localizedDescription)
        }
    }

    private func resetCounters() {
        sortedCounts = [:]
        slotCounts = [:]
        totalRunCount = 0
    }
}

// MARK: - Slot Row

struct SlotRow: View {
    let slot: Int
    let selectedModel: HeadstampModel?
    @Binding var slotBinding: UUID?
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(slot == 0 ? "Slot #0" : "Slot #\(slot)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if count > 0 {
                    Text("\(count)")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.secondary.opacity(0.2), in: Capsule())
                }
            }

            Picker("", selection: $slotBinding) {
                Text(slot == 0 ? "Catch-All" : "—").tag(nil as UUID?)
                if let model = selectedModel {
                    ForEach(model.headstamps) { hs in
                        Text(hs.name).tag(hs.id as UUID?)
                    }
                }
            }
            .labelsHidden()
        }
        .padding(8)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
    }
}
