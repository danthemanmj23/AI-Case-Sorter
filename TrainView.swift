//
//  TrainView.swift
//  AICaseSorter
//

import SorterKit
import SwiftUI

struct TrainView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedHeadstamp: Headstamp?
    /// Session counts survive relaunches until you reset them (right-click the Session badge).
    @AppStorage("trainSessionCounts") private var sessionJSON = "{}"
    @State private var showSessionStats = false
    @State private var newHeadstampName = ""
    @State private var lastPrediction: (String, Double)?
    @State private var processedImage: CGImage?
    @State private var feedBatchCount = 10
    @State private var detectedCircle: (x: Double, y: Double, radius: Double)?
    @State private var noCaseDetected = false
    @State private var lastRawFrame: CGImage?
    /// v2: the analyzed capture behind `processedImage`.
    @State private var lastCapture: CaseCapture?
    @AppStorage("trainShowFullFrame") private var showFullFrame = false
    @State private var captureNote: String?
    @State private var isPredicting = false
    /// Recent saves (newest last) so a too-quick Save & Next can be relabeled or undone.
    @State private var recentSaves: [(url: URL, headstampID: UUID, name: String)] = []
    @State private var isBusy = false

    var body: some View {
        VStack(spacing: 0) {
            // Top model bar — full width
            HStack(spacing: 12) {
                if let m = appState.selectedModel {
                    Text(m.name).fontWeight(.semibold)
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
                    HStack(spacing: 0) {
                        // Camera, zoomed to the case
                        VStack(spacing: 4) {
                            HStack {
                                Text("Camera")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Toggle("Full frame", isOn: $showFullFrame)
                                    .toggleStyle(.checkbox)
                                    .controlSize(.small)
                            }
                            .padding(.horizontal, 8)
                            .padding(.top, 4)

                            if let frame = appState.camera.currentFrame {
                                CaseCameraView(
                                    frame: frame,
                                    circle: liveCircle,
                                    zoomToCase: !showFullFrame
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
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black)

                        Divider()

                        // What the model sees
                        VStack(spacing: 4) {
                            Text("What the model sees")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 8)
                                .padding(.top, 4)

                            if let img = processedImage {
                                Image(decorative: img, scale: 1.0)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .overlay(alignment: .bottom) {
                                        if let note = captureNote {
                                            Label(note, systemImage: "exclamationmark.triangle.fill")
                                                .font(.caption)
                                                .padding(6)
                                                .background(.orange.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
                                                .foregroundStyle(.white)
                                                .padding(8)
                                        }
                                    }
                            } else if noCaseDetected {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.orange.opacity(0.15))
                                    .overlay {
                                        Text("No case detected — check the pocket, or the detection in Setup")
                                            .foregroundStyle(.orange)
                                    }
                            } else {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.gray.opacity(0.2))
                                    .overlay {
                                        Text("No processed image")
                                            .foregroundStyle(.secondary)
                                    }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                        Text("Start the camera in Setup.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 250)
                        Button("Go to Setup") { appState.navigation = .setup }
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
                        // Label: which headstamp the case under the camera is
                        GroupBox {
                            VStack(alignment: .leading, spacing: 8) {
                                Picker("Headstamp", selection: $selectedHeadstamp) {
                                    Text("Choose a headstamp…").tag(nil as Headstamp?)
                                    if let m = appState.selectedModel {
                                        ForEach(m.headstamps.sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })) { hs in
                                            Text("\(hs.name) (\(hs.imageCount))\(hs.imageCount >= Self.readyCount ? " ✓" : "")").tag(hs as Headstamp?)
                                        }
                                    }
                                }
                                .labelsHidden()

                                TextField("…or type a new headstamp name", text: $newHeadstampName)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .onSubmit {
                                        if canSave { saveAndNext() }
                                    }

                                if !newHeadstampName.isEmpty {
                                    if let model = appState.selectedModel,
                                       let existing = Self.existingHeadstamp(matching: newHeadstampName, in: model) {
                                        Text("Will save to existing '\(existing.name)'")
                                            .font(.caption2)
                                            .foregroundStyle(.blue)
                                    } else {
                                        Text("Will create '\(newHeadstampName.trimmingCharacters(in: .whitespaces))' and save to it")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }

                                if isPredicting {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text("Model is guessing…").font(.caption).foregroundStyle(.secondary)
                                    }
                                } else if let (classification, confidence) = lastPrediction {
                                    HStack(spacing: 6) {
                                        Image(systemName: "sparkles").foregroundStyle(.blue)
                                        Text("Model's guess: \(classification)").font(.caption)
                                        Spacer()
                                        Text("\(Int(confidence * 100))%")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(confidence >= 0.5 ? .blue : .orange)
                                    }
                                    .help("Pre-selected above — check it, then Save & Next")
                                }
                            }
                        } label: {
                            Label("Label", systemImage: "tag")
                                .font(.subheadline.weight(.medium))
                        }

                        // Capture actions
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
                                    .help("Save this photo under the chosen headstamp and feed the next case (⏎)")
                                    .background {
                                        // ⌘Z undoes the last save even when the strip isn't focused.
                                        Button("") { undoLastSave() }
                                            .keyboardShortcut("z", modifiers: .command)
                                            .opacity(0)
                                            .disabled(recentSaves.isEmpty)
                                    }

                                    Button {
                                        skip()
                                    } label: {
                                        Label("Skip", systemImage: "forward.fill")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.regular)
                                    .disabled(!appState.serial.connectionState.isConnected)
                                    .help("Don't save; feed the next case (to the catch-all)")
                                }

                                HStack(spacing: 8) {
                                    Button {
                                        Task { await captureImage() }
                                    } label: {
                                        Label("Re-capture", systemImage: "camera.rotate")
                                    }
                                    .controlSize(.small)
                                    .disabled(!appState.camera.isCapturing || isBusy)
                                    .help("Take the photo again without feeding")

                                    Spacer()

                                    Menu {
                                        ForEach([5, 10, 25, 50], id: \.self) { n in
                                            Button("Feed \(n) cases") { feedBatch(n) }
                                        }
                                    } label: {
                                        Label("Feed several", systemImage: "forward.end.alt")
                                    }
                                    .menuStyle(.borderlessButton)
                                    .fixedSize()
                                    .controlSize(.small)
                                    .disabled(!appState.serial.connectionState.isConnected || isBusy)
                                    .help("Feed cases to the catch-all without photographing them")
                                }

                                if let last = recentSaves.last {
                                    HStack(spacing: 6) {
                                        Image(systemName: "checkmark.circle").foregroundStyle(.blue)
                                        Text("Saved to \(last.name)").font(.caption).lineLimit(1)
                                        Spacer()
                                        Menu("Change label") {
                                            if let model = appState.selectedModel {
                                                ForEach(model.headstamps.filter { $0.id != last.headstampID }
                                                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) { hs in
                                                    Button(hs.name) { relabelLastSave(to: hs) }
                                                }
                                            }
                                        }
                                        .menuStyle(.borderlessButton)
                                        .fixedSize()
                                        .controlSize(.small)
                                        .help("The last photo was saved under the wrong headstamp — move it")
                                        Button("Undo") { undoLastSave() }
                                            .controlSize(.small)
                                            .help("Remove the last saved photo (it goes to the Trash) — ⌘Z")
                                    }
                                }

                                if appState.serial.waitingForBrass {
                                    Label("Waiting for brass", systemImage: "hourglass")
                                        .foregroundStyle(.orange)
                                        .font(.caption)
                                }
                            }
                        } label: {
                            Label("Capture", systemImage: "camera")
                                .font(.subheadline.weight(.medium))
                        }

                        // Image Counts
                        if let model = appState.selectedModel, !model.headstamps.isEmpty {
                            HeadstampCountsBox(model: model, selectedID: selectedHeadstamp?.id) { selectedHeadstamp = $0 }
                        }

                        TrainingBox()
                    }
                    .padding(12)
                }
                .frame(width: 320)
            }

            Divider()

            // Bottom options bar
            HStack(spacing: 20) {
                Toggle("Pre-select the model's guess", isOn: Binding(
                    get: { !appState.trainConfig.skipPrediction },
                    set: { appState.trainConfig.skipPrediction = !$0 }))
                    .toggleStyle(.checkbox)
                    .help("After each capture, select the trained model's guess so you only confirm or correct it")

                Toggle("Sort While Training", isOn: $appState.trainConfig.sortWhileTraining)
                    .toggleStyle(.checkbox)
                    .help("Save & Next sends each case to its headstamp's bin (one feed later). Skip and Feed go to the catch-all.")

                Spacer()

                Button {
                    showSessionStats.toggle()
                } label: {
                    Text("Session: \(capturedCount) captured")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $showSessionStats, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 8) {
                        SessionStatsView(sessionCounts: sessionCounts, totalCount: capturedCount)
                        Button("Reset Session") { sessionJSON = "{}"; showSessionStats = false }
                            .disabled(capturedCount == 0)
                    }
                    .padding(.bottom, 8)
                }
                .help("Photos saved this session (kept across relaunches). Click for the breakdown or to reset.")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .navigationTitle("Train")
        .onAppear { appState.processedPreview.start(appState) }
        .onDisappear { appState.processedPreview.stop() }
        .onChange(of: appState.selectedModel) { _, _ in
            selectedHeadstamp = nil
            processedImage = nil
            noCaseDetected = false
        }
    }

    private func rememberSave(_ url: URL, _ headstamp: Headstamp) {
        recentSaves.append((url, headstamp.id, headstamp.name))
        if recentSaves.count > 20 { recentSaves.removeFirst(recentSaves.count - 20) }
    }

    /// Moves the most recent saved photo to the Trash and recounts.
    private func undoLastSave() {
        guard let last = recentSaves.popLast(), let model = appState.selectedModel else { return }
        try? FileManager.default.trashItem(at: last.url, resultingItemURL: nil)
        appState.updateModel(appState.storage.reconcileImageCounts(model))
        adjustSession(last.name, by: -1)
    }

    /// Moves the most recent saved photo to a different headstamp and recounts.
    private func relabelLastSave(to target: Headstamp) {
        guard let last = recentSaves.last, let model = appState.selectedModel,
              let newURL = appState.storage.moveImage(at: last.url, toHeadstamp: target, in: model) else { return }
        recentSaves.removeLast()
        recentSaves.append((newURL, target.id, target.name))
        appState.updateModel(appState.storage.reconcileImageCounts(model))
        adjustSession(last.name, by: -1)
        adjustSession(target.name, by: 1)
    }

    private func adjustSession(_ name: String, by delta: Int) {
        var counts = sessionCounts
        counts[name] = max(0, (counts[name] ?? 0) + delta)
        if counts[name] == 0 { counts.removeValue(forKey: name) }
        if let data = try? JSONEncoder().encode(counts), let json = String(data: data, encoding: .utf8) { sessionJSON = json }
    }

    /// Matches a typed name to an existing headstamp ignoring case, spaces and punctuation, so
    /// "gfl 223", "GFL223" and "G.F.L 223" are the same headstamp (duplicates confuse training).
    static func existingHeadstamp(matching name: String, in model: HeadstampModel) -> Headstamp? {
        func key(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }) }
        let k = key(name)
        guard !k.isEmpty else { return nil }
        return model.headstamps.first { key($0.name) == k }
    }

    /// Photos per headstamp considered "ready"; under `MLManager.minimumImages` is unreliable.
    static let readyCount = 25

    static func readinessColor(_ count: Int) -> Color {
        if count >= readyCount { return .blue }
        if count < MLManager.minimumImages { return .orange }
        return .secondary
    }

    static func readinessHelp(_ count: Int) -> String {
        if count >= readyCount { return "Ready (\(count) photos). More still helps, especially for look-alikes." }
        if count < MLManager.minimumImages { return "\(count) photos — needs at least \(MLManager.minimumImages), ideally \(readyCount)+." }
        return "\(count) photos — usable; \(readyCount)+ is better."
    }

    private var sessionCounts: [String: Int] {
        (try? JSONDecoder().decode([String: Int].self, from: Data(sessionJSON.utf8))) ?? [:]
    }

    private var capturedCount: Int { sessionCounts.values.reduce(0, +) }

    private func bumpSession(_ name: String) {
        var counts = sessionCounts
        counts[name, default: 0] += 1
        if let data = try? JSONEncoder().encode(counts), let json = String(data: data, encoding: .utf8) {
            sessionJSON = json
        }
    }

    /// The rim to show on the camera: live detection when available, else the last capture's.
    private var liveCircle: (x: Double, y: Double, radius: Double)? {
        if let c = appState.processedPreview.circle {
            return (c.midX, c.midY, c.width / 2)
        }
        return detectedCircle
    }

    private var canSave: Bool {
        // Held while the model's guess is still arriving, so a quick click can't save the photo
        // under the previous headstamp.
        appState.selectedModel != nil && !isPredicting && (selectedHeadstamp != nil || !newHeadstampName.isEmpty)
    }

    /// Feeds the next case. `slot` is where the case currently under the camera should go:
    /// the firmware queues it, so that case drops into `slot` on the following feed.
    private func feedAndCapture(slot: Int = 0) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await appState.serial.send(.forceFeed(slot))
        } catch {
            appState.showError(error.localizedDescription)
            return
        }
        await captureImage(after: .now)
    }

    private func saveAndNext() {
        guard var model = appState.selectedModel else { return }

        if !newHeadstampName.isEmpty {
            let trimmedName = newHeadstampName.trimmingCharacters(in: .whitespaces)
            if let existingHs = Self.existingHeadstamp(matching: trimmedName, in: model) {
                selectedHeadstamp = existingHs
            } else {
                let newHs = Headstamp(name: trimmedName, modelId: model.id)
                model.addHeadstamp(newHs)
                appState.updateModel(model)
                selectedHeadstamp = newHs
            }
            newHeadstampName = ""
        }

        // Bin for the case being saved (Sort While Training), else the catch-all.
        let slot: Int
        if appState.trainConfig.sortWhileTraining,
           let assigned = selectedHeadstamp?.slotAssignment,
           assigned > 0, assigned < appState.serial.config.slotCount {
            slot = assigned
        } else {
            slot = 0
        }

        saveImage()

        Task {
            await feedAndCapture(slot: slot)
        }
    }

    private func skip() {
        Task {
            await feedAndCapture()
        }
    }

    /// Takes a frame captured after `instant` (+ settle delay) and runs it through the
    /// same pipeline the sorter uses. Nothing is shown (or saveable) if no case is found.
    private func captureImage(after instant: ContinuousClock.Instant = .now) async {
        guard let model = appState.selectedModel else { return }
        let settle = Duration.milliseconds(appState.serial.config.feedSettleDelay)
        if model.isV2 {
            // Straight to the burst (no separate single-frame wait first).
            await captureV2(after: instant + settle, model: model)
            return
        }
        let frame: CGImage
        do {
            frame = try await appState.camera.frames.frame(after: instant + settle)
        } catch {
            appState.showError(error.localizedDescription)
            return
        }
        lastRawFrame = frame
        let rig = appState.serial.imageProcessingConfig
        let processing = model.processing
        let processor = appState.imageProcessor
        let prepared = await Task.detached(priority: .userInitiated) {
            processor.prepareCase(from: frame, rig: rig, processing: processing)
        }.value

        processedImage = prepared?.image
        detectedCircle = prepared?.circle
        noCaseDetected = prepared == nil
        lastPrediction = nil

        if prepared != nil, !appState.trainConfig.skipPrediction {
            runPrediction()
        }
    }

    /// v2: locate the case in a short burst, keep the canonical crop, show what the model will see.
    private func captureV2(after instant: ContinuousClock.Instant, model: HeadstampModel) async {
        let locator = appState.locator(for: model)
        let capture: CaseCapture
        do {
            capture = try await CaptureService.capture(from: appState.camera.frames, after: instant, locator: locator)
        } catch {
            appState.showError(error.localizedDescription)
            return
        }
        lastRawFrame = capture.frame
        lastCapture = capture
        detectedCircle = capture.location.rim.map { ($0.x, $0.y, $0.r) }
        noCaseDetected = capture.verdict == .empty
        lastPrediction = nil
        switch capture.verdict {
        case .present where capture.location.frameCoverage < 0.97: captureNote = "Case is partly outside the camera view"
        case .present: captureNote = nil
        case .ambiguous: captureNote = "Unsure detection — check the circle, then Save anyway or Skip"
        case .wrongSize: captureNote = "Different case size than this model is calibrated for"
        case .empty: captureNote = nil
        }
        if let raw = capture.rawCrop {
            let render = model.render
            let calibrated = model.calibration?.primerRatio
            processedImage = await Task.detached(priority: .userInitiated) {
                CaseRenderer.shared.render(raw, settings: render, primerRatio: capture.location.primerRatio,
                                           calibratedPrimerRatio: calibrated, faceLuma: capture.faceLuma)
            }.value
        } else {
            processedImage = nil
        }
        if processedImage != nil, !appState.trainConfig.skipPrediction {
            runPrediction()
        }
    }

    private func saveImage() {
        if let model = appState.selectedModel, model.isV2 {
            saveImageV2(model)
            return
        }
        // Only processed crops of a detected case are ever saved as training data.
        guard var model = appState.selectedModel, let idx = selectedIndex(in: model),
              let image = processedImage else { return }
        let headstamp = model.headstamps[idx]

        if let raw = lastRawFrame {
            appState.recordRawFrame(raw, label: headstamp.name, source: "train")
        }
        if let url = appState.storage.saveImage(image, for: headstamp, in: model) {
            rememberSave(url, headstamp)
            model.headstamps[idx].imageCount = appState.storage.countImages(for: headstamp, in: model)
            appState.updateModel(model)
            selectedHeadstamp = model.headstamps[idx]
            bumpSession(headstamp.name)
        }
        processedImage = nil
    }

    /// The selected headstamp's index in the model's own (current) list. The picker can hand back a
    /// stale copy (Headstamp compares equal by id, so SwiftUI keeps the old tag value), so never
    /// write `selectedHeadstamp` back into the model — look the record up by id instead.
    private func selectedIndex(in model: HeadstampModel) -> Int? {
        guard let id = selectedHeadstamp?.id else { return nil }
        return model.headstamps.firstIndex { $0.id == id }
    }

    /// v2: store the raw canonical crop (+ metadata) so processing can change later with a retrain.
    private func saveImageV2(_ model: HeadstampModel) {
        guard let idx = selectedIndex(in: model), let capture = lastCapture, let crop = capture.rawCrop,
              let meta = capture.metadata(ledLevel: appState.serial.config.ledBrightness) else { return }
        let headstamp = model.headstamps[idx]
        appState.recordRawFrame(capture.frame, label: headstamp.name, source: "train")
        guard let url = appState.storage.saveRawCase(crop, metadata: meta, for: headstamp, in: model) else { return }
        rememberSave(url, headstamp)
        var model = appState.calibrationUpdated(model, with: capture)
        // Count from disk: can't drift, whatever the UI's copies say.
        model.headstamps[idx].imageCount = appState.storage.countImages(for: headstamp, in: model)
        selectedHeadstamp = model.headstamps[idx]
        appState.updateModel(model)
        bumpSession(headstamp.name)
        processedImage = nil
        lastCapture = nil
        captureNote = nil
    }

    private func runPrediction() {
        guard let frame = processedImage, appState.ml.isModelLoaded else { return }
        isPredicting = true
        Task {
            defer { isPredicting = false }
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

    private func feedBatch(_ count: Int) {
        feedBatchCount = count
        Task {
            guard !isBusy else { return }
            isBusy = true
            defer { isBusy = false }
            for _ in 0..<feedBatchCount {
                do {
                    try await appState.serial.feed()
                } catch {
                    appState.showError(error.localizedDescription)
                    break
                }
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

/// Live camera; zoomed so the case fills the pane (with its detected rim), or the full frame.
private struct CaseCameraView: View {
    let frame: CGImage
    let circle: (x: Double, y: Double, radius: Double)?
    let zoomToCase: Bool

    var body: some View {
        GeometryReader { geo in
            let full = CGSize(width: frame.width, height: frame.height)
            // Region of the frame to show: ~3 rim radii around the case, or everything.
            let region: CGRect = {
                if zoomToCase, let c = circle {
                    let half = c.radius * 1.5
                    return CGRect(x: c.x - half, y: c.y - half, width: half * 2, height: half * 2)
                }
                return CGRect(origin: .zero, size: full)
            }()
            let scale = min(geo.size.width / region.width, geo.size.height / region.height)
            let shown = CGSize(width: region.width * scale, height: region.height * scale)
            let origin = CGPoint(x: (geo.size.width - shown.width) / 2, y: (geo.size.height - shown.height) / 2)

            ZStack(alignment: .topLeading) {
                Image(decorative: frame, scale: 1.0)
                    .resizable()
                    .frame(width: full.width * scale, height: full.height * scale)
                    .offset(x: origin.x - region.minX * scale, y: origin.y - region.minY * scale)
                if let c = circle {
                    Circle()
                        .stroke(Color.green, lineWidth: 2)
                        .frame(width: c.radius * 2 * scale, height: c.radius * 2 * scale)
                        .offset(x: origin.x + (c.x - c.radius - region.minX) * scale,
                                y: origin.y + (c.y - c.radius - region.minY) * scale)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
            // The zoomed image extends far beyond the pane; clipping hides it but doesn't stop it
            // from catching clicks meant for controls above (e.g. the Model picker).
            .allowsHitTesting(false)
        }
        .clipped()
        .contentShape(Rectangle())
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
