//
//  RunView.swift
//  AICaseSorter
//

import SwiftUI

struct RunView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedModel: HeadstampModel?
    @State private var confidenceFloor: Double = 0.7
    @State private var isSorting = false
    @State private var lastPrediction: (String, Double)?
    @State private var sortedCounts: [String: Int] = [:]
    @State private var slotCounts: [Int: Int] = [:]

    var body: some View {
        HSplitView {
            // Camera + Prediction
            VStack(spacing: 0) {
                if let frame = appState.camera.currentFrame {
                    Image(decorative: frame, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("Camera Inactive", systemImage: "camera")
                }

                // Prediction display
                VStack(spacing: 8) {
                    if let (classification, confidence) = lastPrediction {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(classification).font(.title).bold()
                                HStack {
                                    Text("Confidence:")
                                    Text("\(confidence * 100, specifier: "%.1f")%")
                                        .foregroundStyle(confidence >= confidenceFloor ? .green : .orange)
                                }
                            }
                            Spacer()
                            if let slot = slotFor(classification) {
                                VStack {
                                    Text("Slot").font(.caption)
                                    Text("\(slot)").font(.largeTitle).bold().foregroundStyle(.green)
                                }
                                .padding()
                                .background(.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    } else {
                        Text("Waiting...").foregroundStyle(.secondary)
                    }
                }
                .padding()
                .background(.ultraThinMaterial)
            }
            .background(Color.black)
            .frame(minWidth: 400)

            // Controls
            ScrollView {
                VStack(spacing: 20) {
                    // Model
                    GroupBox("Model") {
                        Picker("Select", selection: $selectedModel) {
                            Text("Choose...").tag(nil as HeadstampModel?)
                            ForEach(trainedModels) { m in
                                Text(m.name).tag(m as HeadstampModel?)
                            }
                        }
                        .padding()
                        .onChange(of: selectedModel) { _, newModel in
                            if let m = newModel, let path = m.trainedModelPath {
                                try? appState.ml.loadModel(from: URL(fileURLWithPath: path))
                            }
                        }
                    }

                    // Slot Assignment
                    GroupBox("Slots") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Slot 0 = Reject").font(.caption).foregroundStyle(.secondary)
                            ForEach(1..<8) { slot in
                                HStack {
                                    Text("Slot \(slot):").frame(width: 60)
                                    Picker("", selection: slotBinding(for: slot)) {
                                        Text("—").tag(nil as UUID?)
                                        if let m = selectedModel {
                                            ForEach(m.headstamps) { hs in
                                                Text(hs.name).tag(hs.id as UUID?)
                                            }
                                        }
                                    }
                                    .labelsHidden()
                                }
                            }
                        }
                        .padding()
                    }

                    // Settings
                    GroupBox("Settings") {
                        VStack {
                            HStack {
                                Text("Confidence:")
                                Slider(value: $confidenceFloor, in: 0.3...0.95, step: 0.05)
                                Text("\(Int(confidenceFloor * 100))%").frame(width: 40)
                            }
                        }
                        .padding()
                    }

                    // Counters
                    GroupBox("Counters") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Total:")
                                Spacer()
                                Text("\(totalSorted)").bold()
                            }
                            Divider()
                            ForEach(sortedCounts.sorted(by: { $0.key < $1.key }), id: \.key) { name, count in
                                HStack {
                                    Text(name)
                                    Spacer()
                                    Text("\(count)")
                                }
                                .font(.caption)
                            }
                            Button("Reset") { resetCounters() }
                                .font(.caption)
                        }
                        .padding()
                    }

                    // Control Buttons
                    VStack(spacing: 12) {
                        if isSorting {
                            Button {
                                isSorting = false
                            } label: {
                                Label("Stop", systemImage: "stop.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)
                        } else {
                            Button {
                                startSorting()
                            } label: {
                                Label("Start Sorting", systemImage: "play.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!canSort)
                        }

                        HStack {
                            Button("Feed") {
                                Task { await appState.serial.feedNext() }
                            }
                            Button("Sort One") {
                                Task { await sortOne() }
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding()
            }
            .frame(width: 320)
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

    private var totalSorted: Int {
        sortedCounts.values.reduce(0, +)
    }

    private func slotFor(_ name: String) -> Int? {
        selectedModel?.headstamps.first { $0.name == name }?.slotAssignment
    }

    private func slotBinding(for slot: Int) -> Binding<UUID?> {
        Binding(
            get: { selectedModel?.headstamps.first { $0.slotAssignment == slot }?.id },
            set: { newId in
                guard var model = selectedModel else { return }
                for i in 0..<model.headstamps.count {
                    if model.headstamps[i].slotAssignment == slot {
                        model.headstamps[i].slotAssignment = nil
                    }
                }
                if let id = newId, let idx = model.headstamps.firstIndex(where: { $0.id == id }) {
                    model.headstamps[idx].slotAssignment = slot
                }
                appState.updateModel(model)
                selectedModel = model
            }
        )
    }

    private func startSorting() {
        isSorting = true
        Task {
            while isSorting {
                await sortOne()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func sortOne() async {
        guard let frame = appState.camera.currentFrame else { return }

        do {
            let result = try await appState.ml.predict(image: frame)
            lastPrediction = (result.classification, result.confidence)

            let slot: Int
            if result.confidence >= confidenceFloor, let s = slotFor(result.classification) {
                slot = s
            } else {
                slot = 0
            }

            await appState.serial.sortTo(slot)
            sortedCounts[result.classification, default: 0] += 1
            slotCounts[slot, default: 0] += 1
            await appState.serial.feedNext()
        } catch {
            appState.showError(error.localizedDescription)
        }
    }

    private func resetCounters() {
        sortedCounts = [:]
        slotCounts = [:]
    }
}
