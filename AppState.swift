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
    let imageProcessor = ImageProcessor()

    @Published var cartridges: [Cartridge] = []
    @Published var models: [HeadstampModel] = []
    @Published var selectedModel: HeadstampModel?

    @Published var errorMessage: String?
    @Published var showError = false

    private var cancellables = Set<AnyCancellable>()

    init() {
        loadData()
        setupBindings()
    }

    private func setupBindings() {
        // Forward objectWillChange from nested ObservableObjects
        serial.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &cancellables)

        camera.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &cancellables)

        ml.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &cancellables)
    }

    func loadData() {
        cartridges = storage.loadCartridges()
        models = storage.loadModels()
        serial.imageProcessingConfig = storage.loadImageProcessingConfig()
    }

    func saveData() {
        storage.saveCartridges(cartridges)
        storage.saveModels(models)
    }
    
    func saveImageProcessingConfig() {
        storage.saveImageProcessingConfig(serial.imageProcessingConfig)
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
