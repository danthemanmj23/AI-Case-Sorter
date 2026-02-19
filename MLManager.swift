//
//  MLManager.swift
//  AICaseSorter
//

import Foundation
import Combine
import CoreML
import CreateML
import Vision

@MainActor
class MLManager: ObservableObject {
    @Published var isTraining = false
    @Published var trainingProgress: Double = 0
    @Published var trainingStatus = ""
    @Published var isModelLoaded = false

    private var loadedModel: MLModel?
    private var visionModel: VNCoreMLModel?

    struct PredictionResult {
        let classification: String
        let confidence: Double
    }

    func trainModel(dataSourceURL: URL, modelName: String, outputDirectory: URL) async throws -> URL {
        isTraining = true
        trainingProgress = 0
        trainingStatus = "Preparing..."

        defer { isTraining = false }

        trainingProgress = 0.1
        trainingStatus = "Training model (this may take a while)..."

        // Run all heavy work off the main thread
        let modelURL = try await Task.detached { () -> URL in
            let trainingData = MLImageClassifier.DataSource.labeledDirectories(at: dataSourceURL)

            var parameters = MLImageClassifier.ModelParameters()
            parameters.maxIterations = 25

            let classifier = try MLImageClassifier(trainingData: trainingData, parameters: parameters)

            let url = outputDirectory.appendingPathComponent("\(modelName).mlmodel")
            let metadata = MLModelMetadata(author: "AICaseSorter", shortDescription: "Headstamp classifier", version: "1.0")
            try classifier.write(to: url, metadata: metadata)

            return url
        }.value

        trainingProgress = 1.0
        trainingStatus = "Complete!"

        return modelURL
    }

    func loadModel(from url: URL) throws {
        let compiledURL = try MLModel.compileModel(at: url)
        loadedModel = try MLModel(contentsOf: compiledURL)
        visionModel = try VNCoreMLModel(for: loadedModel!)
        isModelLoaded = true
    }

    func unloadModel() {
        loadedModel = nil
        visionModel = nil
        isModelLoaded = false
    }

    func predict(image: CGImage) async throws -> PredictionResult {
        guard let visionModel = visionModel else {
            throw NSError(domain: "ML", code: 1, userInfo: [NSLocalizedDescriptionKey: "Model not loaded"])
        }

        return try await withCheckedThrowingContinuation { continuation in
            let request = VNCoreMLRequest(model: visionModel) { request, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let results = request.results as? [VNClassificationObservation],
                      let top = results.first else {
                    continuation.resume(throwing: NSError(domain: "ML", code: 2))
                    return
                }
                continuation.resume(returning: PredictionResult(
                    classification: top.identifier,
                    confidence: Double(top.confidence)
                ))
            }
            request.imageCropAndScaleOption = .centerCrop

            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try handler.perform([request])
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}
