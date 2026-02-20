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

            CommandMenu("Tools") {
                Button("Perfect Model Wizard") {
                    appState.wizardState.isActive = true
                }
                .keyboardShortcut("w", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environmentObject(appState)
                .frame(minWidth: 550, minHeight: 500)
        }
        .defaultPosition(.center)
    }
}
