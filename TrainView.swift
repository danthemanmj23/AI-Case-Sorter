//
//  TrainView.swift
//  AICaseSorter
//

import SwiftUI

struct TrainView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedHeadstamp: Headstamp?
    @State private var capturedCount = 0
    @State private var sessionCounts: [String: Int] = [:]
    @State private var showSessionStats = false
    @State private var newHeadstampName = ""
    @State private var showTraining = false
    @State private var trainConfig = TrainConfig()
    @State private var lastPrediction: (String, Double)?
    @State private var processedImage: CGImage?
    @State private var feedBatchCount = 10
    @State private var detectedCircle: (x: Double, y: Double, radius: Double)?

    var body: some View {
        VStack(spacing: 0) {
            // Top model bar — full width
            HStack(spacing: 12) {
                Text("Model:")
                    .foregroundStyle(.secondary)
                Picker("", selection: $appState.selectedModel) {
                    Text("Choose...").tag(nil as HeadstampModel?)
                    ForEach(appState.models) { m in
                        Text(m.name).tag(m as HeadstampModel?)
                    }
                }
                .frame(maxWidth: 250)
                .labelsHidden()

                if let m = appState.selectedModel {
                    Text("\(m.headstamps.count) headstamps, \(m.totalImageCount) images")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                appState.selectedModel != nil
                    ? Color.accentColor.opacity(0.08)
                    : Color.secondary.opacity(0.03)
            )

            Divider()

            // Main content: left preview area + right controls
            HStack(spacing: 0) {
                // Left side — fills remaining space
                if appState.camera.isCapturing {
                    VStack(spacing: 0) {
                        // Raw Camera Preview
                        VStack(spacing: 4) {
                            Text("Raw")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 8)
                                .padding(.top, 4)

                            if let frame = appState.camera.currentFrame {
                                RawPreviewOverlay(
                                    frame: frame,
                                    config: appState.serial.imageProcessingConfig,
                                    detectedCircle: detectedCircle
                                )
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
                        VStack(spacing: 4) {
                            Text("Processed")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 8)
                                .padding(.top, 4)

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
                } else {
                    // Centered placeholder when camera is off
                    VStack(spacing: 16) {
                        Spacer()
                        Image(systemName: "camera.badge.ellipsis")
                            .font(.system(size: 48))
                            .foregroundStyle(.tertiary)
                        Text("Connect Camera to Preview")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        Text("Use Settings to activate your camera.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 250)
                        Button("Open Settings") {
                            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                Divider()

                // Right side — Controls (inspector sidebar)
                ScrollView {
                    VStack(spacing: 12) {
                        // Classification
                        GroupBox {
                            VStack(alignment: .leading, spacing: 8) {
                                Picker("Headstamp", selection: $selectedHeadstamp) {
                                    Text("Select...").tag(nil as Headstamp?)
                                    if let m = appState.selectedModel {
                                        ForEach(m.headstamps.sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })) { hs in
                                            Text("\(hs.name) (\(hs.imageCount))").tag(hs as Headstamp?)
                                        }
                                    }
                                }
                                .labelsHidden()

                                TextField("New headstamp name", text: $newHeadstampName)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .onSubmit {
                                        if canSave { saveAndNext() }
                                    }

                                if !newHeadstampName.isEmpty {
                                    Text("Will create '\(newHeadstampName)' and save to it")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                        } label: {
                            Label("Classification", systemImage: "tag")
                                .font(.subheadline.weight(.medium))
                        }

                        // Prediction
                        GroupBox {
                            HStack(spacing: 8) {
                                if let (classification, confidence) = lastPrediction {
                                    Text(classification)
                                        .font(.system(.body, design: .rounded, weight: .semibold))
                                    Spacer()
                                    Text("\(Int(confidence * 100))%")
                                        .font(.system(.body, design: .rounded, weight: .bold))
                                        .foregroundStyle(confidence >= 0.5 ? .green : .orange)
                                } else {
                                    Text("—")
                                        .foregroundStyle(.tertiary)
                                    Spacer()
                                }
                                Button("Predict") {
                                    runPrediction()
                                }
                                .controlSize(.small)
                                .disabled(!canPredict)
                            }
                        } label: {
                            Label("Prediction", systemImage: "sparkle.magnifyingglass")
                                .font(.subheadline.weight(.medium))
                        }

                        // Actions
                        GroupBox {
                            VStack(spacing: 8) {
                                HStack(spacing: 8) {
                                    Button {
                                        saveAndNext()
                                    } label: {
                                        Label("Save & Next", systemImage: "checkmark.circle.fill")
                                            .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.regular)
                                    .disabled(!canSave)
                                    .keyboardShortcut(.return, modifiers: [])

                                    Button {
                                        skip()
                                    } label: {
                                        Label("Skip", systemImage: "forward.fill")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.regular)
                                    .disabled(!appState.serial.connectionState.isConnected)
                                }

                                HStack(spacing: 6) {
                                    Text("Feed Batch:")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Stepper("\(feedBatchCount)", value: $feedBatchCount, in: 1...100)
                                        .controlSize(.small)
                                    Button("Go") {
                                        feedBatch()
                                    }
                                    .controlSize(.small)
                                    .disabled(!appState.serial.connectionState.isConnected)
                                }

                                if appState.serial.waitingForBrass {
                                    Label("Waiting for brass", systemImage: "hourglass")
                                        .foregroundStyle(.orange)
                                        .font(.caption)
                                }
                            }
                        } label: {
                            Label("Actions", systemImage: "bolt.fill")
                                .font(.subheadline.weight(.medium))
                        }

                        // Image Counts
                        if let model = appState.selectedModel, !model.headstamps.isEmpty {
                            GroupBox {
                                FlowLayout(spacing: 6) {
                                    ForEach(model.headstamps.sorted(by: { $0.imageCount > $1.imageCount })) { hs in
                                        HStack(spacing: 4) {
                                            Text(hs.name)
                                                .fontWeight(selectedHeadstamp?.id == hs.id ? .bold : .regular)
                                            Text("\(hs.imageCount)")
                                                .foregroundStyle(.secondary)
                                        }
                                        .font(.caption)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(
                                            selectedHeadstamp?.id == hs.id
                                                ? Color.accentColor.opacity(0.15)
                                                : Color.secondary.opacity(0.08),
                                            in: Capsule()
                                        )
                                        .onTapGesture {
                                            selectedHeadstamp = hs
                                        }
                                    }
                                }
                            } label: {
                                Label("Image Counts", systemImage: "photo.stack")
                                    .font(.subheadline.weight(.medium))
                            }
                        }

                        // Training
                        if let m = appState.selectedModel, m.isTrained, m.hasUntrainedImages {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(m.untrainedImageCount) new images since last training")
                                        .font(.caption)
                                        .fontWeight(.medium)
                                    Text("Retrain to improve model accuracy")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(8)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.orange.opacity(0.1))
                                    .strokeBorder(Color.orange.opacity(0.3), lineWidth: 1)
                            )
                        }

                        GroupBox {
                            VStack(alignment: .leading, spacing: 6) {
                                Button {
                                    showTraining = true
                                    trainModel()
                                } label: {
                                    Label("Train Model", systemImage: "brain")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.regular)
                                .disabled(appState.selectedModel == nil || (appState.selectedModel?.totalImageCount ?? 0) < 10)

                                if let m = appState.selectedModel {
                                    if m.totalImageCount < 10 {
                                        Text("Need at least 10 images")
                                            .font(.caption).foregroundStyle(.orange)
                                    } else if m.isTrained {
                                        Text("Last trained: \(m.lastTrainedDate?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown")")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        } label: {
                            Label("Training", systemImage: "cpu")
                                .font(.subheadline.weight(.medium))
                        }
                    }
                    .padding(12)
                }
                .frame(width: 320)
            }

            Divider()

            // Bottom options bar
            HStack(spacing: 20) {
                Toggle("Skip Prediction", isOn: $trainConfig.skipPrediction)
                    .toggleStyle(.checkbox)

                Toggle("Sort While Training", isOn: $trainConfig.sortWhileTraining)
                    .toggleStyle(.checkbox)

                HStack(spacing: 4) {
                    Text("Settle:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Stepper(
                        "\(appState.serial.config.feedSettleDelay)ms",
                        value: $appState.serial.config.feedSettleDelay,
                        in: 100...2000,
                        step: 50
                    )
                }

                Spacer()

                Text("Session: \(capturedCount) captured")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .navigationTitle("Train")
        .sheet(isPresented: $showTraining) {
            VStack(spacing: 20) {
                Text("Training").font(.headline)
                if appState.ml.isTraining {
                    ProgressView()
                        .controlSize(.large)
                    Text(appState.ml.trainingStatus)
                        .foregroundStyle(.secondary)
                } else {
                    if appState.ml.trainingStatus == "Complete!" {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.green)
                    }
                    Text(appState.ml.trainingStatus)
                        .foregroundStyle(.secondary)
                    Button("Done") { showTraining = false }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding()
            .frame(width: 350, height: 200)
        }
        .onChange(of: appState.selectedModel) { _, newModel in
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
        appState.selectedModel != nil && (selectedHeadstamp != nil || !newHeadstampName.isEmpty)
    }

    private func feedAndCapture() async {
        do {
            try await appState.serial.sendAndWaitForDone("xf:0")
            let delayMs = appState.serial.config.feedSettleDelay
            try? await Task.sleep(for: .milliseconds(delayMs))
        } catch {
            appState.showError(error.localizedDescription)
            return
        }
        captureImage()
    }

    private func saveAndNext() {
        guard var model = appState.selectedModel else { return }

        if !newHeadstampName.isEmpty {
            let trimmedName = newHeadstampName.trimmingCharacters(in: .whitespaces)
            if let existingHs = model.headstamps.first(where: { $0.name.lowercased() == trimmedName.lowercased() }) {
                selectedHeadstamp = existingHs
            } else {
                let newHs = Headstamp(name: trimmedName, modelId: model.id)
                model.addHeadstamp(newHs)
                appState.updateModel(model)
                selectedHeadstamp = newHs
            }
            newHeadstampName = ""
        }

        saveImage()

        Task {
            await feedAndCapture()
        }
    }

    private func skip() {
        Task {
            await feedAndCapture()
        }
    }

    private func captureImage() {
        guard let frame = appState.camera.currentFrame else { return }

        var circleX = appState.serial.imageProcessingConfig.circleX
        var circleY = appState.serial.imageProcessingConfig.circleY
        var circleRadius = appState.serial.imageProcessingConfig.circleRadius

        let detectionMode = appState.serial.imageProcessingConfig.detectionMode

        if detectionMode == .automatic {
            let detectionConfig = ImageProcessor.DetectionConfig.from(
                imageConfig: appState.serial.imageProcessingConfig
            )
            if let detected = appState.imageProcessor.detectBrassCircle(in: frame, config: detectionConfig) {
                circleX = detected.x
                circleY = detected.y
                circleRadius = detected.radius
                detectedCircle = detected
            }
        }

        let imageWidth = Double(frame.width)
        let imageHeight = Double(frame.height)
        if circleX - circleRadius < 0 || circleX + circleRadius > imageWidth ||
           circleY - circleRadius < 0 || circleY + circleRadius > imageHeight {
            circleX = imageWidth / 2
            circleY = imageHeight / 2
            circleRadius = min(imageWidth, imageHeight) / 3
            detectedCircle = (x: circleX, y: circleY, radius: circleRadius)
        }

        var processingConfig = ImageProcessor.ProcessingConfig()
        processingConfig.circleX = circleX
        processingConfig.circleY = circleY
        processingConfig.circleRadius = circleRadius
        processingConfig.cropPadding = appState.serial.imageProcessingConfig.cropPadding
        processingConfig.processingMode = appState.serial.imageProcessingConfig.processingMode

        if let model = appState.selectedModel {
            processingConfig.blurSize = model.blurSize
            processingConfig.blurAmount = model.blurAmount
            processingConfig.threshold = model.threshold
            processingConfig.primerMaskMode = model.primerMaskMode
        }

        processingConfig.primerMaskRadius = appState.serial.imageProcessingConfig.primerMaskRadius

        if let processed = appState.imageProcessor.process(image: frame, config: processingConfig) {
            processedImage = processed
        } else {
            processedImage = frame
        }

        if !trainConfig.skipPrediction {
            runPrediction()
        }
    }

    private func saveImage() {
        guard var model = appState.selectedModel,
              var headstamp = selectedHeadstamp,
              let image = processedImage ?? appState.camera.currentFrame else { return }

        if appState.storage.saveImage(image, for: headstamp, in: model) != nil {
            headstamp.incrementImageCount()
            if let idx = model.headstamps.firstIndex(where: { $0.id == headstamp.id }) {
                model.headstamps[idx] = headstamp
                appState.updateModel(model)
                selectedHeadstamp = headstamp
            }
            capturedCount += 1
            sessionCounts[headstamp.name, default: 0] += 1
        }
    }

    private func runPrediction() {
        guard let frame = processedImage ?? appState.camera.currentFrame else { return }

        Task {
            do {
                let result = try await appState.ml.predict(image: frame)
                lastPrediction = (result.classification, result.confidence)

                if let model = appState.selectedModel,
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
                do {
                    try await appState.serial.sendAndWaitForDone("xf:0")
                    let delayMs = appState.serial.config.feedSettleDelay
                    try? await Task.sleep(for: .milliseconds(delayMs))
                } catch {
                    appState.showError(error.localizedDescription)
                    break
                }
            }
        }
    }

    private func trainModel() {
        guard var model = appState.selectedModel else { return }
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
                model.imageCountAtLastTraining = model.totalImageCount
                appState.updateModel(model)
            } catch {
                appState.ml.trainingStatus = "Error: \(error.localizedDescription)"
            }
        }
    }
}

// MARK: - Flow Layout for Image Count Badges

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = arrange(proposal: proposal, subviews: subviews)
        return result.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(proposal: ProposedViewSize(width: bounds.width, height: bounds.height), subviews: subviews)
        for (index, position) in result.positions.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y),
                proposal: ProposedViewSize(subviews[index].sizeThatFits(.unspecified))
            )
        }
    }

    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, positions: [CGPoint]) {
        let maxWidth = proposal.width ?? .infinity
        var positions: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth && x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            positions.append(CGPoint(x: x, y: y))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
            maxX = max(maxX, x)
        }

        return (CGSize(width: maxX, height: y + rowHeight), positions)
    }
}

// MARK: - Raw Preview Overlay

private struct RawPreviewOverlay: View {
    let frame: CGImage
    let config: ImageProcessingConfig
    let detectedCircle: (x: Double, y: Double, radius: Double)?

    var body: some View {
        GeometryReader { geo in
            let imageSize = CGSize(width: frame.width, height: frame.height)
            let previewSize = geo.size
            let scale = min(previewSize.width / imageSize.width, previewSize.height / imageSize.height)
            let offsetX = (previewSize.width - imageSize.width * scale) / 2
            let offsetY = (previewSize.height - imageSize.height * scale) / 2

            let srcX: Double = (config.detectionMode == .automatic && detectedCircle != nil) ? detectedCircle!.x : config.circleX
            let srcY: Double = (config.detectionMode == .automatic && detectedCircle != nil) ? detectedCircle!.y : config.circleY
            let srcR: Double = (config.detectionMode == .automatic && detectedCircle != nil) ? detectedCircle!.radius : config.circleRadius

            Image(decorative: frame, scale: 1.0)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Circle()
                .stroke(Color.green, lineWidth: 2)
                .frame(width: srcR * scale * 2, height: srcR * scale * 2)
                .position(x: srcX * scale + offsetX, y: srcY * scale + offsetY)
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
