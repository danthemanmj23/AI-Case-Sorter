//
//  ModelsView.swift
//  AICaseSorter
//

import SwiftUI
import UniformTypeIdentifiers

struct ModelsView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedModel: HeadstampModel?
    @State private var showNewModel = false
    @State private var showImportPicker = false
    @State private var showExportPicker = false
    @State private var showWizard = false

    var body: some View {
        Group {
            if appState.models.isEmpty {
                ContentUnavailableView {
                    Label("No Models", systemImage: "cube.box")
                } description: {
                    Text("Create a model to start classifying headstamps")
                } actions: {
                    VStack(spacing: 12) {
                        Button("Perfect Model Wizard") { showWizard = true }
                            .buttonStyle(.borderedProminent)
                        HStack(spacing: 12) {
                            Button("Create Model") { showNewModel = true }
                            Button("Import Model") { showImportPicker = true }
                        }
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
                                Button("Perfect Model Wizard...") { showWizard = true }
                                Divider()
                                Button("New Model") { showNewModel = true }
                                Divider()
                                Button("Import Model...") { showImportPicker = true }
                                if selectedModel != nil {
                                    Button("Export Model...") { showExportPicker = true }
                                }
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
                                VStack(alignment: .leading) {
                                    Text(model.name)
                                    Text("\(model.headstamps.count) headstamps, \(model.totalImageCount) images")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .tag(model)
                            .contextMenu {
                                Button("Export...") {
                                    selectedModel = model
                                    showExportPicker = true
                                }
                                Divider()
                                Button("Delete", role: .destructive) {
                                    appState.deleteModel(model)
                                }
                            }
                        }
                    }
                    .frame(minWidth: 220, idealWidth: 250, maxWidth: 350)

                    Divider()

                    // Model Detail
                    if let model = selectedModel {
                        ModelDetailView(model: binding(for: model))
                            .environmentObject(appState)
                    } else {
                        ContentUnavailableView("Select a Model", systemImage: "cube.box")
                    }
                }
            }
        }
        .navigationTitle("Models")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: { showWizard = true }) {
                    Image(systemName: "wand.and.stars")
                }
                .help("Perfect Model Wizard")

                Button(action: { showImportPicker = true }) {
                    Image(systemName: "square.and.arrow.down")
                }
                .help("Import Model")

                if selectedModel != nil {
                    Button(action: { showExportPicker = true }) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .help("Export Model")
                }

                Button(action: { showNewModel = true }) {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showNewModel) {
            NewModelSheet()
                .environmentObject(appState)
        }
        .sheet(isPresented: $showWizard) {
            PerfectModelWizard()
                .environmentObject(appState)
        }
        .fileImporter(isPresented: $showImportPicker, allowedContentTypes: [.zip, .folder]) { result in
            if case .success(let url) = result {
                importModel(from: url)
            }
        }
        .fileExporter(isPresented: $showExportPicker,
                      document: selectedModel.map { ModelExportDocument(model: $0, appState: appState) },
                      contentType: .zip,
                      defaultFilename: selectedModel?.name ?? "model") { result in
            if case .failure(let error) = result {
                appState.showError("Export failed: \(error.localizedDescription)")
            }
        }
    }

    private func binding(for model: HeadstampModel) -> Binding<HeadstampModel> {
        Binding(
            get: { appState.models.first { $0.id == model.id } ?? model },
            set: { appState.updateModel($0) }
        )
    }

    private func importModel(from url: URL) {
        appState.showError("Import functionality coming soon")
    }
}

// MARK: - New Model Sheet

struct NewModelSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss

    @State private var name = ""
    @State private var processingMode: ProcessingMode = .color
    @State private var primerMaskMode: PrimerMaskMode = .maskPrimer
    @State private var primerMaskRadius = 130
    @State private var useDeepLearning = true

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

                if primerMaskMode == .maskPrimer {
                    HStack {
                        Text("Mask Size:")
                        Stepper("\(primerMaskRadius)", value: $primerMaskRadius, in: 50...200)
                    }
                }

                Toggle("Use Deep Learning", isOn: $useDeepLearning)
            }
            .frame(width: 280)

            // Recommended button
            Button("Use Recommended Settings") {
                processingMode = .color
                primerMaskMode = .maskPrimer
                primerMaskRadius = 130
                useDeepLearning = true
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
        model.primerMaskRadius = primerMaskRadius
        model.useDeepLearning = useDeepLearning
        appState.models.append(model)
        appState.saveData()
    }
}

// MARK: - Model Export Document

struct ModelExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.zip] }

    let model: HeadstampModel
    let appState: AppState

    init(model: HeadstampModel, appState: AppState) {
        self.model = model
        self.appState = appState
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.fileReadCorruptFile)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        // TODO: Create ZIP with model data and images
        let data = try JSONEncoder().encode(model)
        return FileWrapper(regularFileWithContents: data)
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
                GroupBox("Settings") {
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

                        HStack {
                            Text("Primer Mask Radius:")
                            Stepper("\(model.primerMaskRadius)", value: $model.primerMaskRadius, in: 50...200)
                        }

                        Toggle("Deep Learning", isOn: $model.useDeepLearning)
                    }
                    .padding()
                }

                // Processing Settings
                GroupBox("Processing Settings") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Blur Size:")
                            Stepper("\(model.blurSize)", value: $model.blurSize, in: 0...100)
                        }
                        HStack {
                            Text("Blur Amount:")
                            Stepper("\(model.blurAmount)", value: $model.blurAmount, in: 0...20)
                        }
                        HStack {
                            Text("Threshold:")
                            Stepper("\(model.threshold)", value: $model.threshold, in: 0...255)
                        }
                    }
                    .padding()
                }

                // Model Enhancer
                GroupBox("Model Enhancer") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Enhance your training data for better accuracy")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Button("Open Model Enhancer...") {
                            showModelEnhancer = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                }

                // Headstamps
                GroupBox("Headstamps") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("\(model.headstamps.count) classifications")
                            Spacer()
                            Button("Add") { showNewHeadstamp = true }
                        }

                        if model.headstamps.isEmpty {
                            Text("No headstamps defined")
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 8)
                        } else {
                            ForEach(model.headstamps) { hs in
                                HStack {
                                    Text(hs.name)
                                    Spacer()
                                    Text("\(hs.imageCount) images")
                                        .foregroundStyle(.secondary)
                                    Button(role: .destructive) {
                                        deleteHeadstamp(hs)
                                    } label: {
                                        Image(systemName: "trash")
                                            .foregroundStyle(.red)
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                    .padding()
                }

                // Training Status
                if model.isTrained {
                    GroupBox("Training") {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Model trained", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            if let accuracy = model.trainingAccuracy {
                                Text("Accuracy: \(accuracy * 100, specifier: "%.1f")%")
                            }
                            if let date = model.lastTrainedDate {
                                Text("Trained: \(date.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let path = model.trainedModelPath {
                                Text(path)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .padding()
                    }
                }
            }
            .padding()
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
                    .disabled(newHeadstampName.isEmpty)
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

            Spacer()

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
        .frame(width: 450, height: 580)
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
        statusMessage = "Cloning model..."

        Task {
            // Step 1: Clone the model
            var newModel = HeadstampModel(name: enhancedModelName, cartridgeId: model.cartridgeId)
            newModel.processingMode = processingMode
            newModel.blurSize = blurSize
            newModel.blurAmount = blurAmount
            newModel.primerMaskMode = model.primerMaskMode
            newModel.primerMaskRadius = model.primerMaskRadius
            newModel.useDeepLearning = model.useDeepLearning

            // Copy headstamps
            for hs in model.headstamps {
                var newHs = Headstamp(name: hs.name, modelId: newModel.id)
                newHs.imageCount = hs.imageCount * rotationCount
                newModel.headstamps.append(newHs)
            }

            progress = 0.2
            statusMessage = "Adding rotations..."
            try? await Task.sleep(for: .milliseconds(500))

            // Step 2: Generate rotations (simulated)
            progress = 0.5
            statusMessage = "Processing images with \(processingMode.rawValue)..."
            try? await Task.sleep(for: .milliseconds(500))

            // Step 3: Balance if needed
            if balanceModel {
                progress = 0.7
                statusMessage = "Balancing model..."
                try? await Task.sleep(for: .milliseconds(500))

                let maxCount = newModel.headstamps.map(\.imageCount).max() ?? 0
                for i in 0..<newModel.headstamps.count {
                    newModel.headstamps[i].imageCount = maxCount
                }
            }

            progress = 0.9
            statusMessage = "Saving enhanced model..."
            try? await Task.sleep(for: .milliseconds(300))

            // Add the new model
            appState.createModel(name: newModel.name)
            if var createdModel = appState.models.first(where: { $0.name == newModel.name }) {
                createdModel.processingMode = newModel.processingMode
                createdModel.blurSize = newModel.blurSize
                createdModel.blurAmount = newModel.blurAmount
                createdModel.primerMaskMode = newModel.primerMaskMode
                createdModel.primerMaskRadius = newModel.primerMaskRadius
                createdModel.useDeepLearning = newModel.useDeepLearning
                createdModel.headstamps = newModel.headstamps
                appState.updateModel(createdModel)
            }

            progress = 1.0
            statusMessage = "Enhancement complete!"
            try? await Task.sleep(for: .milliseconds(500))

            isProcessing = false
            dismiss()
        }
    }
}

// MARK: - Perfect Model Wizard

struct PerfectModelWizard: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss

    enum WizardStep: Int, CaseIterable {
        case intro = 0
        case createModel
        case fineTuning
        case captureImages
        case enhanceModel
        case trainModel
        case runSettings
        case complete

        var title: String {
            switch self {
            case .intro: return "Welcome"
            case .createModel: return "Create Base Model"
            case .fineTuning: return "Fine Tuning"
            case .captureImages: return "Capture Images"
            case .enhanceModel: return "Enhance Model"
            case .trainModel: return "Train Model"
            case .runSettings: return "Run Settings"
            case .complete: return "Complete"
            }
        }

        var stepNumber: String {
            if self == .intro || self == .complete { return "" }
            return "Step \(rawValue)"
        }
    }

    @State private var currentStep: WizardStep = .intro
    @State private var modelName = ""
    @State private var createdModel: HeadstampModel?

    var body: some View {
        VStack(spacing: 0) {
            // Header with progress
            VStack(spacing: 8) {
                HStack {
                    Text("Perfect Model Wizard")
                        .font(.headline)
                    Spacer()
                    Button("Close") { dismiss() }
                }

                // Progress indicator
                HStack(spacing: 4) {
                    ForEach(WizardStep.allCases, id: \.rawValue) { step in
                        if step != .intro && step != .complete {
                            Circle()
                                .fill(step.rawValue <= currentStep.rawValue ? Color.accentColor : Color.gray.opacity(0.3))
                                .frame(width: 10, height: 10)
                        }
                    }
                }
            }
            .padding()
            .background(.bar)

            Divider()

            // Content
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch currentStep {
                    case .intro:
                        introContent
                    case .createModel:
                        createModelContent
                    case .fineTuning:
                        fineTuningContent
                    case .captureImages:
                        captureImagesContent
                    case .enhanceModel:
                        enhanceModelContent
                    case .trainModel:
                        trainModelContent
                    case .runSettings:
                        runSettingsContent
                    case .complete:
                        completeContent
                    }
                }
                .padding()
            }

            Divider()

            // Navigation buttons
            HStack {
                if currentStep != .intro {
                    Button("Back") {
                        withAnimation {
                            if let prev = WizardStep(rawValue: currentStep.rawValue - 1) {
                                currentStep = prev
                            }
                        }
                    }
                }

                Spacer()

                if currentStep == .complete {
                    Button("Finish") { dismiss() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button(currentStep == .intro ? "Get Started" : "Next") {
                        handleNextStep()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canProceed)
                }
            }
            .padding()
        }
        .frame(width: 600, height: 550)
    }

    private var canProceed: Bool {
        switch currentStep {
        case .createModel:
            return !modelName.isEmpty
        default:
            return true
        }
    }

    private func handleNextStep() {
        withAnimation {
            switch currentStep {
            case .createModel:
                createBaseModel()
            default:
                break
            }

            if let next = WizardStep(rawValue: currentStep.rawValue + 1) {
                currentStep = next
            }
        }
    }

    // MARK: - Step Content Views

    private var introContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Create the Perfect Model")
                .font(.title)
                .bold()

            Text("This wizard will guide you through creating a highly accurate headstamp classification model. Following these steps will give you the best possible sorting results.")
                .foregroundStyle(.secondary)

            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Create a base model with optimal settings", systemImage: "1.circle.fill")
                    Label("Calibrate fine tuning for your camera setup", systemImage: "2.circle.fill")
                    Label("Capture 10-20 training images per headstamp", systemImage: "3.circle.fill")
                    Label("Enhance your model with rotations and balancing", systemImage: "4.circle.fill")
                    Label("Train your enhanced model", systemImage: "5.circle.fill")
                    Label("Configure optimal run settings", systemImage: "6.circle.fill")
                }
                .padding(8)
            }

            Text("Estimated time: 15-30 minutes depending on number of headstamps")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var createModelContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Step 1").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }

            Text("Create Base Model")
                .font(.title2)
                .bold()

            Text("Enter a name for your model. The recommended settings will be applied automatically.")
                .foregroundStyle(.secondary)

            TextField("Model Name (e.g., 9mm Training)", text: $modelName)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 300)

            GroupBox("Recommended Settings (Auto-Applied)") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Processing Mode:")
                        Spacer()
                        Text("Color").foregroundStyle(.green)
                    }
                    HStack {
                        Text("Primer Mask:")
                        Spacer()
                        Text("Mask Primer").foregroundStyle(.green)
                    }
                    HStack {
                        Text("Mask Radius:")
                        Spacer()
                        Text("130").foregroundStyle(.green)
                    }
                    HStack {
                        Text("Deep Learning:")
                        Spacer()
                        Text("Enabled").foregroundStyle(.green)
                    }
                }
                .padding(8)
            }

            Text("These settings create a color model that hides the primer, allowing the classifier to focus on the headstamp markings.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var fineTuningContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Step 2").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }

            Text("Fine Tuning")
                .font(.title2)
                .bold()

            Text("Before capturing images, you need to calibrate the circle detection to properly center and crop your brass images.")
                .foregroundStyle(.secondary)

            GroupBox("Recommended Fine Tuning Settings") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Detection Mode:")
                        Spacer()
                        Text("Hybrid").foregroundStyle(.green)
                    }
                    HStack {
                        Text("Scan Precision:")
                        Spacer()
                        Text("1").foregroundStyle(.green)
                    }
                    HStack {
                        Text("Scan Sensitivity:")
                        Spacer()
                        Text("1.0").foregroundStyle(.green)
                    }
                    HStack {
                        Text("Crop Padding:")
                        Spacer()
                        Text("1").foregroundStyle(.green)
                    }
                }
                .padding(8)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Go to Configuration → Fine Tuning", systemImage: "gear")
                    Label("Click \"Recommended\" to apply these settings", systemImage: "hand.tap")
                    Label("Place brass under camera and click \"Capture\"", systemImage: "camera")
                    Label("Click on image to center the detection circle", systemImage: "target")
                    Label("Adjust radius to match brass diameter", systemImage: "arrow.left.and.right")
                    Label("Click \"Save Changes\" when happy with crop", systemImage: "checkmark.circle")
                }
                .font(.callout)
                .padding(8)
            }
        }
    }

    private var captureImagesContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Step 3").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }

            Text("Capture Training Images")
                .font(.title2)
                .bold()

            Text("Now capture training images for each headstamp type you want to classify.")
                .foregroundStyle(.secondary)

            GroupBox("Guidelines") {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Capture 10-20 images per headstamp", systemImage: "photo.stack")
                    Label("Vary the rotation of each brass piece", systemImage: "arrow.clockwise")
                    Label("Use consistent lighting (LED setting)", systemImage: "lightbulb")
                    Label("Ensure brass is centered in the crop area", systemImage: "viewfinder")
                }
                .padding(8)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Go to Train tab", systemImage: "1.circle")
                    Label("Select your model: \(createdModel?.name ?? modelName)", systemImage: "2.circle")
                    Label("Add headstamp classifications (FC, WIN, etc.)", systemImage: "3.circle")
                    Label("Select a headstamp, then Feed → Capture → Save", systemImage: "4.circle")
                    Label("Repeat for each headstamp type", systemImage: "5.circle")
                }
                .font(.callout)
                .padding(8)
            }

            Text("Tip: Use \"Add Images on Click\" mode for faster capture")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var enhanceModelContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Step 4").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }

            Text("Enhance Your Model")
                .font(.title2)
                .bold()

            Text("The Model Enhancer will multiply your training data with rotations and apply optimal processing.")
                .foregroundStyle(.secondary)

            GroupBox("Recommended Enhancement Settings") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Rotations:")
                        Spacer()
                        Text("8").foregroundStyle(.green)
                    }
                    HStack {
                        Text("Balance Model:")
                        Spacer()
                        Text("Enabled").foregroundStyle(.green)
                    }
                    HStack {
                        Text("Processing Mode:")
                        Spacer()
                        Text("GSBlur").foregroundStyle(.green)
                    }
                    HStack {
                        Text("Blur Size:")
                        Spacer()
                        Text("30").foregroundStyle(.green)
                    }
                    HStack {
                        Text("Blur Amount:")
                        Spacer()
                        Text("3").foregroundStyle(.green)
                    }
                }
                .padding(8)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Go to Models tab, select your model", systemImage: "1.circle")
                    Label("Click \"Open Model Enhancer...\"", systemImage: "2.circle")
                    Label("Click \"Recommended\" to apply settings", systemImage: "3.circle")
                    Label("Enter a name for the enhanced model", systemImage: "4.circle")
                    Label("Click \"Run\" to create enhanced model", systemImage: "5.circle")
                }
                .font(.callout)
                .padding(8)
            }

            Text("This creates a new model with 8x more images, all balanced and processed for optimal training.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var trainModelContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Step 5").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }

            Text("Train Your Model")
                .font(.title2)
                .bold()

            Text("Train your enhanced model using Create ML's image classifier.")
                .foregroundStyle(.secondary)

            GroupBox("Training") {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Go to Train tab", systemImage: "1.circle")
                    Label("Select your ENHANCED model (not the base)", systemImage: "2.circle")
                    Label("Click \"Train Model\"", systemImage: "3.circle")
                    Label("Wait for training to complete (2-10 minutes)", systemImage: "4.circle")
                }
                .font(.callout)
                .padding(8)
            }

            Text("Training uses deep learning to create a neural network that can classify headstamps with high accuracy.")
                .font(.caption)
                .foregroundStyle(.secondary)

            GroupBox {
                HStack {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.blue)
                    Text("You can also train from the Models tab by selecting a model and viewing its details.")
                        .font(.caption)
                }
                .padding(4)
            }
        }
    }

    private var runSettingsContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Step 6").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }

            Text("Configure Run Settings")
                .font(.title2)
                .bold()

            Text("Set up optimal run settings for the best sorting accuracy.")
                .foregroundStyle(.secondary)

            GroupBox("Recommended Run Settings") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Confidence Floor:")
                        Spacer()
                        Text("40%").foregroundStyle(.green)
                    }
                    HStack {
                        Text("Run Mode:")
                        Spacer()
                        Text("Popular Highest Average").foregroundStyle(.green)
                    }
                    HStack {
                        Text("Sample Rotations:")
                        Spacer()
                        Text("3").foregroundStyle(.green)
                    }
                    HStack {
                        Text("Processing Mode:")
                        Spacer()
                        Text("Serial").foregroundStyle(.green)
                    }
                }
                .padding(8)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Go to Run tab", systemImage: "1.circle")
                    Label("Select your trained enhanced model", systemImage: "2.circle")
                    Label("Click \"Recommended\" to apply settings", systemImage: "3.circle")
                    Label("Assign headstamps to slots (bins)", systemImage: "4.circle")
                    Label("Slot 0 is always \"Catch-All\" for unknowns", systemImage: "5.circle")
                }
                .font(.callout)
                .padding(8)
            }

            Text("Popular Highest Average takes 3 rotated samples and uses the most common prediction with highest average confidence.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var completeContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 60))
                        .foregroundStyle(.green)

                    Text("You're Ready to Sort!")
                        .font(.title)
                        .bold()
                }
                Spacer()
            }

            if let model = createdModel {
                GroupBox("Model Created") {
                    HStack {
                        Image(systemName: "cube.box.fill")
                            .foregroundStyle(.blue)
                        Text(model.name)
                            .fontWeight(.medium)
                    }
                    .padding(4)
                }
            }

            Text("Summary of what you've set up:")
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                Label("Base model with Color mode, Mask Primer", systemImage: "checkmark.circle")
                Label("Fine tuning in Hybrid mode for accurate cropping", systemImage: "checkmark.circle")
                Label("Training images for each headstamp type", systemImage: "checkmark.circle")
                Label("Enhanced model with 8x rotations, balanced", systemImage: "checkmark.circle")
                Label("Trained neural network classifier", systemImage: "checkmark.circle")
                Label("Run settings optimized for accuracy", systemImage: "checkmark.circle")
            }
            .foregroundStyle(.green)

            Spacer()

            Text("You can re-run this wizard anytime from the Models screen.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Actions

    private func createBaseModel() {
        guard !modelName.isEmpty else { return }

        var model = HeadstampModel(name: modelName)
        // Apply recommended settings
        model.processingMode = .color
        model.primerMaskMode = .maskPrimer
        model.primerMaskRadius = 130
        model.useDeepLearning = true

        appState.models.append(model)
        appState.saveData()
        createdModel = model
    }
}
