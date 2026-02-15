//
//  ModelsView.swift
//  AICaseSorter
//

import SwiftUI

struct ModelsView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedModel: HeadstampModel?
    @State private var showNewModel = false
    @State private var newModelName = ""

    var body: some View {
        Group {
            if appState.models.isEmpty {
                ContentUnavailableView {
                    Label("No Models", systemImage: "cube.box")
                } description: {
                    Text("Create a model to start classifying headstamps")
                } actions: {
                    Button("Create Model") { showNewModel = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                HSplitView {
                    // Model List
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text("Models").font(.headline)
                            Spacer()
                            Button(action: { showNewModel = true }) {
                                Image(systemName: "plus")
                            }
                        }
                        .padding()

                        List(appState.models, selection: $selectedModel) { model in
                            HStack {
                                Image(systemName: model.isTrained ? "brain.fill" : "brain")
                                    .foregroundStyle(model.isTrained ? .green : .secondary)
                                VStack(alignment: .leading) {
                                    Text(model.name)
                                    Text("\(model.headstamps.count) headstamps, \(model.totalImageCount) images")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .tag(model)
                            .contextMenu {
                                Button("Delete", role: .destructive) {
                                    appState.deleteModel(model)
                                }
                            }
                        }
                    }
                    .frame(minWidth: 220, idealWidth: 250, maxWidth: 350)

                    // Model Detail
                    if let model = selectedModel {
                        ModelDetailView(model: binding(for: model))
                    } else {
                        ContentUnavailableView("Select a Model", systemImage: "cube.box")
                    }
                }
            }
        }
        .navigationTitle("Models")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: { showNewModel = true }) {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showNewModel) {
            VStack(spacing: 20) {
                Text("New Model").font(.headline)
                TextField("Model Name", text: $newModelName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 250)
                HStack {
                    Button("Cancel") { showNewModel = false; newModelName = "" }
                    Button("Create") {
                        appState.createModel(name: newModelName)
                        newModelName = ""
                        showNewModel = false
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(newModelName.isEmpty)
                }
            }
            .padding()
            .frame(width: 350)
        }
    }

    private func binding(for model: HeadstampModel) -> Binding<HeadstampModel> {
        Binding(
            get: { appState.models.first { $0.id == model.id } ?? model },
            set: { appState.updateModel($0) }
        )
    }
}

struct ModelDetailView: View {
    @Binding var model: HeadstampModel
    @State private var showNewHeadstamp = false
    @State private var newHeadstampName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                GroupBox("Settings") {
                    VStack(alignment: .leading, spacing: 12) {
                        TextField("Name", text: $model.name)
                            .textFieldStyle(.roundedBorder)

                        Picker("Processing", selection: $model.processingMode) {
                            ForEach(ProcessingMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }

                        Picker("Primer Mask", selection: $model.primerMaskMode) {
                            ForEach(PrimerMaskMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }

                        Toggle("Deep Learning", isOn: $model.useDeepLearning)
                    }
                    .padding()
                }

                GroupBox("Headstamps") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("\(model.headstamps.count) classifications")
                            Spacer()
                            Button("Add") { showNewHeadstamp = true }
                        }

                        ForEach(model.headstamps) { hs in
                            HStack {
                                Text(hs.name)
                                Spacer()
                                Text("\(hs.imageCount) images")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding()
                }

                if model.isTrained {
                    GroupBox("Training") {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Model trained", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            if let accuracy = model.trainingAccuracy {
                                Text("Accuracy: \(accuracy * 100, specifier: "%.1f")%")
                            }
                        }
                        .padding()
                    }
                }
            }
            .padding()
        }
        .sheet(isPresented: $showNewHeadstamp) {
            VStack(spacing: 20) {
                Text("New Headstamp").font(.headline)
                TextField("Name (e.g., FC, WIN)", text: $newHeadstampName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 250)
                HStack {
                    Button("Cancel") { showNewHeadstamp = false; newHeadstampName = "" }
                    Button("Add") {
                        let hs = Headstamp(name: newHeadstampName, modelId: model.id)
                        model.addHeadstamp(hs)
                        newHeadstampName = ""
                        showNewHeadstamp = false
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(newHeadstampName.isEmpty)
                }
            }
            .padding()
            .frame(width: 350)
        }
    }
}
