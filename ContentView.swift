//
//  ContentView.swift
//  AICaseSorter
//

import SwiftUI

enum NavItem: String, CaseIterable, Identifiable {
    case models = "Models"
    case train = "Train"
    case review = "Review"
    case run = "Run"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .models: return "cube.box"
        case .train: return "brain"
        case .review: return "checklist.checked"
        case .run: return "play.circle"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedItem: NavItem? = .models
    @State private var showStartup = false

    var body: some View {
        NavigationSplitView {
            List(NavItem.allCases, selection: $selectedItem) { item in
                NavigationLink(value: item) {
                    Label(item.rawValue, systemImage: item.icon)
                }
            }
            .navigationTitle("AI Case Sorter")
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    Divider()
                    HStack(spacing: 6) {
                        SettingsLink {
                            Image(systemName: "gearshape")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .help("Settings (⌘,)")

                        Spacer()

                        Circle()
                            .fill(connectionColor)
                            .frame(width: 8, height: 8)
                        Text(connectionText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.bar)
                }
            }
        } detail: {
            VStack(spacing: 0) {
                if appState.wizardState.isActive {
                    WizardChecklistView(wizardState: appState.wizardState)
                        .environmentObject(appState)
                }

                switch selectedItem {
                case .models:
                    ModelsView()
                case .train:
                    TrainView()
                case .review:
                    ReviewView()
                case .run:
                    RunView()
                case .none:
                    Text("Select a section")
                }

                StatusBarView()
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .onChange(of: appState.wizardState.navigationRequest) { _, tab in
                if let tab {
                    selectedItem = tab
                    appState.wizardState.navigationRequest = nil
                }
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .alert("Error", isPresented: $appState.showError) {
            Button("OK") { appState.errorMessage = nil }
        } message: {
            Text(appState.errorMessage ?? "Unknown error")
        }
        .sheet(isPresented: $showStartup) {
            StartupConnectionSheet()
                .environmentObject(appState)
        }
        .onAppear {
            // Scan for available ports and cameras on launch
            appState.serial.scanForPorts()
            appState.camera.scanForCameras()
            // Show connection sheet if not already connected
            if !appState.serial.connectionState.isConnected || !appState.camera.isCapturing {
                showStartup = true
            }
        }
    }

    private var connectionColor: Color {
        switch appState.serial.connectionState {
        case .connected: return .green
        case .connecting: return .yellow
        case .disconnected: return .gray
        case .error: return .red
        }
    }

    private var connectionText: String {
        switch appState.serial.connectionState {
        case .connected: return "Connected"
        case .connecting: return "Connecting..."
        case .disconnected: return "Disconnected"
        case .error: return "Error"
        }
    }
}

// MARK: - Startup Connection Sheet

struct StartupConnectionSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
    @State private var selectedPortId: String = ""
    @State private var selectedCameraId: String = ""

    private var serialConnected: Bool {
        appState.serial.connectionState.isConnected
    }

    private var cameraActive: Bool {
        appState.camera.isCapturing
    }

    private var serialStatusColor: Color {
        switch appState.serial.connectionState {
        case .connected: return .green
        case .connecting: return .yellow
        case .error: return .red
        case .disconnected: return .gray
        }
    }

    var body: some View {
        VStack(spacing: 20) {
            // Header
            VStack(spacing: 4) {
                Image(systemName: "cable.connector")
                    .font(.system(size: 32))
                    .foregroundStyle(.secondary)
                Text("Connect Hardware")
                    .font(.title2)
                    .bold()
                Text("Select your serial port and camera to get started.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 8)

            // Serial Port
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Serial Port")
                        .font(.headline)
                    Spacer()
                    Circle()
                        .fill(serialStatusColor)
                        .frame(width: 8, height: 8)
                    Text(serialConnected ? "Connected" : "Disconnected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Picker("", selection: $selectedPortId) {
                        Text("Select...").tag("")
                        ForEach(appState.serial.availablePorts) { port in
                            Text(port.name.isEmpty ? port.path : port.name).tag(port.id)
                        }
                    }
                    .labelsHidden()

                    Button(action: { appState.serial.scanForPorts() }) {
                        Image(systemName: "arrow.clockwise")
                    }

                    if serialConnected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
            }
            .padding()
            .background(.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))

            // Camera
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Camera")
                        .font(.headline)
                    Spacer()
                    Circle()
                        .fill(cameraActive ? Color.green : Color.gray)
                        .frame(width: 8, height: 8)
                    Text(cameraActive ? "Active" : "Inactive")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Picker("", selection: $selectedCameraId) {
                        Text("Select...").tag("")
                        ForEach(appState.camera.availableCameras) { cam in
                            Text(cam.name).tag(cam.id)
                        }
                    }
                    .labelsHidden()

                    Button(action: { appState.camera.scanForCameras() }) {
                        Image(systemName: "arrow.clockwise")
                    }

                    if cameraActive {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
            }
            .padding()
            .background(.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))

            // Actions
            HStack {
                Button("Skip") {
                    dismiss()
                }

                Spacer()

                Button("Connect") {
                    // Connect serial if a port is selected and not yet connected
                    if !serialConnected, !selectedPortId.isEmpty,
                       let port = appState.serial.availablePorts.first(where: { $0.id == selectedPortId }) {
                        Task { try? await appState.serial.connect(to: port) }
                    }
                    // Start camera if selected and not yet active
                    if !cameraActive, !selectedCameraId.isEmpty,
                       let camera = appState.camera.availableCameras.first(where: { $0.id == selectedCameraId }) {
                        appState.camera.startCapture(with: camera)
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedPortId.isEmpty && selectedCameraId.isEmpty
                          && !serialConnected && !cameraActive)
            }
        }
        .padding(24)
        .frame(width: 420)
        .onAppear {
            // Auto-select if there's only one option
            if appState.serial.availablePorts.count == 1 {
                selectedPortId = appState.serial.availablePorts[0].id
            }
            if appState.camera.availableCameras.count == 1 {
                selectedCameraId = appState.camera.availableCameras[0].id
            }
        }
    }
}
