//
//  ConfigurationView.swift
//  AICaseSorter
//

import SwiftUI

struct ConfigurationView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedPortId: String = ""
    @State private var selectedCameraId: String = ""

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
        ScrollView {
            VStack(spacing: 20) {
                // Hardware Connection
                GroupBox("Hardware Connection") {
                    VStack(alignment: .leading, spacing: 12) {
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
                                    print("Connect button pressed, selectedPortId: '\(selectedPortId)'")
                                    print("Available ports: \(appState.serial.availablePorts.map { $0.id })")
                                    Task {
                                        if let port = appState.serial.availablePorts.first(where: { $0.id == selectedPortId }) {
                                            print("Found matching port: \(port.path)")
                                            try? await appState.serial.connect(to: port)
                                        } else {
                                            print("No matching port, connecting to first available")
                                            await appState.serial.connectToFirstAvailable()
                                        }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }

                        if appState.serial.connectionState.isConnected {
                            HStack {
                                Text("Board: \(appState.serial.boardVersion.rawValue)")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Home Motors") {
                                    Task { await appState.serial.homeAll() }
                                }
                            }
                        }
                    }
                    .padding()
                }

                // Camera
                GroupBox("Camera") {
                    VStack(alignment: .leading, spacing: 12) {
                        // Camera Preview
                        if appState.camera.isCapturing {
                            if let frame = appState.camera.currentFrame {
                                Image(decorative: frame, scale: 1.0)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxHeight: 200)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            } else {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.black)
                                    .frame(height: 200)
                                    .overlay {
                                        ProgressView()
                                    }
                            }
                        }

                        HStack {
                            Picker("Camera", selection: $selectedCameraId) {
                                Text("Select...").tag("")
                                ForEach(appState.camera.availableCameras) { cam in
                                    Text(cam.name).tag(cam.id)
                                }
                            }
                            .frame(maxWidth: 300)

                            Button(action: { appState.camera.scanForCameras() }) {
                                Image(systemName: "arrow.clockwise")
                            }
                        }

                        HStack {
                            Label(appState.camera.isCapturing ? "Active" : "Inactive",
                                  systemImage: appState.camera.isCapturing ? "camera.fill" : "camera")

                            Spacer()

                            if appState.camera.isCapturing {
                                Button("Stop") { appState.camera.stopCapture() }
                            } else {
                                Button("Start Preview") {
                                    if let camera = appState.camera.availableCameras.first(where: { $0.id == selectedCameraId }) {
                                        appState.camera.startCapture(with: camera)
                                    } else {
                                        appState.camera.startCapture()
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                    .padding()
                }

                // Motor Settings
                GroupBox("Motor Settings") {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text("Feed Speed:")
                            Slider(value: Binding(
                                get: { Double(appState.serial.config.feedSpeed) },
                                set: { appState.serial.config.feedSpeed = Int($0) }
                            ), in: 1...100)
                            .onChange(of: appState.serial.config.feedSpeed) { _, newValue in
                                Task { await appState.serial.setFeedSpeed(newValue) }
                            }
                            Text("\(appState.serial.config.feedSpeed)%").frame(width: 40)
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
                            Text("\(appState.serial.config.sortSpeed)%").frame(width: 40)
                        }
                    }
                    .padding()
                }

                // Peripherals
                GroupBox("Peripherals") {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text("LED Brightness:")
                            Slider(value: Binding(
                                get: { Double(appState.serial.config.ledBrightness) },
                                set: { appState.serial.config.ledBrightness = Int($0) }
                            ), in: 0...255)
                            .onChange(of: appState.serial.config.ledBrightness) { _, newValue in
                                Task { await appState.serial.setLED(newValue) }
                            }
                            Text("\(appState.serial.config.ledBrightness)").frame(width: 40)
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
                            Text("\(appState.serial.config.fanSpeed)%").frame(width: 40)
                        }
                    }
                    .padding()
                }
            }
            .padding()
        }
        .navigationTitle("Configuration")
    }
}
