//
//  AppState.swift
//  AICaseSorter
//

import SwiftUI
import Combine

@MainActor
class AppState: ObservableObject {
    @Published var serial = SerialManager()
    @Published var camera = CameraManager()
    @Published var ml = MLManager()
    @Published var storage = StorageManager()

    @Published var cartridges: [Cartridge] = []
    @Published var models: [HeadstampModel] = []
    @Published var selectedModel: HeadstampModel?

    @Published var errorMessage: String?
    @Published var showError = false

    init() {
        loadData()
    }

    func loadData() {
        cartridges = storage.loadCartridges()
        models = storage.loadModels()
    }

    func saveData() {
        storage.saveCartridges(cartridges)
        storage.saveModels(models)
    }

    func createCartridge(name: String) {
        let cartridge = Cartridge(name: name)
        cartridges.append(cartridge)
        saveData()
    }

    func createModel(name: String, cartridgeId: UUID? = nil) {
        let model = HeadstampModel(name: name, cartridgeId: cartridgeId)
        models.append(model)
        saveData()
    }

    func updateModel(_ model: HeadstampModel) {
        if let index = models.firstIndex(where: { $0.id == model.id }) {
            models[index] = model
            saveData()
        }
    }

    func deleteModel(_ model: HeadstampModel) {
        models.removeAll { $0.id == model.id }
        storage.deleteModelFiles(model)
        saveData()
    }

    func showError(_ message: String) {
        errorMessage = message
        showError = true
    }
}
