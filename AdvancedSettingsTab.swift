//
//  AdvancedSettingsTab.swift
//  AICaseSorter
//

import SorterKit
import SwiftUI

struct AdvancedSettingsTab: View {
    @EnvironmentObject var appState: AppState
    @State private var isSyncing = false

    private var connected: Bool { appState.serial.connectionState.isConnected }

    var body: some View {
        Form {
            Section("Feed Motor") {
                BoardSettingStepper(title: "Feed Cycle Steps", key: .feedSteps, value: \.feedCycleSteps, range: 1...200)
                BoardSettingStepper(title: "Feed Homing Offset", key: .feedHomingOffset, value: \.feedHomingOffset, range: 0...50)
                BoardSettingStepper(title: "Feed Motor Current (mA)", key: .feedMotorCurrent, value: \.feedMotorCurrent, range: 100...1800, step: 50)
            }

            Section("Sort Motor") {
                BoardSettingStepper(title: "Arm steps per bin", key: .sortSteps, value: \.slotStepInc, range: 1...100)
                BoardSettingStepper(title: "Sort Homing Offset", key: .sortHomingOffset, value: \.sortHomingOffset, range: 0...50)
                BoardSettingStepper(title: "Sort Motor Current (mA)", key: .sortMotorCurrent, value: \.sortMotorCurrent, range: 100...1800, step: 50)
            }

            Section("Timing") {
                BoardSettingStepper(title: "Bin drop delay (ms)", key: .slotDropDelay, value: \.slotDropDelay, range: 0...2000, step: 50)
                BoardSettingStepper(title: "Notification Delay (ms)", key: .notificationDelay, value: \.notificationDelay, range: 0...1000, step: 10)
                BoardSettingStepper(title: "Brass Debounce Timeout (ms)", key: .debounceTimeout, value: \.debounceTimeout, range: 0...10000, step: 100)
                BoardSettingStepper(title: "Brass Debounce Pause (ms)", key: .debouncePauseTime, value: \.debouncePauseTime, range: 0...5000, step: 50)
                BoardSettingStepper(title: "Motor Standby (sec, 0 = never)", key: .autoMotorStandbyTimeout, value: \.motorStandby, range: 0...600, step: 5)
                HStack {
                    Text("Capture Settle Delay (ms)")
                    Spacer()
                    Stepper("\(appState.serial.config.feedSettleDelay)",
                            value: $appState.serial.config.feedSettleDelay, in: 0...2000, step: 50)
                        .monospacedDigit()
                }
                Text("Extra wait after each feed before the photo is taken. The app always waits for a camera frame captured after the feed finished.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            RawFrameCaptureSection()

            Section("System") {
                HStack {
                    Text("Number of bins (incl. catch-all)")
                    Spacer()
                    Stepper("\(appState.serial.config.slotCount)", value: $appState.serial.config.slotCount, in: 2...11)
                        .monospacedDigit()
                }

                Text("The board has no memory of its own: these settings are saved in the app and sent to the board every time it connects.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Button("Send All to Board") { sync { try await appState.serial.pushProfile() } }
                    Button("Read from Board") { sync { try await appState.serial.adoptBoardSettings() } }
                    if isSyncing { ProgressView().controlSize(.small) }
                }
                .disabled(!connected || isSyncing)

                if !appState.serial.profileMismatches.isEmpty {
                    Label("Board differs: \(appState.serial.profileMismatches.joined(separator: ", "))",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .font(.caption)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func sync(_ work: @escaping () async throws -> Void) {
        isSyncing = true
        Task {
            try? await work()
            isSyncing = false
        }
    }
}
