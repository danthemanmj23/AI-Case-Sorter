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

    var body: some View {
        HStack(spacing: 0) {
            // Camera Preview
            VStack {
                if let frame = appState.camera.currentFrame {
                    GeometryReader { geo in
                        Image(decorative: frame, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay {
                                Circle()
                                    .stroke(Color.green, lineWidth: 2)
                                    .frame(width: 200, height: 200)
                            }
                    }
                } else {
                    ContentUnavailableView("Camera Inactive", systemImage: "camera",
                        description: Text("Start camera in Configuration"))
                }
            }
            .background(Color.black)
            .frame(minWidth: 300)

            Divider()

            // Controls
            ScrollView {
                VStack(spacing: 20) {
                    // Model Selection
                    GroupBox("Model") {
                        VStack(alignment: .leading) {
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
                        .padding()
                    }

                    // Headstamp Selection
                    GroupBox("Classification") {
                        VStack(alignment: .leading) {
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
                        .padding()
                    }

                    // Capture Controls
                    GroupBox("Capture") {
                        VStack(spacing: 16) {
                            HStack(spacing: 20) {
                                Button {
                                    Task { await appState.serial.feedNext() }
                                } label: {
                                    VStack {
                                        Image(systemName: "arrow.right.circle.fill").font(.title)
                                        Text("Feed")
                                    }
                                }
                                .buttonStyle(.bordered)
                                .disabled(!appState.serial.connectionState.isConnected)

                                Button {
                                    captureImage()
                                } label: {
                                    VStack {
                                        Image(systemName: "camera.circle.fill").font(.title)
                                        Text("Capture")
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(!canCapture)
                            }

                            Text("Session: \(capturedCount) captured")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding()
                    }

                    // Training
                    GroupBox("Training") {
                        VStack {
                            Button {
                                showTraining = true
                                trainModel()
                            } label: {
                                Label("Train Model", systemImage: "brain")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(selectedModel == nil || (selectedModel?.totalImageCount ?? 0) < 10)

                            if let m = selectedModel, m.totalImageCount < 10 {
                                Text("Need at least 10 images")
                                    .font(.caption).foregroundStyle(.orange)
                            }
                        }
                        .padding()
                    }

                    Spacer()
                }
                .padding()
            }
            .frame(width: 280)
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
    }

    private var canCapture: Bool {
        selectedModel != nil && selectedHeadstamp != nil && appState.camera.currentFrame != nil
    }

    private func captureImage() {
        guard var model = selectedModel,
              var headstamp = selectedHeadstamp,
              let frame = appState.camera.currentFrame else { return }

        if appState.storage.saveImage(frame, for: headstamp, in: model) != nil {
            headstamp.incrementImageCount()
            if let idx = model.headstamps.firstIndex(where: { $0.id == headstamp.id }) {
                model.headstamps[idx] = headstamp
                appState.updateModel(model)
                selectedModel = model
                selectedHeadstamp = headstamp
            }
            capturedCount += 1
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
