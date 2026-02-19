//
//  ReviewView.swift
//  AICaseSorter
//

import SwiftUI
import AppKit

// MARK: - Review Data Types

enum ReviewStatus {
    case pending, confirmed, reassigned(String), deleted, skipped
}

struct ReviewItem: Identifiable {
    let id = UUID()
    let imageURL: URL
    let actualLabel: String
    var prediction: String?
    var confidence: Double?
    var status: ReviewStatus = .pending
}

// MARK: - Filter Mode

enum ReviewFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case mismatchesOnly = "Mismatches Only"
    case unclassifiedOnly = "Unclassified Only"

    var id: String { rawValue }
}

// MARK: - ReviewView

struct ReviewView: View {
    @EnvironmentObject var appState: AppState

    @State private var items: [ReviewItem] = []
    @State private var currentIndex = 0
    @State private var currentImage: NSImage?
    @State private var isLoadingPrediction = false
    @State private var autoAdvance = true
    @State private var filter: ReviewFilter = .all
    @State private var reassignTarget: Headstamp?
    @State private var showDeleteConfirm = false
    @State private var showClearUnclassifiedConfirm = false

    // Session stats
    @State private var confirmedCount = 0
    @State private var reassignedCount = 0
    @State private var deletedCount = 0
    @State private var skippedCount = 0
    @State private var unclassifiedReassignedThisSession = false

    var body: some View {
        VStack(spacing: 0) {
            // Top model bar
            modelBar

            Divider()

            if appState.selectedModel == nil {
                emptyModelState
            } else if filteredItems.isEmpty {
                emptyImagesState
            } else {
                // Main content
                HStack(spacing: 0) {
                    // Left — image display
                    imageDisplay
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    Divider()

                    // Right — review panel
                    ScrollView {
                        VStack(spacing: 12) {
                            if unclassifiedReassignedThisSession {
                                HStack(spacing: 8) {
                                    Image(systemName: "brain")
                                        .foregroundStyle(.orange)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("New training data added")
                                            .font(.caption)
                                            .fontWeight(.medium)
                                        Text("Retrain your model in the Train tab to use the reclassified images.")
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

                            predictionCard
                            actualLabelCard
                            actionCard
                            progressCard
                        }
                        .padding(12)
                    }
                    .frame(width: 320)
                }
            }

            Divider()

            // Bottom bar
            bottomBar
        }
        .navigationTitle("Review")
        .onAppear {
            loadImages()
        }
        .onChange(of: appState.selectedModel) { _, _ in
            loadImages()
        }
        .onChange(of: currentIndex) { _, _ in
            loadCurrentImage()
        }
        .onChange(of: filter) { _, _ in
            // Reset to first item when filter changes
            currentIndex = 0
            loadCurrentImage()
        }
        .alert("Delete Image", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) { performDelete() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This will permanently remove the image file. This cannot be undone.")
        }
        .alert("Clear Unclassified", isPresented: $showClearUnclassifiedConfirm) {
            Button("Clear All", role: .destructive) { performClearUnclassified() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This will remove all unclassified images. This cannot be undone.")
        }
    }

    // MARK: - Filtered Items

    private var filteredItems: [ReviewItem] {
        switch filter {
        case .all:
            return items
        case .mismatchesOnly:
            return items.filter { item in
                guard let prediction = item.prediction else { return true }
                return prediction != item.actualLabel
            }
        case .unclassifiedOnly:
            return items.filter { $0.actualLabel == "_unclassified" }
        }
    }

    private var currentItem: ReviewItem? {
        guard !filteredItems.isEmpty, currentIndex >= 0, currentIndex < filteredItems.count else {
            return nil
        }
        return filteredItems[currentIndex]
    }

    // MARK: - Model Bar

    private var modelBar: some View {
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
    }

    // MARK: - Empty States

    private var emptyModelState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "checklist.checked")
                .font(.system(size: 48))
                .foregroundStyle(.tertiary)
            Text("Select a Model to Review")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text("Choose a trained model from the picker above to review its training images and predictions.")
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
            if filter == .mismatchesOnly {
                Text("No Mismatches Found")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Text("All predictions match their actual labels, or predictions haven't been run yet.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            } else if filter == .unclassifiedOnly {
                Text("No Unclassified Images")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Text("No images were set aside during sorting. Images below the confidence threshold or without slot assignments will appear here.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            } else {
                Text("No Images to Review")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Text("This model has no training images. Use the Train tab to capture images first.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Image Display

    private var imageDisplay: some View {
        VStack {
            if let image = currentImage {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(16)
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Loading image...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.05))
    }

    // MARK: - Prediction Card

    private var predictionCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if isLoadingPrediction {
                    HStack {
                        ProgressView()
                            .controlSize(.small)
                        Text("Predicting...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if let item = currentItem, let prediction = item.prediction {
                    HStack {
                        Text(prediction)
                            .font(.system(.body, design: .rounded, weight: .semibold))
                        Spacer()
                        if let confidence = item.confidence {
                            Text("\(Int(confidence * 100))%")
                                .font(.system(.body, design: .rounded, weight: .bold))
                                .foregroundStyle(confidence >= 0.5 ? .green : .orange)
                        }
                    }

                    if let item = currentItem, item.actualLabel != "_unclassified" {
                        let matches = prediction == item.actualLabel
                        HStack(spacing: 4) {
                            Image(systemName: matches ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(matches ? .green : .red)
                            Text(matches ? "Matches actual label" : "Does not match actual label")
                                .font(.caption)
                                .foregroundStyle(matches ? .green : .red)
                        }
                    }
                } else {
                    HStack {
                        Text("No prediction")
                            .foregroundStyle(.tertiary)
                        Spacer()
                        if appState.ml.isModelLoaded {
                            Button("Predict") {
                                runPrediction()
                            }
                            .controlSize(.small)
                        } else {
                            Text("Model not loaded")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
        } label: {
            Label("Prediction", systemImage: "sparkle.magnifyingglass")
                .font(.subheadline.weight(.medium))
        }
    }

    // MARK: - Actual Label Card

    private var actualLabelCard: some View {
        GroupBox {
            if let item = currentItem {
                HStack {
                    if item.actualLabel == "_unclassified" {
                        Image(systemName: "questionmark.folder.fill")
                            .foregroundStyle(.orange)
                        Text("Unclassified")
                            .font(.system(.body, design: .rounded, weight: .medium))
                            .foregroundStyle(.orange)
                        Spacer()
                        Text("Needs Review")
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.orange.opacity(0.15))
                            )
                            .foregroundStyle(.orange)
                    } else {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(.secondary)
                        Text(item.actualLabel)
                            .font(.system(.body, design: .rounded, weight: .medium))
                        Spacer()
                    }
                }
            } else {
                Text("—")
                    .foregroundStyle(.tertiary)
            }
        } label: {
            Label("Actual Label", systemImage: "tag")
                .font(.subheadline.weight(.medium))
        }
    }

    // MARK: - Action Card

    private var actionCard: some View {
        GroupBox {
            VStack(spacing: 10) {
                // Confirm button
                Button {
                    confirmCurrent()
                } label: {
                    Label("Confirm Correct", systemImage: "checkmark.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.regular)
                .disabled(currentItem == nil)
                .keyboardShortcut(.return, modifiers: [])

                Divider()

                // Reassign
                VStack(alignment: .leading, spacing: 6) {
                    Text("Reassign to:")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Picker("", selection: $reassignTarget) {
                        Text("Select headstamp...").tag(nil as Headstamp?)
                        if let m = appState.selectedModel {
                            ForEach(m.headstamps.sorted(by: {
                                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                            })) { hs in
                                Text(hs.name).tag(hs as Headstamp?)
                            }
                        }
                    }
                    .labelsHidden()

                    Button {
                        reassignCurrent()
                    } label: {
                        Label("Move to Selected", systemImage: "arrow.right.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.regular)
                    .disabled(currentItem == nil || reassignTarget == nil || reassignTarget?.name == currentItem?.actualLabel)
                }

                Divider()

                // Delete
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Label("Delete Image", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.regular)
                .disabled(currentItem == nil)
                .keyboardShortcut(.delete, modifiers: [])
            }
        } label: {
            Label("Actions", systemImage: "bolt.fill")
                .font(.subheadline.weight(.medium))
        }
    }

    // MARK: - Progress Card

    private var progressCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Image")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(min(currentIndex + 1, filteredItems.count)) of \(filteredItems.count)")
                        .font(.system(.body, design: .rounded, weight: .medium))
                }

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("\(confirmedCount) confirmed", systemImage: "checkmark.circle")
                            .foregroundStyle(.green)
                        Label("\(reassignedCount) reassigned", systemImage: "arrow.right.circle")
                            .foregroundStyle(.orange)
                    }
                    Spacer()
                    VStack(alignment: .leading, spacing: 2) {
                        Label("\(deletedCount) deleted", systemImage: "trash")
                            .foregroundStyle(.red)
                        Label("\(skippedCount) skipped", systemImage: "forward")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)

                if confirmedCount + reassignedCount > 0 {
                    Divider()
                    let total = confirmedCount + reassignedCount
                    let accuracy = Double(confirmedCount) / Double(total)
                    HStack {
                        Text("Accuracy")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(accuracy * 100))%")
                            .font(.system(.body, design: .rounded, weight: .bold))
                            .foregroundStyle(accuracy >= 0.8 ? .green : accuracy >= 0.5 ? .orange : .red)
                    }
                    .font(.caption)
                }
            }
        } label: {
            Label("Progress", systemImage: "chart.bar")
                .font(.subheadline.weight(.medium))
        }
    }

    // MARK: - Bottom Bar

    private var bottomBar: some View {
        HStack(spacing: 16) {
            // Navigation
            Button {
                goToPrevious()
            } label: {
                Label("Previous", systemImage: "chevron.left")
            }
            .disabled(currentIndex <= 0 || filteredItems.isEmpty)
            .keyboardShortcut(.leftArrow, modifiers: [])

            Button {
                goToNext()
            } label: {
                Label("Next", systemImage: "chevron.right")
            }
            .disabled(currentIndex >= filteredItems.count - 1 || filteredItems.isEmpty)
            .keyboardShortcut(.rightArrow, modifiers: [])

            Divider()
                .frame(height: 16)

            Toggle("Auto-advance", isOn: $autoAdvance)
                .toggleStyle(.checkbox)

            Divider()
                .frame(height: 16)

            Picker("Filter:", selection: $filter) {
                ForEach(ReviewFilter.allCases) { f in
                    Text(f.rawValue).tag(f)
                }
            }
            .frame(maxWidth: 200)

            if filter == .unclassifiedOnly {
                Button(role: .destructive) {
                    showClearUnclassifiedConfirm = true
                } label: {
                    Label("Clear Unclassified", systemImage: "trash")
                        .font(.caption)
                }
                .disabled(filteredItems.isEmpty)
            }

            Spacer()

            let reviewed = confirmedCount + reassignedCount + deletedCount + skippedCount
            Text("Session: \(reviewed) reviewed")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.secondary.opacity(0.1))
                )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: - Data Loading

    private func loadImages() {
        guard let model = appState.selectedModel else {
            items = []
            currentIndex = 0
            currentImage = nil
            return
        }

        var loadedItems: [ReviewItem] = []

        for headstamp in model.headstamps {
            let pngs = appState.storage.listImages(for: headstamp, in: model)
            for url in pngs {
                loadedItems.append(ReviewItem(imageURL: url, actualLabel: headstamp.name))
            }
        }

        // Load unclassified images with prediction/confidence parsed from filename
        let unclassifiedURLs = appState.storage.listUnclassifiedImages(in: model)
        for url in unclassifiedURLs {
            let basename = url.deletingPathExtension().lastPathComponent
            let parts = basename.components(separatedBy: "__")
            var prediction: String? = nil
            var confidence: Double? = nil
            if parts.count >= 3 {
                prediction = parts[1]
                if let pct = Int(parts[2]) {
                    confidence = Double(pct) / 100.0
                }
            }
            var item = ReviewItem(imageURL: url, actualLabel: "_unclassified")
            item.prediction = prediction
            item.confidence = confidence
            loadedItems.append(item)
        }

        items = loadedItems.shuffled()
        currentIndex = 0
        confirmedCount = 0
        reassignedCount = 0
        deletedCount = 0
        skippedCount = 0
        unclassifiedReassignedThisSession = false

        // Load model for predictions if trained
        if let path = model.trainedModelPath {
            try? appState.ml.loadModel(from: URL(fileURLWithPath: path))
        }

        loadCurrentImage()
    }

    private func loadCurrentImage() {
        guard let item = currentItem else {
            currentImage = nil
            return
        }

        currentImage = NSImage(contentsOf: item.imageURL)

        // Auto-predict if model is loaded
        if appState.ml.isModelLoaded && item.prediction == nil {
            runPrediction()
        }
    }

    // MARK: - Prediction

    private func runPrediction() {
        guard let item = currentItem,
              let nsImage = currentImage,
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return
        }

        isLoadingPrediction = true

        Task {
            do {
                let result = try await appState.ml.predict(image: cgImage)

                // Update the item in the main items array
                if let mainIndex = items.firstIndex(where: { $0.id == item.id }) {
                    items[mainIndex].prediction = result.classification
                    items[mainIndex].confidence = result.confidence
                }
            } catch {
                // Prediction failed silently
            }
            isLoadingPrediction = false
        }
    }

    // MARK: - Actions

    private func confirmCurrent() {
        guard let item = currentItem,
              let mainIndex = items.firstIndex(where: { $0.id == item.id }) else { return }

        items[mainIndex].status = .confirmed
        confirmedCount += 1

        if autoAdvance {
            advanceToNext()
        }
    }

    private func reassignCurrent() {
        guard let item = currentItem,
              var model = appState.selectedModel,
              let target = reassignTarget else { return }

        // Don't reassign to the same label
        guard target.name != item.actualLabel else { return }

        guard appState.storage.moveImage(at: item.imageURL, toHeadstamp: target, in: model) else {
            appState.showError("Failed to move image to \(target.name)")
            return
        }

        // Update headstamp counts
        let isUnclassified = item.actualLabel == "_unclassified"
        if !isUnclassified {
            if let oldIndex = model.headstamps.firstIndex(where: { $0.name == item.actualLabel }) {
                model.headstamps[oldIndex].imageCount -= 1
            }
        } else {
            unclassifiedReassignedThisSession = true
        }
        if let newIndex = model.headstamps.firstIndex(where: { $0.id == target.id }) {
            model.headstamps[newIndex].imageCount += 1
        }
        appState.updateModel(model)

        // Update item in list
        if let mainIndex = items.firstIndex(where: { $0.id == item.id }) {
            items[mainIndex].status = .reassigned(target.name)
            // Remove from list since it's been moved
            items.remove(at: mainIndex)
        }

        reassignedCount += 1
        reassignTarget = nil

        // Adjust current index if needed
        if currentIndex >= filteredItems.count {
            currentIndex = max(0, filteredItems.count - 1)
        }
        loadCurrentImage()
    }

    private func performDelete() {
        guard let item = currentItem else { return }

        let fm = FileManager.default
        do {
            try fm.removeItem(at: item.imageURL)
        } catch {
            appState.showError("Failed to delete image: \(error.localizedDescription)")
            return
        }

        // Update headstamp count (skip for unclassified images)
        if item.actualLabel != "_unclassified" {
            if var model = appState.selectedModel {
                if let hsIndex = model.headstamps.firstIndex(where: { $0.name == item.actualLabel }) {
                    model.headstamps[hsIndex].imageCount -= 1
                    appState.updateModel(model)
                }
            }
        }

        // Remove from list
        if let mainIndex = items.firstIndex(where: { $0.id == item.id }) {
            items[mainIndex].status = .deleted
            items.remove(at: mainIndex)
        }

        deletedCount += 1

        // Adjust current index if needed
        if currentIndex >= filteredItems.count {
            currentIndex = max(0, filteredItems.count - 1)
        }
        loadCurrentImage()
    }

    private func performClearUnclassified() {
        guard let model = appState.selectedModel else { return }
        appState.storage.clearUnclassifiedImages(in: model)

        // Remove all unclassified items from the list
        items.removeAll { $0.actualLabel == "_unclassified" }

        // Adjust current index if needed
        if currentIndex >= filteredItems.count {
            currentIndex = max(0, filteredItems.count - 1)
        }
        loadCurrentImage()
    }

    // MARK: - Navigation

    private func goToPrevious() {
        guard currentIndex > 0 else { return }
        currentIndex -= 1
    }

    private func goToNext() {
        guard currentIndex < filteredItems.count - 1 else { return }
        currentIndex += 1
    }

    private func advanceToNext() {
        if currentIndex < filteredItems.count - 1 {
            currentIndex += 1
        }
    }
}
