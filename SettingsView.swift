//
//  SettingsView.swift
//  AICaseSorter
//

import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        TabView {
            HardwareSettingsTab()
                .tabItem { Label("Hardware", systemImage: "cpu") }
                .environmentObject(appState)

            CameraSettingsTab()
                .tabItem { Label("Camera", systemImage: "camera") }
                .environmentObject(appState)

            FineTuningSettingsTab()
                .tabItem { Label("Fine Tuning", systemImage: "slider.horizontal.3") }
                .environmentObject(appState)

            AdvancedSettingsTab()
                .tabItem { Label("Advanced", systemImage: "gearshape.2") }
                .environmentObject(appState)
        }
        .frame(minWidth: 650, minHeight: 500)
    }
}
