//
//  ContentView.swift
//  AICaseSorter
//
//  Main window: toolbar (active model, hardware status, next step), workflow sidebar with
//  progress badges, and a problem banner above the current screen.
//

import SorterKit
import SwiftUI

enum NavItem: String, CaseIterable, Identifiable {
    case models = "Models"
    case setup = "Setup"
    case train = "Train"
    case run = "Run"
    case review = "Review"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .models: return "cube.box"
        case .setup: return "scope"
        case .train: return "camera.viewfinder"
        case .run: return "play.circle"
        case .review: return "checklist.checked"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.openSettings) private var openSettings
    @State private var showStartup = false

    var body: some View {
        NavigationSplitView {
            List(NavItem.allCases, selection: $appState.navigation) { item in
                NavigationLink(value: item) {
                    Label(item.rawValue, systemImage: item.icon)
                        .badge(badge(for: item))
                }
            }
            .navigationTitle("AI Case Sorter")
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            VStack(spacing: 0) {
                if let problem = appState.problem {
                    ProblemBanner(problem: problem) {
                        appState.perform(problem.action) { openSettings() }
                    } dismiss: {
                        appState.dismissedProblems.insert(problem.message)
                    }
                }

                switch appState.navigation {
                case .models: ModelsView()
                case .setup: SetupView()
                case .train: TrainView()
                case .run: RunView()
                case .review: ReviewView()
                case .none: Text("Select a section").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 1000, minHeight: 650)
        .toolbar {
            ToolbarItem(placement: .navigation) { modelMenu }
            ToolbarItemGroup(placement: .primaryAction) {
                sorterChip
                cameraChip
                nextStepPill
            }
        }
        .alert("Error", isPresented: $appState.showError) {
            Button("OK") { appState.errorMessage = nil }
        } message: {
            Text(appState.errorMessage ?? "Unknown error")
        }
        .sheet(isPresented: $showStartup) {
            StartupConnectionSheet()
                .environmentObject(appState)
        }
        .sheet(isPresented: $appState.showNewModel) {
            NewModelSheet()
                .environmentObject(appState)
        }
        .onAppear {
            // Reconnect to the remembered sorter and camera; only ask if one isn't found.
            appState.serial.scanForPorts()
            appState.camera.scanForCameras()
            let boardKnown = appState.serial.rememberedPort() != nil
            if let camera = appState.camera.rememberedCamera(), !appState.camera.isCapturing {
                appState.camera.startCapture(with: camera)
            }
            appState.serial.startWatchingForBoard()
            if !boardKnown || appState.camera.rememberedCamera() == nil {
                showStartup = true
            }
            if appState.selectedModel != nil { appState.navigation = .train }
        }
    }

    // MARK: Sidebar badges

    private func badge(for item: NavItem) -> Text? {
        guard let model = appState.selectedModel else { return nil }
        switch item {
        case .setup:
            let needsCheck = !appState.camera.isCapturing
                || (model.isV2 && model.calibration == nil && model.calibrationSamples.isEmpty)
            return needsCheck ? Text("!") : nil
        case .train:
            guard !model.headstamps.isEmpty else { return nil }
            let ready = model.headstamps.filter { $0.imageCount >= AppState.readyCount }.count
            return Text("\(ready)/\(model.headstamps.count)")
        case .run:
            return appState.runEngine.phase.isActive ? Text("●") : nil
        case .review:
            let waiting = appState.reviewCount + appState.confirmCount
            return waiting > 0 ? Text("\(waiting)") : nil
        case .models:
            return nil
        }
    }

    // MARK: Toolbar

    private var modelMenu: some View {
        Menu {
            ForEach(appState.models) { m in
                Button {
                    appState.selectedModel = m
                } label: {
                    if m.id == appState.selectedModel?.id {
                        Label(m.name, systemImage: "checkmark")
                    } else {
                        Text(m.isTrained ? "\(m.name)  (trained)" : m.name)
                    }
                }
            }
            if !appState.models.isEmpty { Divider() }
            Button("New Model…") { appState.showNewModel = true }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "cube.box")
                Text(appState.selectedModel?.name ?? "Choose a model")
                    .fontWeight(.semibold)
            }
        }
        .disabled(appState.runEngine.phase.isActive)
        .help(appState.runEngine.phase.isActive ? "Stop the run to switch models" : "The model every screen works on (one per caliber)")
    }

    private var sorterChip: some View {
        let state = appState.serial.connectionState
        let (color, text): (Color, String) = {
            switch state {
            case .connected: return (.green, "Sorter")
            case .connecting: return (.yellow, "Connecting…")
            case .disconnected: return (.gray, "Sorter off")
            case .error: return (.red, "Sorter error")
            }
        }()
        return Button {
            switch state {
            case .connected: openSettings()
            case .connecting: break
            default: Task { await appState.serial.connectToFirstAvailable() }
            }
        } label: {
            Label { Text(text) } icon: { Image(systemName: "circle.fill").foregroundStyle(color) }
        }
        .help(state.isConnected ? "Connected — click for hardware settings" : "Click to connect the sorter")
    }

    private var cameraChip: some View {
        let on = appState.camera.isCapturing
        return Button {
            if on { appState.navigation = .setup } else { appState.camera.startCapture(); appState.navigation = .setup }
        } label: {
            Label { Text(on ? "Camera" : "Camera off") } icon: {
                Image(systemName: "circle.fill").foregroundStyle(on ? .green : (appState.camera.lastError != nil ? .red : .gray))
            }
        }
        .help(on ? "Camera running — click for Setup" : "Click to start the camera")
    }

    private var nextStepPill: some View {
        let step = appState.nextStep
        return Button {
            appState.perform(step.action) { openSettings() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: step.message == "Ready to sort" ? "checkmark.circle.fill" : "arrow.right.circle.fill")
                    .foregroundStyle(.blue)
                Text("Next: \(step.message)")
            }
        }
        .help(step.detail ?? step.message)
    }
}

/// Dismissible strip for hardware, camera and model problems, with a fix-it button.
struct ProblemBanner: View {
    let problem: AppState.FixIt
    let fix: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(problem.message).lineLimit(2)
            Spacer()
            if problem.action != nil {
                Button(problem.actionTitle, action: fix)
            }
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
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
                    Text(serialConnected ? "Connected" : (appState.serial.connectionState == .connecting ? "Connecting…" : "Not connected"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if case .error(let message) = appState.serial.connectionState {
                    Text(message).font(.caption).foregroundStyle(.orange)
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
                Text("You can change these later from the toolbar.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 420)
        .onAppear {
            // Show what's remembered/connected; otherwise preselect the likely device.
            selectedPortId = appState.serial.rememberedPort()?.id
                ?? appState.serial.availablePorts.first(where: \.isUSBSerial)?.id ?? ""
            selectedCameraId = appState.camera.rememberedCamera()?.id
                ?? appState.camera.availableCameras.first?.id ?? ""
        }
        // Picking a device connects to it right away.
        .onChange(of: selectedPortId) { _, id in
            guard !id.isEmpty, let port = appState.serial.availablePorts.first(where: { $0.id == id }),
                  appState.serial.connectionState != .connecting,
                  appState.serial.config.portPath != id || !serialConnected else { return }
            Task { try? await appState.serial.connect(to: port) }
        }
        .onChange(of: selectedCameraId) { _, id in
            guard !id.isEmpty, let camera = appState.camera.availableCameras.first(where: { $0.id == id }),
                  !appState.camera.isActive(id) else { return }
            appState.camera.startCapture(with: camera)
        }
    }
}
