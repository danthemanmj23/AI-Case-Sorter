//
//  CameraSettingsTab.swift
//  AICaseSorter
//

import SwiftUI

struct CameraSettingsTab: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedCameraId: String = ""

    var body: some View {
        Form {
            Section("Camera") {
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

                if appState.camera.isCapturing {
                    if let frame = appState.camera.currentFrame {
                        Image(decorative: frame, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxHeight: 200)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }

            Section("Image Processing") {
                Toggle("Enable Image Processing", isOn: $appState.serial.imageProcessingConfig.enabled)

                HStack {
                    Text("Rotations:")
                    Stepper("\(appState.serial.imageProcessingConfig.rotations)", value: $appState.serial.imageProcessingConfig.rotations, in: 1...16)
                }

                HStack {
                    Text("Camera Light:")
                    Slider(value: Binding(
                        get: { Double(appState.serial.config.ledBrightness) },
                        set: { appState.serial.config.ledBrightness = Int($0) }
                    ), in: 0...255)
                    .onChange(of: appState.serial.config.ledBrightness) { _, newValue in
                        Task { await appState.serial.setLED(newValue) }
                    }
                    Text("\(appState.serial.config.ledBrightness)").frame(width: 40)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: selectedCameraId) { _, newValue in
            if !newValue.isEmpty,
               let camera = appState.camera.availableCameras.first(where: { $0.id == newValue }) {
                appState.camera.startCapture(with: camera)
            }
        }
    }
}
