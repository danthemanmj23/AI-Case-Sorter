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
    @State private var sessionCounts: [String: Int] = [:]  // Per-headstamp session counts
    @State private var showSessionStats = false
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
                        GeometryReader { geo in
                            let imageSize = CGSize(width: frame.width, height: frame.height)
                            let previewSize = geo.size
                            let aspectFill = min(previewSize.width / imageSize.width, previewSize.height / imageSize.height)
                            let scaledImageSize = CGSize(width: imageSize.width * aspectFill, height: imageSize.height * aspectFill)
                            let offsetX = (previewSize.width - scaledImageSize.width) / 2
                            let offsetY = (previewSize.height - scaledImageSize.height) / 2
                            
                            let config = appState.serial.imageProcessingConfig
                            let circleX = config.circleX * aspectFill + offsetX
                            let circleY = config.circleY * aspectFill + offsetY
                            let circleRadius = config.circleRadius * aspectFill
                            
                            Image(decorative: frame, scale: 1.0)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            
                            Circle()
                                .stroke(Color.green, lineWidth: 2)
                                .frame(width: circleRadius * 2, height: circleRadius * 2)
                                .position(x: circleX, y: circleY)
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
                        VStack(alignment: .leading, spacing: 12) {
                            Picker("Headstamp", selection: $selectedHeadstamp) {
                                Text("Select...").tag(nil as Headstamp?)
                                if let m = selectedModel {
                                    ForEach(m.headstamps) { hs in
                                        Text("\(hs.name) (\(hs.imageCount))").tag(hs as Headstamp?)
                                    }
                                }
                            }
                            
                            HStack {
                                TextField("New headstamp name", text: $newHeadstampName)
                                    .textFieldStyle(.roundedBorder)
                            }
                            
                            if !newHeadstampName.isEmpty {
                                Text("Will create '\(newHeadstampName)' and save to it")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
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

                    // Main Actions
                    GroupBox("Actions") {
                        VStack(spacing: 12) {
                            HStack(spacing: 12) {
                                Button {
                                    saveAndNext()
                                } label: {
                                    VStack {
                                        Image(systemName: "checkmark.circle.fill").font(.title)
                                        Text("Save & Next")
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(!canSave)

                                Button {
                                    skip()
                                } label: {
                                    VStack {
                                        Image(systemName: "forward.fill").font(.title)
                                        Text("Skip")
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .disabled(!appState.serial.connectionState.isConnected)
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
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(Color.secondary.opacity(0.1))
                                )
                                .onHover { hovering in
                                    showSessionStats = hovering
                                }
                                .popover(isPresented: $showSessionStats, arrowEdge: .top) {
                                    SessionStatsView(sessionCounts: sessionCounts, totalCount: capturedCount)
                                }
                        }
                        .padding(8)
                    }

                    // Options
                    GroupBox("Options") {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("Skip Prediction", isOn: $trainConfig.skipPrediction)
                                .toggleStyle(.checkbox)

                            Toggle("Sort While Training", isOn: $trainConfig.sortWhileTraining)
                                .toggleStyle(.checkbox)
                            
                            Divider()
                            
                            HStack {
                                Text("Settle Delay:")
                                Stepper(
                                    "\(appState.serial.config.feedSettleDelay)ms",
                                    value: $appState.serial.config.feedSettleDelay,
                                    in: 100...2000,
                                    step: 50
                                )
                            }
                            Text("Time to wait after feed before capture")
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
        appState.camera.currentFrame != nil
    }

    private var canPredict: Bool {
        appState.ml.isModelLoaded && appState.camera.currentFrame != nil
    }
    
    private var canSave: Bool {
        // Can save if we have a model AND either:
        // - A headstamp is selected, OR
        // - A new headstamp name is entered
        selectedModel != nil && (selectedHeadstamp != nil || !newHeadstampName.isEmpty)
    }

    private func feedAndCapture() async {
        await appState.serial.feedNext()
        // Wait for brass to settle (configurable delay)
        let delayMs = appState.serial.config.feedSettleDelay
        try? await Task.sleep(for: .milliseconds(delayMs))
        captureImage()
    }
    
    private func saveAndNext() {
        guard var model = selectedModel else { return }
        
        // If new headstamp name is entered, check if it already exists
        if !newHeadstampName.isEmpty {
            let trimmedName = newHeadstampName.trimmingCharacters(in: .whitespaces)
            if let existingHs = model.headstamps.first(where: { $0.name.lowercased() == trimmedName.lowercased() }) {
                // Use existing headstamp
                selectedHeadstamp = existingHs
            } else {
                // Create new headstamp
                let newHs = Headstamp(name: trimmedName, modelId: model.id)
                model.addHeadstamp(newHs)
                appState.updateModel(model)
                selectedModel = model
                selectedHeadstamp = newHs
            }
            newHeadstampName = ""
        }
        
        // Save the current image
        saveImage()
        
        // Feed and capture next
        Task {
            await feedAndCapture()
        }
    }
    
    private func skip() {
        // Just feed and capture without saving
        Task {
            await feedAndCapture()
        }
    }

    private func captureImage() {
        guard let frame = appState.camera.currentFrame else { return }

        // Start with configured circle values (manual mode defaults)
        var circleX = appState.serial.imageProcessingConfig.circleX
        var circleY = appState.serial.imageProcessingConfig.circleY
        var circleRadius = appState.serial.imageProcessingConfig.circleRadius

        let detectionMode = appState.serial.imageProcessingConfig.detectionMode

        // Run automatic detection if in Automatic mode
        if detectionMode == .automatic {
            let detectionConfig = ImageProcessor.DetectionConfig.from(
                imageConfig: appState.serial.imageProcessingConfig
            )
            if let detected = appState.imageProcessor.detectBrassCircle(in: frame, config: detectionConfig) {
                circleX = detected.x
                circleY = detected.y
                circleRadius = detected.radius
            }
        }
        
        // Validate circle is within image bounds, fallback to center if not
        let imageWidth = Double(frame.width)
        let imageHeight = Double(frame.height)
        if circleX - circleRadius < 0 || circleX + circleRadius > imageWidth ||
           circleY - circleRadius < 0 || circleY + circleRadius > imageHeight {
            // Circle is out of bounds - fallback to centered circle
            circleX = imageWidth / 2
            circleY = imageHeight / 2
            circleRadius = min(imageWidth, imageHeight) / 3
        }
        
        // Build processing config from image settings + model settings
        var processingConfig = ImageProcessor.ProcessingConfig()
        processingConfig.circleX = circleX
        processingConfig.circleY = circleY
        processingConfig.circleRadius = circleRadius
        processingConfig.cropPadding = appState.serial.imageProcessingConfig.cropPadding
        processingConfig.processingMode = appState.serial.imageProcessingConfig.processingMode
        
        // Apply model-specific settings if a model is selected
        if let model = selectedModel {
            processingConfig.blurSize = model.blurSize
            processingConfig.blurAmount = model.blurAmount
            processingConfig.threshold = model.threshold
            processingConfig.primerMaskMode = model.primerMaskMode
        }
        
        // Primer mask radius comes from Fine Tuning config
        processingConfig.primerMaskRadius = appState.serial.imageProcessingConfig.primerMaskRadius
        
        // Process the image
        if let processed = appState.imageProcessor.process(image: frame, config: processingConfig) {
            processedImage = processed
        } else {
            // Fallback to raw frame if processing fails
            processedImage = frame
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
            // Track per-headstamp session counts
            sessionCounts[headstamp.name, default: 0] += 1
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

// MARK: - Session Stats Popover

struct SessionStatsView: View {
    let sessionCounts: [String: Int]
    let totalCount: Int
    
    private var sortedCounts: [(name: String, count: Int)] {
        sessionCounts.map { (name: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Session Stats")
                .font(.headline)
                .foregroundStyle(.primary)
            
            if sessionCounts.isEmpty {
                Text("No images captured yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                Divider()
                
                ForEach(sortedCounts, id: \.name) { item in
                    HStack {
                        Text(item.name)
                            .font(.system(.body, design: .default))
                        Spacer()
                        Text("\(item.count)")
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                
                Divider()
                
                HStack {
                    Text("Total")
                        .font(.headline)
                    Spacer()
                    Text("\(totalCount)")
                        .font(.system(.headline, design: .monospaced))
                }
            }
        }
        .padding()
        .frame(minWidth: 180)
    }
}
