//
//  SorterVisualizationView.swift
//  AICaseSorter
//
//  Run screen: the wheel (display), an inspector (bins, run settings, tools), and a bottom
//  bar with Start/Stop. The sorting loop itself is `appState.runEngine`, so leaving this tab
//  does not stop a run.
//

import SorterKit
import SwiftUI

struct SorterVisualizationView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.openSettings) private var openSettings
    @AppStorage("runShowProcessedPreview") private var showCameraPreview = true
    @AppStorage("runShowRawCamera") private var showRawCamera = false
    @State private var selectedBin: Int?
    @State private var showBinReplacement = false
    @State private var moveArmTarget = 1
    @State private var dropTargetBin: Int?
    @State private var addingToBin: Int?

    private var engine: SortRunEngine { appState.runEngine }
    private var isActive: Bool { engine.phase.isActive }
    /// Floor (0...1) the last case had to reach: its bin's, or the default if it's unbound.
    private func floor(for label: String) -> Double {
        let bin = appState.selectedModel?.headstamps.first { $0.name == label }?.slotAssignment ?? 0
        return Double(appState.floor(forBin: bin)) / 100
    }
    private var binCount: Int { appState.serial.config.slotCount }
    private var canUseTools: Bool { appState.serial.connectionState.isConnected && !isActive }

    private var slotLabels: [Int: String] {
        guard let model = appState.selectedModel else { return [:] }
        var labels: [Int: [String]] = [:]
        for hs in model.headstamps {
            if let slot = hs.slotAssignment { labels[slot, default: []].append(hs.name) }
        }
        return labels.mapValues { $0.sorted().joined(separator: ", ") }
    }

    /// Whichever source most recently learned the arm position: the run engine or manual commands.
    private var armSlot: Int? {
        if isActive { return engine.armSlot }
        let manual = appState.serial.manualPipelineUpdatedAt
        if let e = engine.pipelineUpdatedAt, manual == nil || e > manual! { return engine.armSlot }
        return appState.serial.manualPipeline.armSlot
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                wheelArea
                Divider()
                inspector
                    .frame(width: 320)
            }
            Divider()
            bottomBar
        }
        .onAppear {
            appState.ml.ensureLoaded(appState.selectedModel, storage: appState.storage)
            appState.processedPreview.start(appState)
        }
        .onDisappear { appState.processedPreview.stop() }
        .onChange(of: appState.selectedModel) { old, new in
            if old?.id != new?.id { engine.resetCounters() }
        }
    }

    // MARK: - Wheel

    private var wheelArea: some View {
        SorterWheelView(
            slotCount: binCount,
            armSlot: armSlot,
            queuedSlot: isActive ? engine.queuedSlot : nil,
            slotCounts: engine.slotCounts,
            slotLabels: slotLabels,
            showCameraPreview: showCameraPreview,
            centerImage: appState.processedPreview.image,
            centerNoCase: appState.processedPreview.noCase,
            selectedBin: $selectedBin
        )
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            HStack(spacing: 6) {
                Toggle(isOn: $showCameraPreview) { Image(systemName: "circle.inset.filled") }
                    .help("Show what the model sees in the wheel center")
                Toggle(isOn: $showRawCamera) { Image(systemName: "camera") }
                    .help("Show the raw camera (with the detected rim) in the corner")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .padding(10)
        }
        .overlay(alignment: .topTrailing) {
            if showRawCamera, let frame = appState.camera.currentFrame {
                RawCameraThumbnail(frame: frame,
                                   circle: appState.processedPreview.circle,
                                   frameSize: appState.processedPreview.frameSize)
                    .frame(width: 240)
                    .padding(12)
            }
        }
    }

    // MARK: - Inspector

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                binsSection
                Divider()
                settingsSection
                Divider()
                toolsSection
            }
            .padding()
        }
    }

    private var binsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Bins").font(.headline)
                Spacer()
                clearMenu
                if !engine.catchAllCounts.isEmpty {
                    Button("Suggest Bins…") { showBinReplacement = true }
                        .controlSize(.small)
                        .help("What's most common in the catch-all tray — what to run in the bins next")
                        .popover(isPresented: $showBinReplacement, arrowEdge: .leading) {
                            BinReplacementPopover(isPresented: $showBinReplacement).environmentObject(appState)
                        }
                }
            }
            unassignedPool
            ForEach(0..<binCount, id: \.self) { bin in
                binRow(bin)
            }
            Text("Drag headstamps onto a bin, or use +. Several can share a bin (e.g. FC 20 + FC 21) — their confidence is added up.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// "Keep bin 1 (FC), clear the rest" — sets up an auto-fill run in one click.
    private var clearMenu: some View {
        let used = (1..<max(1, binCount)).filter { !appState.headstamps(inBin: $0).isEmpty }
        return Menu("Clear") {
            Button("Clear All Bins") { appState.clearBins() }
            if used.count > 1 {
                Divider()
                ForEach(used, id: \.self) { bin in
                    Button("Keep Bin \(bin) (\(appState.headstamps(inBin: bin).map(\.name).joined(separator: ", "))), Clear the Rest") {
                        appState.clearBins(keeping: bin)
                    }
                }
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .controlSize(.small)
        .disabled(isActive || used.isEmpty)
        .help("Empty the bins (headstamps go back to Unassigned)")
    }

    private var unassigned: [Headstamp] {
        (appState.selectedModel?.headstamps ?? [])
            .filter { $0.slotAssignment == nil }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Headstamps not in any bin (they go to the catch-all). Drag them onto a bin.
    private var unassignedPool: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Unassigned").fontWeight(.semibold)
                Spacer()
                Text("\(unassigned.count)").monospacedDigit().foregroundStyle(.secondary)
            }
            if unassigned.isEmpty {
                Text(appState.selectedModel?.headstamps.isEmpty ?? true ? "No headstamps yet — capture some in Train."
                                                                         : "Every headstamp is in a bin.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                FlowLayout(spacing: 4) {
                    ForEach(unassigned) { hs in
                        headstampChip(hs, inBin: nil)
                    }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.05)))
    }

    private func headstampChip(_ hs: Headstamp, inBin bin: Int?) -> some View {
        HStack(spacing: 3) {
            Text(hs.name)
            if bin != nil {
                Button { appState.assign(hs.id, to: nil) } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                }
                .buttonStyle(.borderless)
                .help("Remove from this bin")
                .disabled(isActive)
            }
        }
        .font(.caption)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background((bin == nil ? Color.secondary : Color.blue).opacity(0.14), in: Capsule())
        .draggable(hs.id.uuidString) {
            Text(hs.name).font(.caption).padding(4).background(.blue.opacity(0.2), in: Capsule())
        }
        .help(bin == nil ? "Drag onto a bin" : "Drag to another bin, or onto the catch-all to unassign")
    }

    private func binRow(_ bin: Int) -> some View {
        let members = appState.headstamps(inBin: bin)
        let count = engine.slotCounts[bin] ?? 0
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(bin == 0 ? "Catch-all (bin 0)" : "Bin \(bin)")
                    .fontWeight(.semibold)
                    .foregroundStyle(bin == 0 ? .orange : .primary)
                if engine.autoAssigned[bin] != nil {
                    Text("new")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.blue.opacity(0.15), in: Capsule())
                        .foregroundStyle(.blue)
                        .help("Filled by auto-fill this run: the first \(engine.autoAssigned[bin] ?? "") the camera was sure of")
                }
                Spacer()
                Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
                    .help("Cases dropped in this bin since its last reset")
                if count > 0 {
                    Button { engine.resetCount(forSlot: bin) } label: { Image(systemName: "arrow.counterclockwise") }
                        .buttonStyle(.borderless)
                        .help(bin == 0 ? "Reset after emptying the catch-all tray — also clears its tally for Suggest Bins"
                                       : "Reset this bin's count (after emptying it)")
                        .disabled(isActive)
                }
                if bin > 0 {
                    floorMenu(bin)
                    Button { addingToBin = bin } label: { Image(systemName: "plus") }
                        .buttonStyle(.borderless)
                        .help("Add headstamps to bin \(bin)")
                        .disabled(isActive || appState.selectedModel == nil)
                        .popover(isPresented: Binding(get: { addingToBin == bin }, set: { if !$0 { addingToBin = nil } }),
                                 arrowEdge: .leading) {
                            AddHeadstampsPopover(bin: bin).environmentObject(appState)
                        }
                }
            }
            if bin == 0 {
                Text("Unassigned headstamps and low-confidence cases go here. Drop a chip here to unassign it.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if members.isEmpty {
                Text(appState.runConfig.autoFillEmptyBins ? "Empty — takes the next new headstamp"
                                                          : "Empty — drag headstamps here or use +")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                FlowLayout(spacing: 4) {
                    ForEach(members) { hs in headstampChip(hs, inBin: bin) }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8)
            .fill(dropTargetBin == bin ? Color.blue.opacity(0.15)
                  : (selectedBin == bin ? Color.blue.opacity(0.08) : Color.secondary.opacity(0.05))))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .stroke(dropTargetBin == bin || selectedBin == bin ? Color.blue.opacity(0.5) : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { selectedBin = bin }
        .dropDestination(for: String.self) { ids, _ in
            guard !isActive else { return false }
            for id in ids { if let uuid = UUID(uuidString: id) { appState.assign(uuid, to: bin == 0 ? nil : bin) } }
            return true
        } isTargeted: { targeted in
            dropTargetBin = targeted ? bin : (dropTargetBin == bin ? nil : dropTargetBin)
        }
    }

    /// Per-bin confidence floor: follows the default unless set.
    private func floorMenu(_ bin: Int) -> some View {
        let own = appState.hasOwnFloor(bin)
        let value = appState.floor(forBin: bin)
        return Menu {
            Button("Default (\(appState.runConfig.confidenceFloor)%)") { appState.setFloor(nil, forBin: bin) }
            Divider()
            ForEach(Array(stride(from: 95, through: 10, by: -5)), id: \.self) { p in
                Button { appState.setFloor(p, forBin: bin) } label: {
                    if own && p == value { Label("\(p)%", systemImage: "checkmark") } else { Text("\(p)%") }
                }
            }
        } label: {
            Text("≥\(value)%").monospacedDigit()
                .foregroundStyle(own ? .blue : .secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .font(.caption)
        .disabled(isActive || appState.selectedModel == nil)
        .help(own ? "Bin \(bin) needs \(value)% confidence. Click to change, or set back to the default."
                  : "Bin \(bin) uses the default floor (\(value)%). Click to give it its own.")
    }

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Run settings").font(.headline)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Default confidence floor")
                    Spacer()
                    Text("\(appState.runConfig.confidenceFloor)%").monospacedDigit()
                }
                Slider(value: Binding(get: { Double(appState.runConfig.confidenceFloor) },
                                      set: { appState.runConfig.confidenceFloor = Int($0) }),
                       in: 10...95, step: 5)
                Text("Bins without their own floor (the ≥ % on each bin) use this. A case below its bin's floor goes to the catch-all and is saved for Review.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Fill empty bins as new headstamps appear", isOn: $appState.runConfig.autoFillEmptyBins)
                    .disabled(appState.runEngine.phase.isActive)
                Text("Bins you've filled stay as they are. Each empty bin takes the next headstamp the camera is sure of (at that bin's floor) and keeps that label, in the order they show up. Once they're all taken, the rest go to the catch-all.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Collect photos for short headstamps", isOn: $appState.runConfig.collectConfident)
                    .disabled(appState.runEngine.phase.isActive)
                Text("Confident cases of headstamps under \(AppState.readyCount) photos are saved to Review's To Confirm pile, up to what each one needs.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Accuracy")
                Picker("", selection: Binding(
                    get: { appState.runConfig.runMode.usesRotations },
                    set: { appState.runConfig.runMode = $0 ? .highestAverage : .singleImage })) {
                    Text("Single image").tag(false)
                    Text("Rotations").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if appState.runConfig.runMode.usesRotations {
                    Stepper("Average of \(appState.runConfig.sampleRotations) rotations",
                            value: $appState.runConfig.sampleRotations, in: 2...16)
                        .font(.callout)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                let pauseMs = max(0, 100 - appState.runConfig.speed) * 20
                HStack {
                    Text("Pause between cases")
                    Spacer()
                    Text(pauseMs == 0 ? "none" : String(format: "%.1f s", Double(pauseMs) / 1000)).monospacedDigit()
                }
                Slider(value: Binding(get: { Double(pauseMs) },
                                      set: { appState.runConfig.speed = 100 - Int($0 / 20) }),
                       in: 0...1980, step: 100)
            }
            HStack {
                Text("Brass sensor")
                Spacer()
                Text(appState.serial.config.useBrassSensor ? "On" : "Off (force-feed)").foregroundStyle(.secondary)
                Button("Change…") { openSettings() }.controlSize(.small)
            }
            .font(.callout)
        }
    }

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tools").font(.headline)
            HStack {
                Button("Feed One Case") { Task { await appState.serial.feedNext() } }
                Button("Home Arm") { Task { await appState.serial.homeSorter() } }
            }
            HStack {
                Text("Move arm to")
                Picker("", selection: $moveArmTarget) {
                    ForEach(0..<binCount, id: \.self) { Text($0 == 0 ? "Catch-all" : "Bin \($0)").tag($0) }
                }
                .labelsHidden()
                .frame(width: 120)
                Button("Go") { Task { await appState.serial.sortTo(moveArmTarget) } }
            }
            Button("Reset All Counts") { engine.resetCounters() }
                .disabled(isActive)
        }
        .disabled(!canUseTools)
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        HStack(spacing: 16) {
            Button {
                if isActive { appState.stopRun() } else { appState.startRun() }
            } label: {
                Label(isActive ? (engine.stopRequested ? "Stopping…" : "Stop") : "Start",
                      systemImage: isActive ? "stop.fill" : "play.fill")
                    .frame(minWidth: 90)
            }
            .buttonStyle(.borderedProminent)
            .tint(isActive ? .orange : .blue)
            .controlSize(.large)
            .help("Start/Stop sorting (⌘R)")
            .disabled(isActive ? engine.stopRequested : appState.runBlocker != nil)

            statusView

            Spacer()

            if let last = engine.lastClassification {
                HStack(spacing: 6) {
                    Text(last.label).bold()
                    Text("\(Int(last.confidence * 100))%")
                        .monospacedDigit()
                        .foregroundStyle(last.confidence >= floor(for: last.label) ? .blue : .orange)
                }
                .help("Last case seen by the camera")
                Divider().frame(height: 24)
            }
            VStack(alignment: .trailing, spacing: 0) {
                Text("Sorted").font(.caption2).foregroundStyle(.secondary)
                Text("\(engine.totalSorted)").font(.title3).bold().monospacedDigit()
            }
            if engine.lowConfidenceCount > 0 || appState.reviewCount > 0 {
                Button {
                    appState.navigation = .review
                } label: {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("To review").font(.caption2)
                        Text("\(max(engine.lowConfidenceCount, appState.reviewCount))").font(.title3).bold().monospacedDigit()
                    }
                    .foregroundStyle(.orange)
                }
                .buttonStyle(.borderless)
                .help("Low-confidence cases saved for Review — click to go there")
            }
            if appState.confirmCount > 0 {
                Button {
                    appState.navigation = .review
                } label: {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("To confirm").font(.caption2)
                        Text("\(appState.confirmCount)").font(.title3).bold().monospacedDigit()
                    }
                    .foregroundStyle(.blue)
                }
                .buttonStyle(.borderless)
                .help("Confident cases saved as training photos for short headstamps — confirm them in Review")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    @ViewBuilder
    private var statusView: some View {
        switch engine.phase {
        case .preparing:
            Label("Starting…", systemImage: "gearshape").foregroundStyle(.secondary)
        case .stopping:
            Label("Clearing the wheel…", systemImage: "arrow.down.to.line").foregroundStyle(.secondary)
        case .running:
            if appState.serial.waitingForBrass {
                Label("Waiting for brass", systemImage: "hourglass").foregroundStyle(.orange)
            } else {
                Label("Sorting", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.secondary)
            }
        case .faulted(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).lineLimit(2)
        case .idle:
            if let blocker = appState.runBlockerAction {
                HStack(spacing: 8) {
                    Text(blocker.message).foregroundStyle(.secondary)
                    if blocker.action != nil {
                        Button(blocker.actionTitle) { appState.perform(blocker.action) { openSettings() } }
                    }
                }
            } else if let reason = engine.endReason {
                Label(reason, systemImage: "info.circle").foregroundStyle(.secondary)
            } else {
                Text("Ready").foregroundStyle(.secondary)
            }
        }
    }
}

/// Preview + confirm for "replace the bins in use with last run's top catch-all headstamps".
struct BinReplacementPopover: View {
    @EnvironmentObject var appState: AppState
    @Binding var isPresented: Bool

    var body: some View {
        let changes = appState.proposedBinReplacement()
        VStack(alignment: .leading, spacing: 10) {
            Text("Most common in the catch-all")
                .font(.headline)
            if changes.isEmpty {
                Text("No confident catch-all headstamps to suggest.")
                    .foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    GridRow {
                        Text("Bin").foregroundStyle(.secondary)
                        Text("Now").foregroundStyle(.secondary)
                        Text("Becomes").foregroundStyle(.secondary)
                        Text("Cases").foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    ForEach(changes) { change in
                        GridRow {
                            Text("\(change.bin)").monospacedDigit()
                            Text(change.oldHeadstamp ?? "—").foregroundStyle(.secondary)
                            Text(change.newHeadstamp).bold()
                            Text("\(change.count)").monospacedDigit()
                        }
                    }
                }
                Text("Confident cases sent to the catch-all since its count was last reset (across stops and runs). Use These puts them in the listed bins; what those bins held goes to the catch-all.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Close") { isPresented = false }
                Button("Use These") {
                    appState.applyBinReplacement(changes)
                    isPresented = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(changes.isEmpty || appState.runEngine.phase.isActive)
            }
        }
        .padding()
        .frame(width: 340)
    }
}

/// Searchable list of unassigned headstamps; clicking one adds it to the bin and it leaves the list.
struct AddHeadstampsPopover: View {
    @EnvironmentObject var appState: AppState
    let bin: Int
    @State private var search = ""

    private var candidates: [Headstamp] {
        func key(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }) }
        let k = key(search)
        return (appState.selectedModel?.headstamps ?? [])
            .filter { $0.slotAssignment == nil && (k.isEmpty || key($0.name).contains(k)) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Add to bin \(bin)").font(.headline)
            TextField("Search headstamps", text: $search)
                .textFieldStyle(.roundedBorder)
            if candidates.isEmpty {
                Text(search.isEmpty ? "Every headstamp is already in a bin." : "No unassigned headstamp matches.")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(candidates) { hs in
                            Button {
                                appState.assign(hs.id, to: bin)
                            } label: {
                                HStack {
                                    Text(hs.name)
                                    Spacer()
                                    Text("\(hs.imageCount)").font(.caption).foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 3)
                            .padding(.horizontal, 4)
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
            Text("Already in bin \(bin): \(appState.headstamps(inBin: bin).map(\.name).joined(separator: ", ").ifEmpty("none"))")
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(3)
        }
        .padding()
        .frame(width: 280)
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
