//
//  LabelingPanels.swift
//  AICaseSorter
//
//  Inspector pieces shared by Train and Review, so both screens look and behave the same.
//

import SorterKit
import SwiftUI

/// Photos per headstamp in readiness colors; click one to pick it as the label.
struct HeadstampCountsBox: View {
    let model: HeadstampModel
    let selectedID: UUID?
    let select: (Headstamp) -> Void

    var body: some View {
        GroupBox {
            FlowLayout(spacing: 6) {
                ForEach(model.headstamps.sorted(by: { $0.imageCount > $1.imageCount })) { hs in
                    HStack(spacing: 4) {
                        Text(hs.name)
                            .fontWeight(selectedID == hs.id ? .bold : .regular)
                        Text("\(hs.imageCount)")
                            .foregroundStyle(TrainView.readinessColor(hs.imageCount))
                            .fontWeight(hs.imageCount >= TrainView.readyCount ? .semibold : .regular)
                        if hs.imageCount >= TrainView.readyCount {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.blue)
                        }
                    }
                    .help(TrainView.readinessHelp(hs.imageCount))
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        selectedID == hs.id ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08),
                        in: Capsule()
                    )
                    .onTapGesture { select(hs) }
                }
            }
        } label: {
            HStack {
                Label("Image Counts", systemImage: "photo.stack")
                    .font(.subheadline.weight(.medium))
                Spacer()
                let ready = model.headstamps.filter { $0.imageCount >= TrainView.readyCount }.count
                Text("\(ready) of \(model.headstamps.count) ready")
                    .font(.caption)
                    .foregroundStyle(ready > 0 ? .blue : .secondary)
                    .help("Ready = \(TrainView.readyCount)+ photos. Orange = under \(MLManager.minimumImages), too few to sort reliably.")
            }
        }
    }
}

/// "N new images since last training" banner, the Train Model button, and its progress sheet.
struct TrainingBox: View {
    @EnvironmentObject var appState: AppState
    @State private var showTraining = false

    var body: some View {
        VStack(spacing: 12) {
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
                        guard let model = appState.selectedModel else { return }
                        showTraining = true
                        Task { await appState.train(model) }
                    } label: {
                        Label("Train Model", systemImage: "brain")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(appState.selectedModel == nil || (appState.selectedModel?.totalImageCount ?? 0) < 10
                              || appState.ml.isTraining)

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
        .sheet(isPresented: $showTraining) {
            TrainingProgressSheet { showTraining = false }
        }
    }
}

private struct TrainingProgressSheet: View {
    @EnvironmentObject var appState: AppState
    let done: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Text("Training").font(.headline)
            if appState.ml.isTraining {
                ProgressView(value: min(max(appState.ml.trainingProgress, 0), 1))
                    .progressViewStyle(.linear)
                Text(appState.ml.trainingStatus)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                if appState.ml.trainingStatus == "Complete!" {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.blue)
                }
                Text(appState.ml.trainingStatus)
                    .foregroundStyle(.secondary)
                if let note = appState.ml.trainingNote {
                    ScrollView {
                        Text(note)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 220)
                }
                Button("Done", action: done)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .frame(width: 520)
        .frame(minHeight: 200)
    }
}
