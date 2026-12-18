//
//  ModelsView.swift
//  AICaseSorter
//

import SorterKit
import SwiftUI

struct ModelsView: View {
    @EnvironmentObject var appState: AppState
    @State private var modelToDelete: HeadstampModel?

    var body: some View {
        Group {
            if appState.models.isEmpty {
                ContentUnavailableView {
                    Label("No Models", systemImage: "cube.box")
                } description: {
                    Text("Create a model to start classifying headstamps")
                } actions: {
                    Button("New Model…") { appState.showNewModel = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                HStack(spacing: 0) {
                    // Model List
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text("Models").font(.headline)
                            Spacer()
                            Button(action: { appState.showNewModel = true }) {
                                Image(systemName: "plus")
                            }
                            .help("New Model (⌘N)")
                        }
                        .padding()

                        List(appState.models, selection: $appState.selectedModel) { model in
                            HStack {
                                Image(systemName: model.isTrained ? "brain.fill" : "brain")
                                    .foregroundStyle(model.isTrained ? .blue : .secondary)
                                    .help(model.isTrained ? "Trained" : "Not trained yet")
                                    .frame(width: 20)
                                VStack(alignment: .leading) {
                                    Text(model.name)
                                    let ready = model.headstamps.filter { $0.imageCount >= AppState.readyCount }.count
                                    Text("\(model.totalImageCount) photos · \(ready) of \(model.headstamps.count) ready")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 2)
                            .tag(model)
                            .contextMenu {
                                Button("Delete…", role: .destructive) { modelToDelete = model }
                            }
                        }
                    }
                    .frame(minWidth: 240, idealWidth: 260, maxWidth: 350)

                    Divider()

                    // Model Detail — always the live model; a deleted model's stale copy is never shown.
                    if let id = appState.selectedModel?.id, let model = appState.models.first(where: { $0.id == id }) {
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
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { modelToDelete != nil },
                                                              set: { if !$0 { modelToDelete = nil } })) {
            Button("Delete Model and Photos", role: .destructive) {
                if let m = modelToDelete { appState.deleteModel(m) }
                modelToDelete = nil
            }
        } message: {
            Text("This permanently deletes \(modelToDelete?.totalImageCount ?? 0) photos and the trained model.")
        }
    }

    private var deleteTitle: String {
        guard let m = modelToDelete else { return "Delete model?" }
        if appState.runEngine.phase.isActive && appState.selectedModel?.id == m.id { return "Stop the run before deleting \(m.name)." }
        return "Delete “\(m.name)”?"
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

    var body: some View {
        VStack(spacing: 20) {
            Text("New Model").font(.headline)

            VStack(alignment: .leading, spacing: 12) {
                TextField("Model Name (e.g. .223 or 9mm)", text: $name)
                    .textFieldStyle(.roundedBorder)
                if let duplicate {
                    Text("A model named “\(duplicate.name)” already exists.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text("One model per caliber. Calibration and image processing are set in Setup and can change later with just a retrain.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 300)

            HStack {
                Button("Cancel") { dismiss() }
                Button("Create") {
                    createModel()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || duplicate != nil)
            }
        }
        .padding()
        .frame(width: 380)
    }

    private var duplicate: HeadstampModel? {
        func key(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }) }
        let k = key(name)
        return k.isEmpty ? nil : appState.models.first { key($0.name) == k }
    }

    private func createModel() {
        let model = HeadstampModel(name: name.trimmingCharacters(in: .whitespaces))
        appState.models.append(model)
        appState.saveData()
        appState.selectedModel = model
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
                // Progress (read-only; the toolbar's Next step is the first unfinished item)
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(appState.progress(for: model)) { step in
                            HStack(spacing: 8) {
                                Image(systemName: step.done ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(step.done ? .blue : .secondary)
                                Text(step.title).fontWeight(step.done ? .regular : .medium)
                                Text(step.detail).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                if !step.done {
                                    Button("Go") {
                                        appState.selectedModel = model
                                        appState.navigation = step.destination
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                } label: {
                    Label("Progress", systemImage: "list.bullet.clipboard")
                        .font(.headline)
                }

                // Model Settings
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        TextField("Name", text: $model.name)
                            .textFieldStyle(.roundedBorder)

                        if model.isV2 {
                            LabeledContent("Pipeline") {
                                Text("v2 · located rim, raw crops").foregroundStyle(.secondary)
                            }
                            LabeledContent("Calibration") {
                                if let cal = model.calibration {
                                    Text(String(format: "Rim %.1f px (±%.1f), %d cases", cal.rimRadius, cal.rimMAD, cal.samples))
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("Learning… \(model.calibrationSamples.count)/\(Calibrator.samplesNeeded) captures")
                                        .foregroundStyle(.orange)
                                }
                            }
                            if model.needsRetrainForRender {
                                Label("Processing changed since training — retrain to apply", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.caption).foregroundStyle(.orange)
                            }
                            HStack {
                                Text("Detection, calibration and image processing are in Setup; changing processing only needs a retrain.")
                                Spacer()
                                Button("Open Setup") { appState.navigation = .setup }.controlSize(.small)
                            }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                        LabeledContent("Pipeline") {
                            Text("Legacy (fixed crop)").foregroundStyle(.orange)
                        }
                        Picker("Processing", selection: $model.processingMode) {
                            ForEach(ProcessingMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .disabled(model.totalImageCount > 0)

                        Picker("Primer Mask", selection: $model.primerMaskMode) {
                            ForEach(PrimerMaskMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .disabled(model.totalImageCount > 0)

                        if model.totalImageCount > 0 {
                            Text("Locked: this model's images were captured with these settings, and Train and Run use the same ones. Change them in Setup only before capturing.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        }
                    }
                } label: {
                    Label("Settings", systemImage: "gearshape")
                        .font(.headline)
                }

                if !model.isV2 {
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
                                HeadstampCard(headstamp: hs,
                                              others: model.headstamps.filter { $0.id != hs.id }
                                                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending },
                                              onRename: { renaming = hs; renameText = hs.name },
                                              onMerge: { target in mergePending = (hs, target) },
                                              onDelete: { headstampToDelete = hs })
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
                                if let accuracy = model.validationAccuracy {
                                    Text("Validation accuracy: \(accuracy * 100, specifier: "%.1f")%")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                } else if let accuracy = model.trainingAccuracy {
                                    Text("Training accuracy: \(accuracy * 100, specifier: "%.1f")%")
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
                            if let url = appState.storage.trainedModelURL(for: model) {
                                Text(url.path)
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
        .sheet(item: $renaming) { hs in
            VStack(alignment: .leading, spacing: 12) {
                Text("Rename “\(hs.name)”").font(.headline)
                TextField("Name", text: $renameText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitRename(hs) }
                if let renameError {
                    Text(renameError).font(.caption).foregroundStyle(.orange)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { renaming = nil; renameError = nil }
                    Button("Rename") { commitRename(hs) }
                        .buttonStyle(.borderedProminent)
                        .disabled(renameText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding()
            .frame(width: 360)
        }
        .confirmationDialog(mergeTitle, isPresented: Binding(get: { mergePending != nil },
                                                             set: { if !$0 { mergePending = nil } })) {
            Button("Merge") {
                if let m = mergePending { appState.mergeHeadstamp(m.source.id, into: m.target.id) }
                mergePending = nil
            }
        } message: {
            Text("Moves \(mergePending?.source.imageCount ?? 0) photos into “\(mergePending?.target.name ?? "")” and removes “\(mergePending?.source.name ?? "")”. Retrain afterwards.")
        }
        .confirmationDialog("Delete “\(headstampToDelete?.name ?? "")”?",
                            isPresented: Binding(get: { headstampToDelete != nil },
                                                 set: { if !$0 { headstampToDelete = nil } })) {
            Button("Delete and Move Photos to Trash", role: .destructive) {
                if let hs = headstampToDelete { appState.deleteHeadstamp(hs.id) }
                headstampToDelete = nil
            }
        } message: {
            Text("Its \(headstampToDelete?.imageCount ?? 0) photos go to the Trash (recoverable).")
        }
    }

    private var mergeTitle: String {
        guard let m = mergePending else { return "Merge?" }
        return "Merge “\(m.source.name)” into “\(m.target.name)”?"
    }

    private func commitRename(_ hs: Headstamp) {
        if let error = appState.renameHeadstamp(hs.id, to: renameText) {
            renameError = error
        } else {
            renaming = nil
            renameError = nil
        }
    }

    @State var renaming: Headstamp?
    @State var renameText = ""
    @State var renameError: String?
    @State var mergePending: (source: Headstamp, target: Headstamp)?
    @State var headstampToDelete: Headstamp?
}

// MARK: - Headstamp Card

struct HeadstampCard: View {
    let headstamp: Headstamp
    let others: [Headstamp]
    let onRename: () -> Void
    let onMerge: (Headstamp) -> Void
    let onDelete: () -> Void

    private var fillFraction: Double {
        min(Double(headstamp.imageCount) / Double(AppState.readyCount), 1.0)
    }

    private var color: Color {
        if headstamp.imageCount >= AppState.readyCount { return .blue }
        if headstamp.imageCount < AppState.minimumCount { return .orange }
        return .secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(headstamp.name)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Spacer()
                if let bin = headstamp.slotAssignment {
                    Text("Bin \(bin)")
                        .font(.caption2)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.blue.opacity(0.12), in: Capsule())
                }
                Menu {
                    Button("Rename…", action: onRename)
                    Menu("Merge into") {
                        ForEach(others) { other in
                            Button(other.name) { onMerge(other) }
                        }
                    }
                    .disabled(others.isEmpty)
                    Divider()
                    Button("Delete…", role: .destructive, action: onDelete)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            Text("\(headstamp.imageCount) photos\(headstamp.imageCount >= AppState.readyCount ? " ✓" : "")")
                .font(.caption)
                .foregroundStyle(color)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.secondary.opacity(0.15))
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color == .secondary ? Color.accentColor : color)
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
        .contextMenu {
            Button("Rename…", action: onRename)
            Button("Delete…", role: .destructive, action: onDelete)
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

                    Text("Enhanced copies keep \(model.name)'s processing (\(model.processingMode.rawValue)); images are rotated, not reprocessed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
                // Images are copied/rotated, never reprocessed, so the copy must keep
                // the source model's processing settings.
                m.processing = model.processing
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

                progress = 1.0
                statusMessage = "Enhancement complete!"
                isProcessing = false
                dismiss()
            }
        }
    }

    /// Rotate a CGImage by the given angle in degrees.
    nonisolated private static func rotateImage(_ image: CGImage, byDegrees degrees: Double) -> CGImage? {
        ImageProcessor.rotate(image, degrees: degrees)
    }
}
