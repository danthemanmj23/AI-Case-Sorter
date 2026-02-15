//
//  ContentView.swift
//  AICaseSorter
//

import SwiftUI

enum NavItem: String, CaseIterable, Identifiable {
    case configuration = "Configuration"
    case models = "Models"
    case train = "Train"
    case run = "Run"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .configuration: return "gearshape"
        case .models: return "cube.box"
        case .train: return "brain"
        case .run: return "play.circle"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedItem: NavItem? = .configuration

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
                HStack(spacing: 6) {
                    Circle()
                        .fill(connectionColor)
                        .frame(width: 8, height: 8)
                    Text(connectionText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.bar)
            }
        } detail: {
            switch selectedItem {
            case .configuration:
                ConfigurationView()
            case .models:
                ModelsView()
            case .train:
                TrainView()
            case .run:
                RunView()
            case .none:
                Text("Select a section")
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .alert("Error", isPresented: $appState.showError) {
            Button("OK") { appState.errorMessage = nil }
        } message: {
            Text(appState.errorMessage ?? "Unknown error")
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
