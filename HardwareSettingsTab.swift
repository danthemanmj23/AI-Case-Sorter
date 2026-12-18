//
//  HardwareSettingsTab.swift
//  AICaseSorter
//

import SorterKit
import SwiftUI

struct HardwareSettingsTab: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedPortId: String = ""
    @State private var testSlot: Int = 0

    private var statusColor: Color {
        switch appState.serial.connectionState {
        case .connected: return .green
        case .connecting: return .yellow
        case .error: return .red
        case .disconnected: return .gray
        }
    }

    private var statusText: String {
        switch appState.serial.connectionState {
        case .connected: return "Connected"
        case .connecting: return "Connecting..."
        case .error(let msg): return "Error: \(msg)"
        case .disconnected: return "Disconnected"
        }
    }

    var body: some View {
        Form {
            Section("Connection") {
                HStack {
                    Picker("Serial Port", selection: $selectedPortId) {
                        Text("Select...").tag("")
                        ForEach(appState.serial.availablePorts) { port in
                            Text(port.name.isEmpty ? port.path : port.name).tag(port.id)
                        }
                    }
                    .frame(maxWidth: 300)

                    Button(action: { appState.serial.scanForPorts() }) {
                        Image(systemName: "arrow.clockwise")
                    }
                }

                HStack {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 10, height: 10)
                    Text(statusText)

                    Spacer()

                    if appState.serial.connectionState.isConnected {
                        Button("Disconnect") { appState.serial.disconnect() }
                    } else {
                        Button("Connect") {
                            Task {
                                if let port = appState.serial.availablePorts.first(where: { $0.id == selectedPortId }) {
                                    try? await appState.serial.connect(to: port)
                                } else {
                                    await appState.serial.connectToFirstAvailable()
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                Toggle("Reconnect automatically (at launch and when plugged in)", isOn: $appState.serial.config.autoConnect)

                if appState.serial.connectionState.isConnected {
                    Text("Board: \(appState.serial.boardVersion.rawValue) · Firmware \(appState.serial.firmwareVersion?.raw ?? "unknown")")
                        .foregroundStyle(.secondary)
                }
                if let fault = appState.serial.lastFault {
                    Label(fault, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }

            Section("Motor Speeds") {
                BoardSettingSlider(title: "Feed Speed:", key: .feedSpeed, value: \.feedSpeed, range: 1...100, unit: "%")
                BoardSettingSlider(title: "Sort Speed:", key: .sortSpeed, value: \.sortSpeed, range: 1...100, unit: "%")
                BoardSettingSlider(title: "Fan Speed:", key: .fan, value: \.fanSpeed, range: 0...100, unit: "%")
                    .disabled(!appState.serial.supportsFanControl)
                if !appState.serial.supportsFanControl {
                    Text("This board's firmware was built without software fan control.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Brass Sensor") {
                Toggle("Brass sensor installed and working", isOn: $appState.serial.config.useBrassSensor)
                Text(appState.serial.config.useBrassSensor
                     ? "Runs wait for the sensor to see brass before each feed, and pause when the hopper is empty."
                     : "Runs force-feed every cycle and stop on their own after 3 empty pockets in a row (needs Automatic detection in Fine Tuning to recognize an empty pocket).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Motor Controls") {
                HStack(spacing: 16) {
                    Button("Feed One Case") {
                        Task { await appState.serial.testFeed() }
                    }
                    .disabled(!appState.serial.connectionState.isConnected)

                    HStack {
                        Text("Move arm to bin:")
                        Stepper("\(testSlot)", value: $testSlot, in: 0...(appState.serial.config.slotCount - 1))
                        Button("Go") {
                            Task { await appState.serial.testSorterSlot(testSlot) }
                        }
                        .disabled(!appState.serial.connectionState.isConnected)
                    }
                }

                HStack(spacing: 16) {
                    Button("Home Feed") {
                        Task { await appState.serial.homeFeed() }
                    }
                    .disabled(!appState.serial.connectionState.isConnected)

                    Button("Home Sorter") {
                        Task { await appState.serial.homeSorter() }
                    }
                    .disabled(!appState.serial.connectionState.isConnected)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            selectedPortId = appState.serial.rememberedPort()?.id ?? ""
        }
        .onChange(of: selectedPortId) { _, newValue in
            // Picking a port connects to it (unless it's already the connected one).
            if !newValue.isEmpty,
               let port = appState.serial.availablePorts.first(where: { $0.id == newValue }),
               appState.serial.connectionState != .connecting,
               !(appState.serial.connectionState.isConnected && appState.serial.config.portPath == newValue) {
                Task {
                    try? await appState.serial.connect(to: port)
                }
            }
        }
    }
}
