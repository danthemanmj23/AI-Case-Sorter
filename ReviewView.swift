//
//  ReviewView.swift
//  AICaseSorter
//
//  Same layout as Train: photo on the left; Label, actions, progress, image counts and Training
//  on the right; filter and session in the bottom bar.
//

import SorterKit
import SwiftUI
import AppKit

// MARK: - Review Data Types

struct ReviewItem: Identifiable {
    /// Run cases waiting for a label: unsure ones (To Review) and confident ones (To Confirm).
    enum Pile { case review, confirm }

    let id = UUID()
    let imageURL: URL
    /// The headstamp folder it's in, or "_unclassified" / "_confirm" for run cases.
    let actualLabel: String
    /// nil for training photos.
    var pile: Pile?
    var prediction: String?
    var confidence: Double?
    /// Confidence the run saved it with (from the filename); fixed, so the sort order can't jump.
    var savedConfidence: Double?
    var kept = false
    var created: Date = .distantPast

    /// Saved during a run and not filed yet (either pile).
    var isRunCase: Bool { pile != nil }
}

enum ReviewFilter: String, CaseIterable, Identifiable {
    /// Low-confidence cases saved during runs, least confident first.
    case unclassifiedOnly = "To Review"
    /// Confident run cases of headstamps still short of photos, grouped by guess.
    case confirm = "To Confirm"
    case training = "Training Photos"
    case mismatchesOnly = "Mismatches"
    case all = "All"

    var id: String { rawValue }
}

/// What Review did this session; kept across tab switches and relaunches until reset.
struct ReviewSessionStats: Codable, Equatable {
    var filed = 0
    var kept = 0
    var moved = 0
    var deleted = 0
    var skipped = 0
    var guessRight = 0
    var guessTotal = 0
    /// To Confirm: photos confirmed or corrected, and how often the confident guess was right.
    var confirmed = 0
    var confirmRight = 0
    var confirmTotal = 0

    var reviewed: Int { filed + confirmed + kept + moved + deleted }

    init() {}

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ key: CodingKeys) -> Int { (try? c.decodeIfPresent(Int.self, forKey: key)) ?? 0 }
        filed = v(.filed); kept = v(.kept); moved = v(.moved); deleted = v(.deleted); skipped = v(.skipped)
        guessRight = v(.guessRight); guessTotal = v(.guessTotal)
        confirmed = v(.confirmed); confirmRight = v(.confirmRight); confirmTotal = v(.confirmTotal)
    }
}

/// One undoable Review action.
private struct ReviewUndo {
    enum Kind { case filed, kept, moved, deleted }
    let id = UUID()
    let kind: Kind
    /// The item as it was before the action (its original location).
    let item: ReviewItem
    let masterIndex: Int
    /// Where the photo is now (its new folder, or the Trash).
    let nowAt: URL?
    let label: String
    /// Whether the model's guess matched what you chose (nil = it hadn't guessed).
    let guessRight: Bool?
    /// A headstamp created for this action; removed again on undo if it's still empty.
    let createdHeadstampID: UUID?
}

// MARK: - ReviewView

struct ReviewView: View {
    @EnvironmentObject var appState: AppState

    @State private var items: [ReviewItem] = []
    @State private var currentIndex = 0
    /// Photos filed or deleted from the current pile this session. They leave `filteredItems`,
    /// so without this the progress would sit at "1 of <shrinking count>".
    @State private var handled = 0
    @State private var currentImage: NSImage?
    @State private var isLoadingPrediction = false
    @State private var filter: ReviewFilter = .unclassifiedOnly
    @State private var targetID: UUID?
    @State private var newHeadstampName = ""
    @FocusState private var nameFocused: Bool
    @State private var showClearUnclassifiedConfirm = false
    @State private var showSessionStats = false
    @State private var showRecheck = false
    @State private var undoStack: [ReviewUndo] = []
    /// What got you to the current photo, newest last, so Previous can retrace it.
    @State private var steps: [Step] = []
    /// Headstamp to select once a photo brought back by Previous/Undo has loaded.
    @State private var pendingTargetName: String?

    private enum Step { case skipped, acted(UUID) }
    @AppStorage("reviewSessionStats") private var statsJSON = "{}"

    var body: some View {
        VStack(spacing: 0) {
            modelBar

            Divider()

            if appState.selectedModel == nil {
                emptyModelState
            } else {
                HStack(spacing: 0) {
                    Group {
                        if filteredItems.isEmpty { emptyImagesState } else { imageDisplay }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    Divider()

                    ScrollView {
                        VStack(spacing: 12) {
                            if let item = currentItem { labelBox(item) }
                            actionsBox
                            progressBox
                            if let model = appState.selectedModel, !model.headstamps.isEmpty {
                                HeadstampCountsBox(model: model, selectedID: targetID) { hs in
                                    targetID = hs.id
                                    newHeadstampName = ""
                                }
                            }
                            TrainingBox()
                        }
                        .padding(12)
                    }
                    .frame(width: 320)
                }
            }

            Divider()

            bottomBar
        }
        .navigationTitle("Review")
        .onAppear { loadImages() }
        .onChange(of: appState.selectedModel) { _, _ in loadImages() }
        .onChange(of: currentItem?.id) { _, _ in loadCurrentImage() }
        .onChange(of: filter) { _, _ in
            currentIndex = 0
            handled = 0
            steps = []
        }
        .sheet(isPresented: $showRecheck) {
            if let model = appState.selectedModel {
                RecheckSheet(model: model) {
                    showRecheck = false
                    loadImages()
                }
                .environmentObject(appState)
            }
        }
        .alert(filter == .confirm ? "Clear the To Confirm pile?" : "Clear the To Review pile?",
               isPresented: $showClearUnclassifiedConfirm) {
            Button("Delete All", role: .destructive) { performClearPile() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(filter == .confirm
                 ? "Deletes all \(toConfirmCount) saved confident photos. This cannot be undone."
                 : "Deletes all \(toReviewCount) saved low-confidence images. This cannot be undone.")
        }
    }

    // MARK: - Filtered Items

    private var filteredItems: [ReviewItem] {
        switch filter {
        case .all:
            return items
        case .training:
            // Newest first, so a photo you just saved under the wrong name is at the top.
            return items.filter { !$0.isRunCase }.sorted { $0.created > $1.created }
        case .mismatchesOnly:
            // Training photos the model currently gets wrong (only ones it has guessed on).
            return items.filter { item in
                guard !item.isRunCase, let prediction = item.prediction else { return false }
                return prediction != item.actualLabel
            }
        case .unclassifiedOnly:
            return items.filter { $0.pile == .review }.sorted { ($0.savedConfidence ?? 0) < ($1.savedConfidence ?? 0) }
        case .confirm:
            // Grouped by guess, so ⏎ ⏎ ⏎ runs through one headstamp and an odd one stands out.
            return items.filter { $0.pile == .confirm }.sorted {
                let a = $0.prediction ?? "", b = $1.prediction ?? ""
                return a != b ? a.localizedCaseInsensitiveCompare(b) == .orderedAscending : $0.created < $1.created
            }
        }
    }

    private var currentItem: ReviewItem? {
        let list = filteredItems
        guard currentIndex >= 0, currentIndex < list.count else { return nil }
        return list[currentIndex]
    }

    private var toReviewCount: Int { items.filter { $0.pile == .review }.count }
    private var toConfirmCount: Int { items.filter { $0.pile == .confirm }.count }

    private var sortedHeadstamps: [Headstamp] {
        (appState.selectedModel?.headstamps ?? [])
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var typedName: String { newHeadstampName.trimmingCharacters(in: .whitespaces) }

    // MARK: - Model Bar

    private var modelBar: some View {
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
    }

    // MARK: - Empty States

    private var emptyModelState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "checklist.checked")
                .font(.system(size: 48))
                .foregroundStyle(.tertiary)
            Text("Choose a Model")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text("Pick a model in the toolbar to review its photos and the cases saved during runs.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyImagesState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 48))
                .foregroundStyle(.tertiary)
            switch filter {
            case .mismatchesOnly:
                emptyText("No Mismatches", "The model agrees with every training photo it has guessed on so far.")
            case .confirm:
                emptyText("Nothing to Confirm",
                          "During runs, confident cases of headstamps with under \(TrainView.readyCount) photos are saved here. Confirm them with ⏎ to add them as training photos.")
            case .unclassifiedOnly:
                emptyText("Nothing to Review",
                          "Cases the model wasn't sure about during a run appear here, least confident first. Label them and retrain.")
            default:
                emptyText("No Photos", "This model has no training photos yet. Capture some in Train.")
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func emptyText(_ title: String, _ detail: String) -> some View {
        Text(title)
            .font(.title3)
            .foregroundStyle(.secondary)
        Text(detail)
            .font(.caption)
            .foregroundStyle(.tertiary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 300)
    }

    // MARK: - Image Display

    private var imageDisplay: some View {
        VStack(spacing: 4) {
            Text("What the model sees")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 8)
                .padding(.top, 4)
            if let image = currentImage {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Loading image…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.black)
    }

    // MARK: - Label (same as Train)

    private func labelBox(_ item: ReviewItem) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if item.pile == .confirm {
                    Label("Confident guess from a run — check it", systemImage: "checkmark.seal")
                        .font(.caption)
                        .foregroundStyle(.blue)
                } else if item.isRunCase {
                    Label("Saved during a run — needs a label", systemImage: "questionmark.folder.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Label("Filed under \(item.actualLabel)", systemImage: "folder.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Picker("Headstamp", selection: $targetID) {
                    Text("Choose a headstamp…").tag(nil as UUID?)
                    ForEach(sortedHeadstamps) { hs in
                        Text("\(hs.name) (\(hs.imageCount))\(hs.imageCount >= TrainView.readyCount ? " ✓" : "")")
                            .tag(hs.id as UUID?)
                    }
                }
                .labelsHidden()
                .disabled(!typedName.isEmpty)

                TextField("…or type a new headstamp name", text: $newHeadstampName)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .focused($nameFocused)
                    .onSubmit { primaryAction() }

                if !typedName.isEmpty, let model = appState.selectedModel {
                    if let existing = TrainView.existingHeadstamp(matching: typedName, in: model) {
                        Text("Will file under existing '\(existing.name)'")
                            .font(.caption2)
                            .foregroundStyle(.blue)
                    } else if typedName.hasPrefix("_") {
                        Text("Names can't start with “_”")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    } else {
                        Text("Will create '\(typedName)' and file under it")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }

                if isLoadingPrediction {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Model is guessing…").font(.caption).foregroundStyle(.secondary)
                    }
                } else if let prediction = item.prediction {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles").foregroundStyle(.blue)
                        Text("Model's guess: \(prediction)").font(.caption).lineLimit(1)
                        Spacer()
                        if let confidence = item.confidence {
                            Text("\(Int(confidence * 100))%")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(confidence >= 0.5 ? .blue : .orange)
                        }
                    }
                    .help(item.isRunCase ? "Pre-selected above — check it, then File & Next" : "What the trained model thinks this photo is")
                    if !item.isRunCase, prediction != item.actualLabel {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Text("Doesn't match the label").font(.caption).foregroundStyle(.orange)
                            Spacer()
                            if let guess = headstamp(named: prediction), guess.id != targetID {
                                Button("Use guess") {
                                    targetID = guess.id
                                    newHeadstampName = ""
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                } else if !appState.ml.isModelLoaded {
                    Text("No trained model loaded, so no guess")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } label: {
            Label("Label", systemImage: "tag")
                .font(.subheadline.weight(.medium))
        }
    }

    // MARK: - Actions (laid out like Train's Capture box)

    private var actionsBox: some View {
        GroupBox {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        primaryAction()
                    } label: {
                        Label(primaryTitle, systemImage: "checkmark.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(!canFile)
                    // While typing a name, ⏎ goes to the field (onSubmit) so it can't fire twice.
                    .keyboardShortcut(nameFocused ? nil : KeyboardShortcut(.return, modifiers: []))
                    .help(primaryHelp)
                    .background {
                        // ⌘Z undoes the last action even when the strip isn't showing.
                        Button("") { undo() }
                            .keyboardShortcut("z", modifiers: .command)
                            .opacity(0)
                            .disabled(undoStack.isEmpty)
                    }

                    Button {
                        skip()
                    } label: {
                        Label("Skip", systemImage: "forward.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(!canSkip)
                    .keyboardShortcut(nameFocused ? nil : KeyboardShortcut(.rightArrow, modifiers: []))
                    .help("Leave this photo as it is and go to the next one (→)")
                }

                HStack(spacing: 8) {
                    Button {
                        goToPrevious()
                    } label: {
                        Label("Previous", systemImage: "chevron.left")
                    }
                    .controlSize(.small)
                    .disabled(!canGoBack)
                    .keyboardShortcut(nameFocused ? nil : KeyboardShortcut(.leftArrow, modifiers: []))
                    .help("Back to the last photo (←). One you filed comes back with its label selected — change it, or ⏎ to keep it.")

                    Spacer()

                    Button {
                        deleteCurrent()
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .controlSize(.small)
                    .disabled(currentItem == nil)
                    .keyboardShortcut(nameFocused ? nil : KeyboardShortcut(.delete, modifiers: .command))
                    .help("Move this photo to the Trash (⌘⌫). Undo brings it back.")
                }

                if let last = undoStack.last {
                    HStack(spacing: 6) {
                        Image(systemName: last.kind == .deleted ? "trash" : "checkmark.circle")
                            .foregroundStyle(.blue)
                        Text(undoDescription(last)).font(.caption).lineLimit(1)
                        Spacer()
                        Button("Undo") { undo() }
                            .controlSize(.small)
                            .help("Put that photo back where it was and show it again (⌘Z)")
                    }
                }
            }
        } label: {
            Label("Review", systemImage: "checkmark.rectangle.stack")
                .font(.subheadline.weight(.medium))
        }
    }

    private func undoDescription(_ undo: ReviewUndo) -> String {
        switch undo.kind {
        case .filed where undo.item.pile == .confirm: return "Confirmed as \(undo.label)"
        case .filed: return "Filed under \(undo.label)"
        case .moved: return "Moved to \(undo.label)"
        case .kept: return "Kept as \(undo.label)"
        case .deleted: return "Moved to the Trash"
        }
    }

    // MARK: - Progress

    private var progressBox: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                let count = filteredItems.count
                let total = handled + count
                if total > 0 {
                    // Handled photos leave the pile, so count them as done ahead of the current one.
                    let position = count == 0 ? total : handled + min(currentIndex + 1, count)
                    HStack {
                        Text("Photo").foregroundStyle(.secondary)
                        Spacer()
                        Text(count == 0 ? "All \(total) done" : "\(position) of \(total)")
                            .fontWeight(.medium)
                    }
                    ProgressView(value: Double(position), total: Double(total))
                        .progressViewStyle(.linear)
                }
                HStack {
                    Text("Left to review").foregroundStyle(.secondary)
                    Spacer()
                    Text("\(toReviewCount)")
                        .fontWeight(.medium)
                        .foregroundStyle(toReviewCount == 0 ? .blue : .primary)
                }
                HStack {
                    Text("Left to confirm").foregroundStyle(.secondary)
                    Spacer()
                    Text("\(toConfirmCount)")
                        .fontWeight(.medium)
                        .foregroundStyle(toConfirmCount == 0 ? .blue : .primary)
                }
                let s = stats
                if s.confirmTotal > 0 {
                    let pct = Int((Double(s.confirmRight) / Double(s.confirmTotal) * 100).rounded())
                    HStack {
                        Text("Confident guesses right").foregroundStyle(.secondary)
                        Spacer()
                        Text("\(s.confirmRight) of \(s.confirmTotal) · \(pct)%")
                            .fontWeight(.medium)
                            .foregroundStyle(pct >= 90 ? .blue : .orange)
                    }
                    .help("Of the To Confirm photos you checked this session, how many the model had right")
                }
                if s.guessTotal > 0 {
                    let pct = Int((Double(s.guessRight) / Double(s.guessTotal) * 100).rounded())
                    HStack {
                        Text("Unsure guesses right").foregroundStyle(.secondary)
                        Spacer()
                        Text("\(s.guessRight) of \(s.guessTotal) · \(pct)%")
                            .fontWeight(.medium)
                            .foregroundStyle(pct >= 80 ? .blue : .orange)
                    }
                    .help("Of the To Review and training photos you labeled this session that the model had guessed on")
                }
            }
            .font(.caption)
        } label: {
            Label("Progress", systemImage: "chart.bar")
                .font(.subheadline.weight(.medium))
        }
    }

    // MARK: - Bottom Bar

    private var bottomBar: some View {
        HStack(spacing: 16) {
            Picker("Show", selection: $filter) {
                ForEach(ReviewFilter.allCases) { f in
                    Text(filterTitle(f)).tag(f)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            if filter == .unclassifiedOnly || filter == .confirm {
                Button(role: .destructive) {
                    showClearUnclassifiedConfirm = true
                } label: {
                    Label("Clear All…", systemImage: "trash")
                        .font(.caption)
                }
                .controlSize(.small)
                .disabled(filteredItems.isEmpty)
            }

            if filter == .unclassifiedOnly {
                Button {
                    showRecheck = true
                } label: {
                    Label("Re-check…", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption)
                }
                .controlSize(.small)
                .disabled(toReviewCount == 0 || !canRecheck)
                .help(canRecheck
                      ? "Run the current model over To Review and clear the photos it's now sure about"
                      : "Train the model first")
            }

            Spacer()

            Button {
                showSessionStats.toggle()
            } label: {
                Text("Session: \(stats.reviewed) reviewed")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .popover(isPresented: $showSessionStats, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    ReviewSessionStatsView(stats: stats)
                    Button("Reset Session") {
                        stats = ReviewSessionStats()
                        showSessionStats = false
                    }
                    .disabled(stats == ReviewSessionStats())
                    .padding(.horizontal)
                }
                .padding(.bottom, 8)
            }
            .help("What you've done in Review (kept across relaunches). Click for the breakdown or to reset.")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var canRecheck: Bool {
        guard let model = appState.selectedModel else { return false }
        return model.isTrained && appState.ml.isModelLoaded && appState.ml.loadedModelID == model.id
            && !appState.runEngine.phase.isActive
    }

    private func filterTitle(_ f: ReviewFilter) -> String {
        switch f {
        case .unclassifiedOnly: return "To Review (\(toReviewCount))"
        case .confirm: return "To Confirm (\(toConfirmCount))"
        default: return f.rawValue
        }
    }

    // MARK: - Session stats

    private var stats: ReviewSessionStats {
        get { (try? JSONDecoder().decode(ReviewSessionStats.self, from: Data(statsJSON.utf8))) ?? ReviewSessionStats() }
        nonmutating set {
            if let data = try? JSONEncoder().encode(newValue), let json = String(data: data, encoding: .utf8) {
                statsJSON = json
            }
        }
    }

    /// Tallies whether the model's guess was right; confident (To Confirm) guesses separately.
    private func countGuess(_ right: Bool?, confident: Bool, undo: Bool = false) {
        guard let right else { return }
        var s = stats
        let d = undo ? -1 : 1
        if confident {
            s.confirmTotal = max(0, s.confirmTotal + d)
            if right { s.confirmRight = max(0, s.confirmRight + d) }
        } else {
            s.guessTotal = max(0, s.guessTotal + d)
            if right { s.guessRight = max(0, s.guessRight + d) }
        }
        stats = s
    }

    // MARK: - Data Loading

    private func loadImages() {
        undoStack = []
        steps = []
        handled = 0
        guard let model = appState.selectedModel else {
            items = []
            currentIndex = 0
            currentImage = nil
            return
        }

        var loaded: [ReviewItem] = []
        for headstamp in model.headstamps {
            for url in appState.storage.listImages(for: headstamp, in: model) {
                let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                loaded.append(ReviewItem(imageURL: url, actualLabel: headstamp.name, created: created))
            }
        }

        // Cases saved during runs: "<uuid>__<prediction>__<percent>.png".
        func runCase(_ url: URL, pile: ReviewItem.Pile) -> ReviewItem {
            var item = ReviewItem(imageURL: url, actualLabel: pile == .confirm ? "_confirm" : "_unclassified", pile: pile)
            item.created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            if let guess = StorageManager.runCaseGuess(url) {
                item.prediction = guess.prediction
                item.confidence = guess.confidence
                item.savedConfidence = guess.confidence
            }
            return item
        }
        loaded += appState.storage.listUnclassifiedImages(in: model).map { runCase($0, pile: .review) }
        loaded += appState.storage.listConfirmImages(in: model).map { runCase($0, pile: .confirm) }

        items = loaded
        currentIndex = 0
        // Open on a pile that has something in it.
        if filter == .unclassifiedOnly, toReviewCount == 0, toConfirmCount > 0 { filter = .confirm }
        else if filter == .confirm, toConfirmCount == 0, toReviewCount > 0 { filter = .unclassifiedOnly }
        appState.ml.ensureLoaded(model, storage: appState.storage)
        appState.refreshReviewCount()
        // loadCurrentImage() runs from onChange(of: currentItem?.id).
    }

    private func loadCurrentImage() {
        newHeadstampName = ""
        guard let item = currentItem else {
            currentImage = nil
            targetID = nil
            return
        }
        // Run cases: pre-select the model's guess. Training photos: their current label, so ⏎
        // never moves a photo you didn't mean to move.
        targetID = item.isRunCase ? item.prediction.flatMap(headstamp(named:))?.id : headstamp(named: item.actualLabel)?.id
        if let name = pendingTargetName {
            // Brought back by Previous/Undo: select what you had chosen for it.
            targetID = headstamp(named: name)?.id ?? targetID
            pendingTargetName = nil
        }

        if let model = appState.selectedModel, let cg = appState.reviewImage(at: item.imageURL, for: model) {
            currentImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        } else {
            currentImage = NSImage(contentsOf: item.imageURL)
        }

        if appState.ml.isModelLoaded && item.prediction == nil {
            runPrediction()
        }
    }

    private func headstamp(named name: String) -> Headstamp? {
        appState.selectedModel?.headstamps.first { $0.name == name }
    }

    // MARK: - Prediction

    private func runPrediction() {
        guard let item = currentItem,
              let cgImage = currentImage?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        isLoadingPrediction = true
        Task {
            defer { isLoadingPrediction = false }
            guard let result = try? await appState.ml.predict(image: cgImage),
                  let index = items.firstIndex(where: { $0.id == item.id }) else { return }
            items[index].prediction = result.classification
            items[index].confidence = result.confidence
            if item.isRunCase, currentItem?.id == item.id, targetID == nil {
                targetID = headstamp(named: result.classification)?.id
            }
        }
    }

    // MARK: - Actions

    private var primaryTitle: String {
        guard let item = currentItem else { return "File & Next" }
        if item.pile == .confirm { return targetName == item.prediction ? "Confirm & Next" : "File & Next" }
        if item.isRunCase { return "File & Next" }
        if let name = targetName, name != item.actualLabel { return "Move & Next" }
        return "Keep & Next"
    }

    private var primaryHelp: String {
        guard let item = currentItem else { return "" }
        if item.pile == .confirm { return "Right? Add it to the chosen headstamp's training photos and go to the next (⏎)" }
        if item.isRunCase { return "Add this photo to the chosen headstamp's training photos and go to the next (⏎)" }
        return primaryTitle == "Move & Next"
            ? "Move this photo to the chosen headstamp and go to the next (⏎)"
            : "The label is right; go to the next (⏎)"
    }

    /// Name the photo will be filed under: the typed one (matched to an existing headstamp), else the picked one.
    private var targetName: String? {
        if !typedName.isEmpty, let model = appState.selectedModel {
            return TrainView.existingHeadstamp(matching: typedName, in: model)?.name ?? typedName
        }
        return targetID.flatMap { id in appState.selectedModel?.headstamps.first { $0.id == id } }?.name
    }

    private var canFile: Bool {
        guard currentItem != nil else { return false }
        if !typedName.isEmpty { return !typedName.hasPrefix("_") }
        return targetID != nil
    }

    private var canSkip: Bool { currentItem != nil && currentIndex < filteredItems.count - 1 }

    /// The headstamp to file under, creating the typed one if it's new.
    private func resolveTarget(created: inout UUID?) -> Headstamp? {
        guard var model = appState.selectedModel else { return nil }
        if !typedName.isEmpty {
            if let existing = TrainView.existingHeadstamp(matching: typedName, in: model) { return existing }
            guard !typedName.hasPrefix("_") else { return nil }
            let newHeadstamp = Headstamp(name: typedName, modelId: model.id)
            model.addHeadstamp(newHeadstamp)
            appState.updateModel(model)
            created = newHeadstamp.id
            return newHeadstamp
        }
        return targetID.flatMap { id in model.headstamps.first { $0.id == id } }
    }

    private func primaryAction() {
        guard let item = currentItem, canFile else { return }
        var created: UUID?
        guard let target = resolveTarget(created: &created) else { return }
        newHeadstampName = ""
        nameFocused = false
        if !item.isRunCase && target.name == item.actualLabel {
            keep(item)
        } else {
            file(item, under: target, createdHeadstampID: created)
        }
    }

    private func keep(_ item: ReviewItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].kept = true
        let right = item.prediction.map { $0 == item.actualLabel }
        stats.kept += 1
        countGuess(right, confident: false)
        pushUndo(ReviewUndo(kind: .kept, item: item, masterIndex: index, nowAt: nil, label: item.actualLabel,
                            guessRight: right, createdHeadstampID: nil))
        advance()
    }

    private func file(_ item: ReviewItem, under target: Headstamp, createdHeadstampID: UUID?) {
        guard let model = appState.selectedModel,
              let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        guard let newURL = appState.storage.moveImage(at: item.imageURL, toHeadstamp: target, in: model) else {
            appState.showError("Couldn't move the photo to \(target.name).")
            return
        }
        // Counts from disk, so they can't drift.
        appState.updateModel(appState.storage.reconcileImageCounts(model))
        appState.refreshReviewCount()

        items.remove(at: index)
        handled += 1
        let right = item.prediction.map { $0 == target.name }
        switch item.pile {
        case .confirm: stats.confirmed += 1
        case .review: stats.filed += 1
        case nil: stats.moved += 1
        }
        countGuess(right, confident: item.pile == .confirm)
        pushUndo(ReviewUndo(kind: item.isRunCase ? .filed : .moved, item: item, masterIndex: index, nowAt: newURL,
                            label: target.name, guessRight: right, createdHeadstampID: createdHeadstampID))
        clampIndex()  // the next photo slid into this position
    }

    private func skip() {
        guard canSkip else { return }
        stats.skipped += 1
        steps.append(.skipped)
        advance()
    }

    private func deleteCurrent() {
        guard let item = currentItem, let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        var trashed: NSURL?
        do {
            try FileManager.default.trashItem(at: item.imageURL, resultingItemURL: &trashed)
        } catch {
            appState.showError("Couldn't delete the photo: \(error.localizedDescription)")
            return
        }
        if !item.isRunCase, let model = appState.selectedModel {
            appState.updateModel(appState.storage.reconcileImageCounts(model))
        }
        appState.refreshReviewCount()

        items.remove(at: index)
        handled += 1
        stats.deleted += 1
        pushUndo(ReviewUndo(kind: .deleted, item: item, masterIndex: index, nowAt: trashed as URL?,
                            label: item.actualLabel, guessRight: nil, createdHeadstampID: nil))
        clampIndex()
    }

    private func pushUndo(_ undo: ReviewUndo) {
        undoStack.append(undo)
        if undoStack.count > 50 { undoStack.removeFirst(undoStack.count - 50) }
        steps.append(.acted(undo.id))
    }

    /// Reverses the last action and shows that photo again.
    private func undo() {
        let shownBefore = currentItem?.id
        guard let last = undoStack.popLast() else { return }
        switch last.kind {
        case .kept:
            if let index = items.firstIndex(where: { $0.id == last.item.id }) { items[index].kept = false }
            stats.kept = max(0, stats.kept - 1)
        case .filed, .moved, .deleted:
            guard let now = last.nowAt else { return }
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: last.item.imageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: now, to: last.item.imageURL)
            } catch {
                appState.showError("Couldn't undo: \(error.localizedDescription)")
                return
            }
            items.insert(last.item, at: min(last.masterIndex, items.count))
            handled = max(0, handled - 1)
            var s = stats
            switch last.kind {
            case .filed where last.item.pile == .confirm: s.confirmed = max(0, s.confirmed - 1)
            case .filed: s.filed = max(0, s.filed - 1)
            case .moved: s.moved = max(0, s.moved - 1)
            default: s.deleted = max(0, s.deleted - 1)
            }
            stats = s
            // A headstamp typed just for this photo goes away again if nothing else is in it.
            if let id = last.createdHeadstampID, let model = appState.selectedModel,
               let created = model.headstamps.first(where: { $0.id == id }),
               appState.storage.countImages(for: created, in: model) == 0 {
                appState.deleteHeadstamp(id)
            }
            if let model = appState.selectedModel {
                appState.updateModel(appState.storage.reconcileImageCounts(model))
            }
            appState.refreshReviewCount()
        }
        countGuess(last.guessRight, confident: last.item.pile == .confirm, undo: true)
        if let index = filteredItems.firstIndex(where: { $0.id == last.item.id }) {
            currentIndex = index
        }
        // Select the label you'd given it (not for deletes: those had none).
        if last.kind != .deleted {
            if shownBefore == last.item.id {
                targetID = headstamp(named: last.label)?.id ?? targetID  // same photo: no reload coming
            } else {
                pendingTargetName = last.label
            }
        }
    }

    private func performClearPile() {
        guard let model = appState.selectedModel else { return }
        let pile: ReviewItem.Pile = filter == .confirm ? .confirm : .review
        if pile == .confirm {
            appState.storage.clearConfirmImages(in: model)
        } else {
            appState.storage.clearUnclassifiedImages(in: model)
        }
        items.removeAll { $0.pile == pile }
        handled = 0
        undoStack.removeAll { $0.item.pile == pile && $0.kind == .deleted }
        appState.refreshReviewCount()
        clampIndex()
    }

    // MARK: - Navigation

    private var canGoBack: Bool { currentIndex > 0 || !undoStack.isEmpty }

    /// Retraces your steps: back over a skipped photo, or brings back one you filed, kept or
    /// deleted (filing removes it from the pile, so "back" means undoing that).
    private func goToPrevious() {
        while let step = steps.popLast() {
            switch step {
            case .skipped:
                if currentIndex > 0 {
                    currentIndex -= 1
                    return
                }
            case .acted(let id):
                // Stale if ⌘Z already undid it.
                if undoStack.last?.id == id {
                    undo()
                    return
                }
            }
        }
        if currentIndex > 0 {
            currentIndex -= 1
        } else if !undoStack.isEmpty {
            undo()
        }
    }

    private func advance() {
        if currentIndex < filteredItems.count - 1 { currentIndex += 1 }
    }

    private func clampIndex() {
        let count = filteredItems.count
        if currentIndex >= count { currentIndex = max(0, count - 1) }
    }
}

// MARK: - Session Stats Popover

private struct ReviewSessionStatsView: View {
    let stats: ReviewSessionStats

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Session Stats")
                .font(.headline)
            Divider()
            row("Filed from To Review", stats.filed)
            row("Confirmed from To Confirm", stats.confirmed)
            row("Kept (label was right)", stats.kept)
            row("Moved to another headstamp", stats.moved)
            row("Deleted", stats.deleted)
            row("Skipped", stats.skipped)
            Divider()
            row("Reviewed", stats.reviewed).font(.headline)
            if stats.guessTotal > 0 {
                Text("Unsure guesses right: \(stats.guessRight) of \(stats.guessTotal)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if stats.confirmTotal > 0 {
                Text("Confident guesses right: \(stats.confirmRight) of \(stats.confirmTotal)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(minWidth: 240)
    }

    private func row(_ title: String, _ value: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(value)")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }
}
