//
//  StatusBarView.swift
//  AICaseSorter
//

import SwiftUI

struct StatusBarView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                // Connection status
                HStack(spacing: 6) {
                    Circle()
                        .fill(connectionColor)
                        .frame(width: 8, height: 8)
                    Text(connectionText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider()
                    .frame(height: 12)

                // Board version
                Text("Board: \(appState.serial.boardVersion.rawValue)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Divider()
                    .frame(height: 12)

                // Camera status
                HStack(spacing: 4) {
                    Image(systemName: appState.camera.isCapturing ? "camera.fill" : "camera")
                        .font(.caption)
                        .foregroundStyle(appState.camera.isCapturing ? .green : .secondary)
                    Text(appState.camera.isCapturing ? "Camera Active" : "Camera Off")
                        .font(.caption)
                        .foregroundStyle(appState.camera.isCapturing ? .primary : .secondary)
                }

                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)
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
