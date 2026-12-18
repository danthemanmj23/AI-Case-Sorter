//
//  AICaseSorterApp.swift
//  AICaseSorter
//

import SorterKit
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
            CommandGroup(replacing: .newItem) {
                Button("New Model…") { appState.showNewModel = true }
                    .keyboardShortcut("n", modifiers: .command)
            }

            CommandMenu("Run") {
                Button(appState.runEngine.phase.isActive ? "Stop Sorting" : "Start Sorting") {
                    if appState.runEngine.phase.isActive { appState.stopRun() } else { appState.startRun() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(appState.runEngine.phase.isActive ? appState.runEngine.stopRequested : appState.runBlocker != nil)

                Button("Feed One Case") { Task { await appState.serial.feedNext() } }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(!appState.serial.connectionState.isConnected || appState.runEngine.phase.isActive)
            }

            CommandMenu("Hardware") {
                Button("Connect Sorter") {
                    Task { await appState.serial.connectToFirstAvailable() }
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(appState.serial.connectionState.isConnected)

                Button("Disconnect Sorter") {
                    appState.serial.disconnect()
                }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(!appState.serial.connectionState.isConnected)

                Divider()

                Button("Home Feeder and Arm") {
                    Task { await appState.serial.homeAll() }
                }
                .disabled(!appState.serial.connectionState.isConnected || appState.runEngine.phase.isActive)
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
