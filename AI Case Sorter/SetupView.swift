//
//  SetupView.swift
//  AICaseSorter
//
//  Setup step (main window): camera, light, live rim detection, calibration and the active
//  model's processing. Legacy models get the original fine-tuning view.
//

import SorterKit
import SwiftUI

struct SetupView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        if let model = appState.selectedModel, !model.isV2 {
            LegacyFineTuningView()
        } else {
            FineTuningV2View()
        }
    }
}
