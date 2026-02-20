//
//  WizardChecklist.swift
//  AICaseSorter
//

import SwiftUI
import Combine

// MARK: - WizardStep

enum WizardStep: Int, CaseIterable, Identifiable {
    case createModel = 0
    case fineTuning
    case captureImages
    case enhanceModel
    case trainModel
    case runSettings

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .createModel: return "Create Base Model"
        case .fineTuning: return "Calibrate Fine Tuning"
        case .captureImages: return "Capture Training Images"
        case .enhanceModel: return "Enhance Model"
        case .trainModel: return "Train Model"
        case .runSettings: return "Configure Run Settings"
        }
    }

    var subtitle: String {
        switch self {
        case .createModel: return "Color mode, Mask Primer"
        case .fineTuning: return "Settings → Fine Tuning"
        case .captureImages: return "10-20 per headstamp"
        case .enhanceModel: return "Rotations & balancing"
        case .trainModel: return "Create ML classifier"
        case .runSettings: return "Assign headstamps to slots"
        }
    }

    var icon: String {
        switch self {
        case .createModel: return "cube.box"
        case .fineTuning: return "slider.horizontal.3"
        case .captureImages: return "camera"
        case .enhanceModel: return "wand.and.stars"
        case .trainModel: return "brain"
        case .runSettings: return "play.circle"
        }
    }

    var targetTab: NavItem? {
        switch self {
        case .createModel: return .models
        case .fineTuning: return nil // opens Settings window
        case .captureImages: return .train
        case .enhanceModel: return .models
        case .trainModel: return .train
        case .runSettings: return .run
        }
    }

    var actionLabel: String? {
        switch self {
        case .fineTuning: return "Open Settings"
        case .captureImages: return "Go to Train"
        case .trainModel: return "Go to Train"
        case .runSettings: return "Go to Run"
        case .createModel: return "Go to Models"
        case .enhanceModel: return "Go to Models"
        }
    }
}

// MARK: - WizardState

@MainActor
class WizardState: ObservableObject {
    @Published var isActive = false
    @Published var isCollapsed = false
    @Published var wizardModelId: UUID?
    @Published var enhancedModelId: UUID?
    @Published var manualCompletions: Set<WizardStep> = []
    @Published var navigationRequest: NavItem?

    func isStepComplete(_ step: WizardStep, appState: AppState) -> Bool {
        if manualCompletions.contains(step) { return true }

        switch step {
        case .createModel:
            guard let id = wizardModelId else { return false }
            return appState.models.contains { $0.id == id }

        case .fineTuning:
            return false // manual only

        case .captureImages:
            guard let id = wizardModelId,
                  let model = appState.models.first(where: { $0.id == id }) else { return false }
            let totalImages = model.headstamps.reduce(0) { $0 + $1.imageCount }
            return totalImages >= 10

        case .enhanceModel:
            guard let id = enhancedModelId else { return false }
            return appState.models.contains { $0.id == id }

        case .trainModel:
            // Check enhanced model first, then base model
            if let enhId = enhancedModelId,
               let model = appState.models.first(where: { $0.id == enhId }),
               model.isTrained {
                return true
            }
            if let baseId = wizardModelId,
               let model = appState.models.first(where: { $0.id == baseId }),
               model.isTrained {
                return true
            }
            return false

        case .runSettings:
            // Any headstamp in any model has a slot assignment
            return appState.models.contains { model in
                model.headstamps.contains { $0.slotAssignment != nil }
            }
        }
    }

    func currentStep(appState: AppState) -> WizardStep? {
        WizardStep.allCases.first { !isStepComplete($0, appState: appState) }
    }

    func completedStepCount(appState: AppState) -> Int {
        WizardStep.allCases.filter { isStepComplete($0, appState: appState) }.count
    }

    func navigateToStep(_ step: WizardStep) {
        if let tab = step.targetTab {
            navigationRequest = tab
        }
    }
}

// MARK: - WizardChecklistView

struct WizardChecklistView: View {
    @ObservedObject var wizardState: WizardState
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            if wizardState.isCollapsed {
                collapsedView
            } else {
                expandedView
            }
            Divider()
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Collapsed View

    private var collapsedView: some View {
        HStack(spacing: 10) {
            Image(systemName: "wand.and.stars")
                .foregroundStyle(Color.accentColor)

            Text("Setup Guide:")
                .fontWeight(.medium)

            if let current = wizardState.currentStep(appState: appState) {
                let completed = wizardState.completedStepCount(appState: appState)
                Text("Step \(completed + 1) of \(WizardStep.allCases.count)")
                    .foregroundStyle(.secondary)

                Text("—")
                    .foregroundStyle(.secondary)

                Text(current.title)
                    .foregroundStyle(.secondary)
            } else {
                Text("All steps complete!")
                    .foregroundStyle(.green)
            }

            Spacer()

            progressDots

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    wizardState.isCollapsed = false
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Expand")

            Button {
                withAnimation {
                    wizardState.isActive = false
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Dismiss")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(height: 36)
    }

    // MARK: - Expanded View

    private var expandedView: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack {
                Image(systemName: "wand.and.stars")
                    .foregroundStyle(Color.accentColor)
                Text("Setup Guide")
                    .font(.headline)

                Spacer()

                let completed = wizardState.completedStepCount(appState: appState)
                Text("\(completed) of \(WizardStep.allCases.count) complete")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        wizardState.isCollapsed = true
                    }
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Collapse")

                Button {
                    withAnimation {
                        wizardState.isActive = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Dismiss")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            // Step list
            VStack(spacing: 0) {
                ForEach(WizardStep.allCases) { step in
                    stepRow(step)
                    if step != WizardStep.allCases.last {
                        Divider().padding(.leading, 44)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Step Row

    private func stepRow(_ step: WizardStep) -> some View {
        let isComplete = wizardState.isStepComplete(step, appState: appState)
        let isCurrent = wizardState.currentStep(appState: appState) == step

        return Button {
            wizardState.navigateToStep(step)
        } label: {
            HStack(spacing: 12) {
                // Status icon
                Image(systemName: isComplete ? "checkmark.circle.fill" : isCurrent ? "circle.inset.filled" : "circle")
                    .foregroundStyle(isComplete ? .green : isCurrent ? Color.accentColor : .secondary)
                    .font(.title3)
                    .frame(width: 24)

                // Step number + title
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("\(step.rawValue + 1). \(step.title)")
                            .fontWeight(isCurrent ? .semibold : .regular)
                            .strikethrough(isComplete, color: .secondary)
                            .foregroundStyle(isComplete ? .secondary : .primary)

                        if isComplete, step == .createModel,
                           let id = wizardState.wizardModelId,
                           let model = appState.models.first(where: { $0.id == id }) {
                            Text("\"\(model.name)\"")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if isCurrent {
                        Text(step.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                // Action buttons
                if step == .fineTuning && !isComplete {
                    Button("Mark Done") {
                        wizardState.manualCompletions.insert(.fineTuning)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    SettingsLink {
                        HStack(spacing: 4) {
                            Image(systemName: "gearshape")
                            Text("Open Settings")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if let label = step.actionLabel, !isComplete {
                    Button {
                        wizardState.navigateToStep(step)
                    } label: {
                        Text(label)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background(
                isCurrent
                    ? Color.accentColor.opacity(0.08)
                    : Color.clear
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Progress Dots

    private var progressDots: some View {
        HStack(spacing: 4) {
            ForEach(WizardStep.allCases) { step in
                Circle()
                    .fill(wizardState.isStepComplete(step, appState: appState) ? Color.green : Color.secondary.opacity(0.3))
                    .frame(width: 8, height: 8)
            }
        }
    }
}
