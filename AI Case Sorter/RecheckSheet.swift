//
//  RecheckSheet.swift
//  AICaseSorter
//
//  Re-check the To Review pile with the current (retrained) model and clear what now passes.
//

import SorterKit
import SwiftUI

struct RecheckSheet: View {
    @EnvironmentObject var appState: AppState
    let model: HeadstampModel
    let finished: () -> Void

    @State private var results: [AppState.RecheckResult]?
    @State private var progress = (done: 0, total: 0)
    @State private var threshold = 60.0
    @State private var keepForShort = true
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Re-check To Review").font(.headline)
            Text("Runs the current model over every photo waiting in To Review and decides each one the way a run would (\(rotationText), headstamps that share a bin added together).")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if model.hasUntrainedImages {
                Label("\(model.untrainedImageCount) photos aren't in the model yet. Train first so the re-check uses everything you've labeled.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let results {
                resultsView(results)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                    Text(progress.total == 0 ? "Starting…" : "Checked \(progress.done) of \(progress.total)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack {
                    Spacer()
                    Button("Cancel") { task?.cancel(); finished() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            threshold = Double(appState.runConfig.confidenceFloor)
            task = Task {
                let r = await appState.recheckToReview(model) { done, total in progress = (done, total) }
                if !Task.isCancelled { results = r }
            }
        }
        .onDisappear { task?.cancel() }
    }

    private var rotationText: String {
        appState.runConfig.runMode.usesRotations ? "average of \(appState.runConfig.sampleRotations) rotations" : "single image"
    }

    @ViewBuilder
    private func resultsView(_ results: [AppState.RecheckResult]) -> some View {
        let names = Set(model.headstamps.map(\.name))
        let passing = results.filter { $0.confidence * 100 >= threshold && names.contains($0.label) }
        let plan = self.plan(passing)

        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Passes at")
                Slider(value: $threshold, in: 10...95, step: 5)
                Text("≥ \(Int(threshold))%").monospacedDigit().frame(width: 48, alignment: .trailing)
            }
            Text("Your run's default confidence floor is \(appState.runConfig.confidenceFloor)%.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Text("**\(passing.count) of \(results.count)** now pass.")

        if !passing.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(plan.byHeadstamp, id: \.name) { row in
                        HStack {
                            Text(row.name)
                            Spacer()
                            Text("\(row.count)").monospacedDigit()
                            if keepForShort, row.toConfirm > 0 {
                                Text("· \(row.toConfirm) to confirm")
                                    .foregroundStyle(.blue)
                                    .monospacedDigit()
                            }
                        }
                        .font(.caption)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 150)
            .padding(8)
            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

            Toggle("Keep photos for headstamps under \(TrainView.readyCount) in To Confirm", isOn: $keepForShort)
            Text(keepForShort
                 ? "\(plan.toConfirm) go to To Confirm (a quick ⏎ check adds them as training photos); \(passing.count - plan.toConfirm) go to the Trash."
                 : "All \(passing.count) go to the Trash.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Text("The other \(results.count - passing.count) stay in To Review, now showing the new model's guess.")
            .font(.caption)
            .foregroundStyle(.secondary)

        HStack {
            Spacer()
            Button("Cancel") { finished() }
                .keyboardShortcut(.cancelAction)
            Button(passing.isEmpty ? "Update Guesses" : "Clear \(passing.count) from To Review") {
                appState.applyRecheck(results, threshold: threshold / 100, keepForShort: keepForShort, model: model)
                finished()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }

    /// Mirrors `AppState.applyRecheck`: per headstamp, how many pass and how many fit its shortfall.
    private func plan(_ passing: [AppState.RecheckResult]) -> (byHeadstamp: [(name: String, count: Int, toConfirm: Int)], toConfirm: Int) {
        let quota = appState.confirmShortfall(for: model)
        let counts = Dictionary(grouping: passing, by: \.label).mapValues(\.count)
        let rows = counts.map { name, count in (name: name, count: count, toConfirm: min(count, quota[name] ?? 0)) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
        return (rows, rows.reduce(0) { $0 + $1.toConfirm })
    }
}
