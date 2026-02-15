//
//  TrainView.swift
//  AICaseSorter
//

import SwiftUI

struct TrainView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedModel: HeadstampModel?
    @State private var selectedHeadstamp: Headstamp?
    @State private var capturedCount = 0
    @State private var showNewHeadstamp = false
    @State private var newHeadstampName = ""
    @State private var showTraining = false
    @State private var trainConfig = TrainConfig()
    @State private var lastPrediction: (String, Double)?
    @State private var processedImage: CGImage?
    @State private var feedBatchCount = 10

    var body: some View {
        HStack(spacing: 0) {
            // Left side - Image Previews
            VStack(spacing: 0) {
                // Raw Camera Preview
                VStack {
                    Text("Raw").font(.caption).foregroundStyle(.secondary)
                    if let frame = appState.camera.currentFrame {
                        Image(decorative: frame, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .overlay {
                                Circle()
                                    .stroke(Color.green, lineWidth: 2)
                                    .frame(width: 150, height: 150)
                            }
                    } else {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.gray.opacity(0.2))
                            .overlay {
                                Text("Camera Inactive")
                                    .foregroundStyle(.secondary)
                            }
                    }
                }
                .frame(maxHeight: .infinity)
                .background(Color.black)

                Divider()

                // Processed Image Preview
                VStack {
                    Text("Processed").font(.caption).foregroundStyle(.secondary)
                    if let img = processedImage {
                        Image(decorative: img, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.gray.opacity(0.2))
                            .overlay {
                                Text("No processed image")
                                    .foregroundStyle(.secondary)
                            }
                    }
                }
                .frame(maxHeight: .infinity)
                .background(Color.black)
            }
            .frame(minWidth: 300)

            Divider()

            // Right side - Controls
            ScrollView {
                VStack(spacing: 16) {
                    // Model Selection
                    GroupBox("Model") {
                        VStack(alignment: .leading, spacing: 8) {
                            Picker("Select", selection: $selectedModel) {
                                Text("Choose...").tag(nil as HeadstampModel?)
                                ForEach(appState.models) { m in
                                    Text(m.name).tag(m as HeadstampModel?)
                                }
                            }
                            if let m = selectedModel {
                                Text("\(m.headstamps.count) headstamps, \(m.totalImageCount) images")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(8)
                    }

                    // Classification Selection
                    GroupBox("Classification") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Picker("Headstamp", selection: $selectedHeadstamp) {
                                    Text("Select...").tag(nil as Headstamp?)
                                    if let m = selectedModel {
                                        ForEach(m.headstamps) { hs in
                                            Text("\(hs.name) (\(hs.imageCount))").tag(hs as Headstamp?)
                                        }
                                    }
                                }
                                Button(action: { showNewHeadstamp = true }) {
                                    Image(systemName: "plus")
                                }
                                .disabled(selectedModel == nil)
                            }
                        }
                        .padding(8)
                    }

                    // Prediction Display
                    GroupBox("Prediction") {
                        HStack(spacing: 20) {
                            VStack(alignment: .leading) {
                                Text("Classification:").font(.caption).foregroundStyle(.secondary)
                                if let (classification, _) = lastPrediction {
                                    Text(classification).font(.headline).bold()
                                } else {
                                    Text("—").font(.headline).foregroundStyle(.secondary)
                                }
                            }

                            VStack(alignment: .leading) {
                                Text("Confidence:").font(.caption).foregroundStyle(.secondary)
                                if let (_, confidence) = lastPrediction {
                                    Text("\(Int(confidence * 100))%")
                                        .font(.headline)
                                        .bold()
                                        .foregroundStyle(confidence >= 0.7 ? .green : .orange)
                                } else {
                                    Text("—").font(.headline).foregroundStyle(.secondary)
                                }
                            }

                            Spacer()

                            Button("Predict") {
                                runPrediction()
                            }
                            .disabled(!canPredict)
                        }
                        .padding(8)
                    }

                    // Capture Controls
                    GroupBox("Capture") {
                        VStack(spacing: 12) {
                            HStack(spacing: 12) {
                                Button {
                                    Task { await appState.serial.feedNext() }
                                } label: {
                                    VStack {
                                        Image(systemName: "arrow.right.circle.fill").font(.title2)
                                        Text("Feed")
                                    }
                                    .frame(width: 60)
                                }
                                .buttonStyle(.bordered)
                                .disabled(!appState.serial.connectionState.isConnected)

                                Button {
                                    captureImage()
                                } label: {
                                    VStack {
                                        Image(systemName: "camera.circle.fill").font(.title2)
                                        Text("Capture")
                                    }
                                    .frame(width: 60)
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(!canCapture)

                                Button {
                                    saveImage()
                                } label: {
                                    VStack {
                                        Image(systemName: "square.and.arrow.down.fill").font(.title2)
                                        Text("Save")
                                    }
                                    .frame(width: 60)
                                }
                                .buttonStyle(.bordered)
                                .disabled(processedImage == nil || selectedHeadstamp == nil)
                            }

                            Divider()

                            HStack {
                                Text("Feed Batch:")
                                Stepper("\(feedBatchCount)", value: $feedBatchCount, in: 1...100)
                                Button("Go") {
                                    feedBatch()
                                }
                                .disabled(!appState.serial.connectionState.isConnected)
                            }

                            Text("Session: \(capturedCount) captured")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(8)
                    }

                    // Training Options
                    GroupBox("Options") {
                        VStack(alignment: .leading, spacing: 8) {
                            Picker("Button Mode", selection: $trainConfig.buttonMode) {
                                ForEach(ButtonMode.allCases) { mode in
                                    Text(mode.rawValue).tag(mode)
                                }
                            }

                            Toggle("Sort While Training", isOn: $trainConfig.sortWhileTraining)
                                .toggleStyle(.checkbox)

                            Toggle("Skip Prediction", isOn: $trainConfig.skipPrediction)
                                .toggleStyle(.checkbox)

                            Toggle("Add Images on Click", isOn: $trainConfig.addImagesOnClick)
                                .toggleStyle(.checkbox)
                        }
                        .padding(8)
                    }

                    // Headstamp Counts Table
                    if let model = selectedModel, !model.headstamps.isEmpty {
                        GroupBox("Image Counts") {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(model.headstamps.sorted(by: { $0.imageCount > $1.imageCount })) { hs in
                                    HStack {
                                        Text(hs.name)
                                            .fontWeight(selectedHeadstamp?.id == hs.id ? .bold : .regular)
                                        Spacer()
                                        Text("\(hs.imageCount)")
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 2)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        selectedHeadstamp = hs
                                    }
                                }
                            }
                            .padding(8)
                        }
                    }

                    // Training
                    GroupBox("Training") {
                        VStack(spacing: 8) {
                            Button {
                                showTraining = true
                                trainModel()
                            } label: {
                                Label("Train Model", systemImage: "brain")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(selectedModel == nil || (selectedModel?.totalImageCount ?? 0) < 10)

                            if let m = selectedModel {
                                if m.totalImageCount < 10 {
                                    Text("Need at least 10 images")
                                        .font(.caption).foregroundStyle(.orange)
                                } else if m.isTrained {
                                    Text("Last trained: \(m.lastTrainedDate?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown")")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(8)
                    }
                }
                .padding()
            }
            .frame(width: 320)
        }
        .navigationTitle("Train")
        .sheet(isPresented: $showNewHeadstamp) {
            VStack(spacing: 20) {
                Text("New Headstamp").font(.headline)
                TextField("Name", text: $newHeadstampName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                HStack {
                    Button("Cancel") { showNewHeadstamp = false; newHeadstampName = "" }
                    Button("Add") { addHeadstamp() }
                        .buttonStyle(.borderedProminent)
                        .disabled(newHeadstampName.isEmpty)
                }
            }
            .padding()
        }
        .sheet(isPresented: $showTraining) {
            VStack(spacing: 20) {
                Text("Training").font(.headline)
                ProgressView(value: appState.ml.trainingProgress)
                    .frame(width: 250)
                Text(appState.ml.trainingStatus)
                    .foregroundStyle(.secondary)
                if !appState.ml.isTraining {
                    Button("Done") { showTraining = false }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding()
            .frame(width: 350, height: 180)
        }
        .onChange(of: selectedModel) { _, newModel in
            if let m = newModel, let path = m.trainedModelPath {
                try? appState.ml.loadModel(from: URL(fileURLWithPath: path))
            }
            selectedHeadstamp = nil
        }
    }

    private var canCapture: Bool {
        selectedModel != nil && appState.camera.currentFrame != nil
    }

    private var canPredict: Bool {
        appState.ml.isModelLoaded && appState.camera.currentFrame != nil
    }

    private func captureImage() {
        guard let frame = appState.camera.currentFrame else { return }
        // TODO: Apply image processing based on model settings
        processedImage = frame

        if trainConfig.addImagesOnClick && selectedHeadstamp != nil {
            saveImage()
        }

        if !trainConfig.skipPrediction {
            runPrediction()
        }
    }

    private func saveImage() {
        guard var model = selectedModel,
              var headstamp = selectedHeadstamp,
              let image = processedImage ?? appState.camera.currentFrame else { return }

        if appState.storage.saveImage(image, for: headstamp, in: model) != nil {
            headstamp.incrementImageCount()
            if let idx = model.headstamps.firstIndex(where: { $0.id == headstamp.id }) {
                model.headstamps[idx] = headstamp
                appState.updateModel(model)
                selectedModel = model
                selectedHeadstamp = headstamp
            }
            capturedCount += 1
        }

        // Handle button modes
        if trainConfig.buttonMode == .addFeed || trainConfig.buttonMode == .saveAddFeed {
            Task { await appState.serial.feedNext() }
        }
    }

    private func runPrediction() {
        guard let frame = processedImage ?? appState.camera.currentFrame else { return }

        Task {
            do {
                let result = try await appState.ml.predict(image: frame)
                lastPrediction = (result.classification, result.confidence)

                // Auto-select headstamp based on prediction
                if let model = selectedModel,
                   let hs = model.headstamps.first(where: { $0.name == result.classification }) {
                    selectedHeadstamp = hs
                }
            } catch {
                lastPrediction = nil
            }
        }
    }

    private func feedBatch() {
        Task {
            for _ in 0..<feedBatchCount {
                await appState.serial.feedNext()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func addHeadstamp() {
        guard var model = selectedModel else { return }
        let hs = Headstamp(name: newHeadstampName, modelId: model.id)
        model.addHeadstamp(hs)
        appState.updateModel(model)
        selectedModel = model
        selectedHeadstamp = hs
        newHeadstampName = ""
        showNewHeadstamp = false
    }

    private func trainModel() {
        guard var model = selectedModel else { return }
        Task {
            let dataURL = appState.storage.getImagesDirectory(for: model)
            let outputURL = appState.storage.getModelDirectory(for: model)

            do {
                let modelURL = try await appState.ml.trainModel(
                    dataSourceURL: dataURL,
                    modelName: model.name,
                    outputDirectory: outputURL
                )
                model.trainedModelPath = modelURL.path
                model.lastTrainedDate = Date()
                appState.updateModel(model)
                selectedModel = model
            } catch {
                appState.showError(error.localizedDescription)
            }
        }
    }
}
