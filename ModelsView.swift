//
//  ModelsView.swift
//  AICaseSorter
//

import SwiftUI

struct ModelsView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedModel: HeadstampModel?
    @State private var showNewModel = false

    var body: some View {
        Group {
            if appState.models.isEmpty {
                ContentUnavailableView {
                    Label("No Models", systemImage: "cube.box")
                } description: {
                    Text("Create a model to start classifying headstamps")
                } actions: {
                    VStack(spacing: 12) {
                        Button("Perfect Model Wizard") { appState.wizardState.isActive = true }
                            .buttonStyle(.borderedProminent)
                        Button("Create Model") { showNewModel = true }
                    }
                }
            } else {
                HStack(spacing: 0) {
                    // Model List
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text("Models").font(.headline)
                            Spacer()
                            Menu {
                                Button("Perfect Model Wizard...") { appState.wizardState.isActive = true }
                                Divider()
                                Button("New Model") { showNewModel = true }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            Button(action: { showNewModel = true }) {
                                Image(systemName: "plus")
                            }
                        }
                        .padding()

                        List(appState.models, selection: $selectedModel) { model in
                            HStack {
                                Image(systemName: model.isTrained ? "brain.fill" : "brain")
                                    .foregroundStyle(model.isTrained ? .green : .secondary)
                                    .frame(width: 20)
                                VStack(alignment: .leading) {
                                    Text(model.name)
                                    Text("\(model.headstamps.count) headstamps · \(model.totalImageCount) images")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if model.isTrained {
                                    Image(systemName: "checkmark.seal.fill")
                                        .foregroundStyle(.green)
                                        .font(.caption)
                                }
                            }
                            .padding(.vertical, 2)
                            .tag(model)
                            .contextMenu {
                                Button("Delete", role: .destructive) {
                                    appState.deleteModel(model)
                                }
                            }
                        }
                    }
                    .frame(minWidth: 240, idealWidth: 260, maxWidth: 350)

                    Divider()

                    // Model Detail
                    if let model = selectedModel {
                        ModelDetailView(model: binding(for: model))
                            .environmentObject(appState)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView("Select a Model", systemImage: "cube.box")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .navigationTitle("Models")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: { appState.wizardState.isActive = true }) {
                    Image(systemName: "wand.and.stars")
                }
                .help("Perfect Model Wizard")

                Button(action: { showNewModel = true }) {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showNewModel) {
            NewModelSheet()
                .environmentObject(appState)
        }
        .onChange(of: appState.wizardState.isActive) { _, active in
            if active,
               appState.wizardState.wizardModelId == nil,
               appState.wizardState.currentStep(appState: appState) == .createModel {
                showNewModel = true
            }
        }
    }

    private func binding(for model: HeadstampModel) -> Binding<HeadstampModel> {
        Binding(
            get: { appState.models.first { $0.id == model.id } ?? model },
            set: { appState.updateModel($0) }
        )
    }

}

// MARK: - New Model Sheet

struct NewModelSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss

    @State private var name = ""
    @State private var processingMode: ProcessingMode = .color
    @State private var primerMaskMode: PrimerMaskMode = .maskPrimer

    var body: some View {
        VStack(spacing: 20) {
            Text("New Model").font(.headline)

            VStack(alignment: .leading, spacing: 12) {
                TextField("Model Name", text: $name)
                    .textFieldStyle(.roundedBorder)

                Picker("Processing Mode", selection: $processingMode) {
                    ForEach(ProcessingMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }

                Picker("Primer Mask", selection: $primerMaskMode) {
                    ForEach(PrimerMaskMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
            }
            .frame(width: 280)

            // Recommended button
            Button("Use Recommended Settings") {
                processingMode = .color
                primerMaskMode = .maskPrimer
            }
            .font(.caption)
            .foregroundStyle(.blue)

            HStack {
                Button("Cancel") { dismiss() }
                Button("Create") {
                    createModel()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.isEmpty)
            }
        }
        .padding()
        .frame(width: 380)
    }

    private func createModel() {
        var model = HeadstampModel(name: name)
        model.processingMode = processingMode
        model.primerMaskMode = primerMaskMode
        appState.models.append(model)
        appState.saveData()

        // Track in wizard if active and no model tracked yet
        if appState.wizardState.isActive && appState.wizardState.wizardModelId == nil {
            appState.wizardState.wizardModelId = model.id
        }
    }
}

// MARK: - Model Detail View

struct ModelDetailView: View {
    @EnvironmentObject var appState: AppState
    @Binding var model: HeadstampModel
    @State private var showNewHeadstamp = false
    @State private var newHeadstampName = ""
    @State private var showModelEnhancer = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Model Settings
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        TextField("Name", text: $model.name)
                            .textFieldStyle(.roundedBorder)

                        Picker("Processing", selection: $model.processingMode) {
                            ForEach(ProcessingMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }

                        Picker("Primer Mask", selection: $model.primerMaskMode) {
                            ForEach(PrimerMaskMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                    }
                } label: {
                    Label("Settings", systemImage: "gearshape")
                        .font(.headline)
                }

                // Processing Settings
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        LabeledContent("Blur Size") {
                            Stepper("\(model.blurSize)", value: $model.blurSize, in: 0...100)
                        }
                        LabeledContent("Blur Amount") {
                            Stepper("\(model.blurAmount)", value: $model.blurAmount, in: 0...20)
                        }
                        LabeledContent("Threshold") {
                            Stepper("\(model.threshold)", value: $model.threshold, in: 0...255)
                        }
                    }
                } label: {
                    Label("Processing", systemImage: "slider.horizontal.3")
                        .font(.headline)
                }

                // Model Enhancer
                GroupBox {
                    HStack {
                        Text("Enhance your training data for better accuracy")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Model Enhancer...") {
                            showModelEnhancer = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } label: {
                    Label("Model Enhancer", systemImage: "wand.and.stars")
                        .font(.headline)
                }

                // Headstamps
                GroupBox {
                    if model.headstamps.isEmpty {
                        Text("No headstamps defined")
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        let columns = [GridItem(.adaptive(minimum: 140, maximum: 200), spacing: 8)]
                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(model.headstamps.sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })) { hs in
                                HeadstampCard(headstamp: hs, onDelete: { deleteHeadstamp(hs) })
                            }
                        }
                    }
                } label: {
                    HStack {
                        Label("Headstamps", systemImage: "circle.grid.3x3")
                            .font(.headline)
                        Text("\(model.headstamps.count)")
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.secondary.opacity(0.15), in: Capsule())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Add") { showNewHeadstamp = true }
                    }
                }

                // Training Status
                if model.isTrained {
                    GroupBox {
                        HStack(spacing: 16) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Model Trained")
                                    .fontWeight(.medium)
                                if let accuracy = model.trainingAccuracy {
                                    Text("Accuracy: \(accuracy * 100, specifier: "%.1f")%")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                }
                                if let date = model.lastTrainedDate {
                                    Text(date, style: .relative)
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                    + Text(" ago")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            Spacer()
                            if let path = model.trainedModelPath {
                                Text(path)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: 200)
                            }
                        }
                    } label: {
                        Label("Training", systemImage: "brain")
                            .font(.headline)
                    }
                }
            }
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .padding(.horizontal, 20)
        }
        .sheet(isPresented: $showNewHeadstamp) {
            VStack(spacing: 20) {
                Text("New Headstamp").font(.headline)
                TextField("Name (e.g., FC, WIN)", text: $newHeadstampName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 250)
                HStack {
                    Button("Cancel") { showNewHeadstamp = false; newHeadstampName = "" }
                    Button("Add") {
                        let hs = Headstamp(name: newHeadstampName, modelId: model.id)
                        model.addHeadstamp(hs)
                        newHeadstampName = ""
                        showNewHeadstamp = false
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(newHeadstampName.trimmingCharacters(in: .whitespaces).isEmpty
                        || model.headstamps.contains(where: { $0.name.lowercased() == newHeadstampName.trimmingCharacters(in: .whitespaces).lowercased() }))
                }
            }
            .padding()
            .frame(width: 350)
        }
        .sheet(isPresented: $showModelEnhancer) {
            ModelEnhancerView(model: $model)
                .environmentObject(appState)
        }
    }

    private func deleteHeadstamp(_ headstamp: Headstamp) {
        model.headstamps.removeAll { $0.id == headstamp.id }
    }
}

// MARK: - Headstamp Card

struct HeadstampCard: View {
    let headstamp: Headstamp
    let onDelete: () -> Void
    @State private var isHovering = false

    private var fillFraction: Double {
        min(Double(headstamp.imageCount) / 20.0, 1.0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(headstamp.name)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Spacer()
                if isHovering {
                    Button(action: onDelete) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .transition(.opacity)
                }
            }
            Text("\(headstamp.imageCount) images")
                .font(.caption)
                .foregroundStyle(.secondary)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.secondary.opacity(0.15))
                    RoundedRectangle(cornerRadius: 2)
                        .fill(fillFraction >= 1.0 ? Color.green : Color.accentColor)
                        .frame(width: geo.size.width * fillFraction)
                }
            }
            .frame(height: 4)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.secondary.opacity(0.15), lineWidth: 1)
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovering = hovering
            }
        }
    }
}

// MARK: - Model Enhancer View

struct ModelEnhancerView: View {
    @EnvironmentObject var appState: AppState
    @Binding var model: HeadstampModel
    @Environment(\.dismiss) var dismiss

    // Enhancement options
    @State private var rotationCount = 8
    @State private var balanceModel = true
    @State private var processingMode: ProcessingMode = .grayscaleBlur
    @State private var blurSize = 30
    @State private var blurAmount = 3

    // Processing state
    @State private var isProcessing = false
    @State private var progress: Double = 0
    @State private var statusMessage = ""
    @State private var enhancedModelName = ""

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("Model Enhancer").font(.headline)
                Spacer()
                Button("Done") { dismiss() }
            }

            ScrollView {
                VStack(spacing: 16) {

            // Source model info
            GroupBox("Source Model: \(model.name)") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.headstamps.sorted(by: { $0.name < $1.name })) { hs in
                        HStack {
                            Text(hs.name)
                            Spacer()
                            Text("\(hs.imageCount)")
                                .foregroundStyle(.secondary)
                                .frame(width: 50, alignment: .trailing)
                        }
                        .font(.system(.body, design: .monospaced))
                    }

                    if !model.headstamps.isEmpty {
                        Divider()
                        HStack {
                            Text("Total")
                                .fontWeight(.bold)
                            Spacer()
                            Text("\(model.totalImageCount)")
                                .fontWeight(.bold)
                                .frame(width: 50, alignment: .trailing)
                        }
                        .font(.system(.body, design: .monospaced))
                    }
                }
                .padding(8)
            }

            // Enhancement options
            GroupBox("Enhancement Options") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Add Rotations:")
                        Stepper("\(rotationCount)", value: $rotationCount, in: 1...16)
                        Spacer()
                        Button("Recommended") {
                            rotationCount = 8
                            balanceModel = true
                            processingMode = .grayscaleBlur
                            blurSize = 30
                            blurAmount = 3
                        }
                        .font(.caption)
                    }

                    Toggle("Balance Model", isOn: $balanceModel)
                        .toggleStyle(.checkbox)

                    Divider()

                    Picker("Processing Mode", selection: $processingMode) {
                        Text("Color").tag(ProcessingMode.color)
                        Text("GSBlur").tag(ProcessingMode.grayscaleBlur)
                        Text("B&W").tag(ProcessingMode.blackAndWhite)
                        Text("Edges").tag(ProcessingMode.edgesOnly)
                    }
                    .pickerStyle(.segmented)

                    if processingMode == .grayscaleBlur {
                        HStack {
                            Text("Blur Size:")
                            Stepper("\(blurSize)", value: $blurSize, in: 1...100)
                        }
                        HStack {
                            Text("Blur:")
                            Stepper("\(blurAmount)", value: $blurAmount, in: 1...20)
                        }
                    }
                }
                .padding(8)
            }

            // New model name
            GroupBox("Output") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("New Model Name:")
                        TextField("", text: $enhancedModelName)
                            .textFieldStyle(.roundedBorder)
                    }

                    let estimatedImages = calculateEstimatedImages()
                    Text("Estimated images after enhancement: \(estimatedImages)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
            }

            // Progress
            if isProcessing {
                VStack(spacing: 8) {
                    ProgressView(value: progress)
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
                } // end ScrollView VStack
            } // end ScrollView

            HStack {
                Button("Cancel") { dismiss() }

                Spacer()

                Button("Run") {
                    runEnhancement()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isProcessing || model.headstamps.isEmpty || enhancedModelName.isEmpty)
            }
        }
        .padding()
        .frame(width: 450)
        .frame(minHeight: 400, maxHeight: 700)
        .onAppear {
            enhancedModelName = "\(model.name)_Enhanced"
        }
    }

    private func calculateEstimatedImages() -> Int {
        let baseCount = model.totalImageCount
        var estimated = baseCount * rotationCount

        if balanceModel {
            let maxPerClass = (model.headstamps.map(\.imageCount).max() ?? 0) * rotationCount
            estimated = maxPerClass * model.headstamps.count
        }

        return estimated
    }

    private func runEnhancement() {
        isProcessing = true
        progress = 0
        statusMessage = "Creating model..."

        Task.detached {
            // Step 1: Create the new model and directories
            let newModel = await MainActor.run { () -> HeadstampModel in
                var m = HeadstampModel(name: enhancedModelName)
                m.processingMode = processingMode
                m.blurSize = blurSize
                m.blurAmount = blurAmount
                m.primerMaskMode = model.primerMaskMode
                m.primerMaskRadius = model.primerMaskRadius
                return m
            }

            let storage = await appState.storage
            let imageProcessor = await appState.imageProcessor
            let sourceModel = await model

            storage.createModelDirectories(for: newModel)

            let headstamps = sourceModel.headstamps
            let totalHeadstamps = headstamps.count
            var newHeadstamps: [Headstamp] = []

            // Step 2: Process each headstamp
            for (hsIndex, hs) in headstamps.enumerated() {
                let baseProgress = Double(hsIndex) / Double(totalHeadstamps)
                await MainActor.run {
                    progress = baseProgress * 0.9
                    statusMessage = "Processing \(hs.name) (\(hsIndex + 1)/\(totalHeadstamps))..."
                }

                var newHs = Headstamp(name: hs.name, modelId: newModel.id)
                let sourceDir = storage.getHeadstampDirectory(for: hs, in: sourceModel)
                storage.createHeadstampDirectory(for: newHs, in: newModel)
                let destDir = storage.getHeadstampDirectory(for: newHs, in: newModel)

                // Get source images
                guard let sourceFiles = try? FileManager.default.contentsOfDirectory(
                    at: sourceDir, includingPropertiesForKeys: nil
                ).filter({ $0.pathExtension.lowercased() == "png" }) else {
                    newHeadstamps.append(newHs)
                    continue
                }

                var savedCount = 0
                let rotationAngles = (0..<rotationCount).map { i in
                    Double(i) * (360.0 / Double(rotationCount))
                }

                for sourceFile in sourceFiles {
                    guard let imageData = try? Data(contentsOf: sourceFile),
                          let nsImage = NSImage(data: imageData),
                          let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                        continue
                    }

                    // Generate rotated copies
                    for angle in rotationAngles {
                        guard let rotated = Self.rotateImage(cgImage, byDegrees: angle) else { continue }

                        let filename = "\(UUID().uuidString).png"
                        let destURL = destDir.appendingPathComponent(filename)
                        let outImage = NSImage(cgImage: rotated, size: NSSize(width: rotated.width, height: rotated.height))
                        if let tiffData = outImage.tiffRepresentation,
                           let bitmap = NSBitmapImageRep(data: tiffData),
                           let pngData = bitmap.representation(using: .png, properties: [:]) {
                            try? pngData.write(to: destURL)
                            savedCount += 1
                        }
                    }
                }

                newHs.imageCount = savedCount
                newHeadstamps.append(newHs)
            }

            // Step 3: Balance if needed
            if balanceModel {
                await MainActor.run {
                    progress = 0.9
                    statusMessage = "Balancing model..."
                }

                let maxCount = newHeadstamps.map(\.imageCount).max() ?? 0
                for i in 0..<newHeadstamps.count {
                    let hs = newHeadstamps[i]
                    if hs.imageCount < maxCount && hs.imageCount > 0 {
                        let destDir = storage.getHeadstampDirectory(for: hs, in: newModel)
                        guard let existingFiles = try? FileManager.default.contentsOfDirectory(
                            at: destDir, includingPropertiesForKeys: nil
                        ).filter({ $0.pathExtension.lowercased() == "png" }) else { continue }

                        var currentCount = hs.imageCount
                        var fileIndex = 0
                        while currentCount < maxCount {
                            let sourceFile = existingFiles[fileIndex % existingFiles.count]
                            let destURL = destDir.appendingPathComponent("\(UUID().uuidString).png")
                            try? FileManager.default.copyItem(at: sourceFile, to: destURL)
                            currentCount += 1
                            fileIndex += 1
                        }
                        newHeadstamps[i].imageCount = currentCount
                    }
                }
            }

            // Step 4: Save the model
            await MainActor.run {
                progress = 0.95
                statusMessage = "Saving model..."
            }

            await MainActor.run {
                var finalModel = newModel
                finalModel.headstamps = newHeadstamps
                appState.models.append(finalModel)
                appState.saveData()

                // Track in wizard if active
                if appState.wizardState.isActive {
                    appState.wizardState.enhancedModelId = finalModel.id
                }

                progress = 1.0
                statusMessage = "Enhancement complete!"
                isProcessing = false
                dismiss()
            }
        }
    }

    /// Rotate a CGImage by the given angle in degrees.
    private static func rotateImage(_ image: CGImage, byDegrees degrees: Double) -> CGImage? {
        if degrees == 0 { return image }

        let radians = degrees * .pi / 180.0
        let width = image.width
        let height = image.height
        let size = CGSize(width: width, height: height)

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.translateBy(x: size.width / 2, y: size.height / 2)
        context.rotate(by: radians)
        context.translateBy(x: -size.width / 2, y: -size.height / 2)
        context.draw(image, in: CGRect(origin: .zero, size: size))

        return context.makeImage()
    }
}
