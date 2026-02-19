//
//  AdvancedSettingsTab.swift
//  AICaseSorter
//

import SwiftUI

struct AdvancedSettingsTab: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        Form {
            Section("Feed Motor") {
                HStack {
                    Text("Feed Cycle Steps:")
                    Stepper("\(appState.serial.config.feedCycleSteps)", value: $appState.serial.config.feedCycleSteps, in: 1...200)
                }
                HStack {
                    Text("Feed Homing Offset:")
                    Stepper("\(appState.serial.config.feedHomingOffset)", value: $appState.serial.config.feedHomingOffset, in: 0...50)
                }
                HStack {
                    Text("Feed Settle Delay (ms):")
                    Stepper("\(appState.serial.config.feedSettleDelay)", value: $appState.serial.config.feedSettleDelay, in: 100...2000, step: 50)
                }
            }

            Section("Sort Motor") {
                HStack {
                    Text("Slot Step Inc:")
                    Stepper("\(appState.serial.config.slotStepInc)", value: $appState.serial.config.slotStepInc, in: 1...100)
                }
                HStack {
                    Text("Sort Homing Offset:")
                    Stepper("\(appState.serial.config.sortHomingOffset)", value: $appState.serial.config.sortHomingOffset, in: 0...50)
                }
            }

            Section("Timing") {
                HStack {
                    Text("Slot Drop Delay (ms):")
                    Stepper("\(appState.serial.config.slotDropDelay)", value: $appState.serial.config.slotDropDelay, in: 0...2000, step: 50)
                }
                HStack {
                    Text("Notification Delay (ms):")
                    Stepper("\(appState.serial.config.notificationDelay)", value: $appState.serial.config.notificationDelay, in: 0...500, step: 10)
                }
                HStack {
                    Text("Motor Standby (sec):")
                    Stepper("\(appState.serial.config.motorStandby)", value: $appState.serial.config.motorStandby, in: 0...60)
                }
            }

            Section("System") {
                HStack {
                    Text("Slot Count:")
                    Stepper("\(appState.serial.config.slotCount)", value: $appState.serial.config.slotCount, in: 2...8)
                }

                Toggle("Initialize Settings on Startup", isOn: $appState.serial.config.initializeOnStartup)

                HStack {
                    Button("Save Settings") {
                        Task { await appState.serial.saveSettings() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!appState.serial.connectionState.isConnected)
                }
            }
        }
        .formStyle(.grouped)
    }
}
