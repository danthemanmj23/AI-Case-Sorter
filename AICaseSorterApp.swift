//
//  AICaseSorterApp.swift
//  AICaseSorter
//

import SwiftUI

@main
struct AICaseSorterApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
        }
        .windowStyle(.automatic)
        .commands {
            CommandGroup(replacing: .newItem) { }

            CommandMenu("Hardware") {
                Button("Connect") {
                    Task { await appState.serial.connectToFirstAvailable() }
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("Disconnect") {
                    appState.serial.disconnect()
                }
                .keyboardShortcut("k", modifiers: [.command, .shift])

                Divider()

                Button("Home All Motors") {
                    Task { await appState.serial.homeAll() }
                }
            }
        }

        #if os(macOS)
        Settings {
            SettingsView()
                .environmentObject(appState)
        }
        #endif
    }
}

struct SettingsView: View {
    var body: some View {
        TabView {
            Text("General settings").tabItem { Label("General", systemImage: "gear") }
            Text("Hardware settings").tabItem { Label("Hardware", systemImage: "cpu") }
        }
        .frame(width: 400, height: 250)
    }
}
