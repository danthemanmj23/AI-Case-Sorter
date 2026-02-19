//
//  HardwareSettingsTab.swift
//  AICaseSorter
//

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

                if appState.serial.connectionState.isConnected {
                    Text("Board: \(appState.serial.boardVersion.rawValue)")
                        .foregroundStyle(.secondary)
                }
            }

            Section("Motor Speeds") {
                HStack {
                    Text("Feed Speed:")
                    Slider(value: Binding(
                        get: { Double(appState.serial.config.feedSpeed) },
                        set: { appState.serial.config.feedSpeed = Int($0) }
                    ), in: 1...100)
                    .onChange(of: appState.serial.config.feedSpeed) { _, newValue in
                        Task { await appState.serial.setFeedSpeed(newValue) }
                    }
                    Text("\(appState.serial.config.feedSpeed)%").frame(width: 45)
                }

                HStack {
                    Text("Sort Speed:")
                    Slider(value: Binding(
                        get: { Double(appState.serial.config.sortSpeed) },
                        set: { appState.serial.config.sortSpeed = Int($0) }
                    ), in: 1...100)
                    .onChange(of: appState.serial.config.sortSpeed) { _, newValue in
                        Task { await appState.serial.setSortSpeed(newValue) }
                    }
                    Text("\(appState.serial.config.sortSpeed)%").frame(width: 45)
                }

                HStack {
                    Text("Fan Speed:")
                    Slider(value: Binding(
                        get: { Double(appState.serial.config.fanSpeed) },
                        set: { appState.serial.config.fanSpeed = Int($0) }
                    ), in: 0...100)
                    .onChange(of: appState.serial.config.fanSpeed) { _, newValue in
                        Task { await appState.serial.setFan(newValue) }
                    }
                    Text("\(appState.serial.config.fanSpeed)%").frame(width: 45)
                }
            }

            Section("Motor Controls") {
                HStack(spacing: 16) {
                    Button("Test Feed") {
                        Task { await appState.serial.testFeed() }
                    }
                    .disabled(!appState.serial.connectionState.isConnected)

                    HStack {
                        Text("Test Slot:")
                        Stepper("\(testSlot)", value: $testSlot, in: 0...7)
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
        .onChange(of: selectedPortId) { _, newValue in
            if !newValue.isEmpty,
               let port = appState.serial.availablePorts.first(where: { $0.id == newValue }) {
                Task {
                    try? await appState.serial.connect(to: port)
                }
            }
        }
    }
}
