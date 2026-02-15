//
//  CameraManager.swift
//  AICaseSorter
//

import Foundation
import Combine
import AVFoundation
import CoreImage
import AppKit

@MainActor
class CameraManager: NSObject, ObservableObject {
    @Published var availableCameras: [CameraDevice] = []
    @Published var currentFrame: CGImage?
    @Published var isCapturing = false
    @Published var config = CameraConfig()

    private var captureSession: AVCaptureSession?
    private var videoOutput: AVCaptureVideoDataOutput?
    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let processingQueue = DispatchQueue(label: "camera.processing")
    private let ciContext = CIContext()

    struct CameraDevice: Identifiable, Hashable {
        let id: String
        let name: String
        let device: AVCaptureDevice

        static func == (lhs: CameraDevice, rhs: CameraDevice) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    override init() {
        super.init()
        scanForCameras()
    }

    func scanForCameras() {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .builtInWideAngleCamera],
            mediaType: .video,
            position: .unspecified
        )
        availableCameras = discovery.devices.map { CameraDevice(id: $0.uniqueID, name: $0.localizedName, device: $0) }
    }

    func startCapture(with camera: CameraDevice? = nil) {
        let device: AVCaptureDevice?
        if let camera = camera {
            device = camera.device
        } else if let savedId = config.deviceId {
            device = availableCameras.first { $0.id == savedId }?.device
        } else {
            device = availableCameras.first?.device
        }

        guard let captureDevice = device else { return }

        do {
            captureSession?.stopRunning()

            let session = AVCaptureSession()
            session.sessionPreset = .high

            let input = try AVCaptureDeviceInput(device: captureDevice)
            guard session.canAddInput(input) else { return }
            session.addInput(input)

            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.setSampleBufferDelegate(self, queue: processingQueue)
            output.alwaysDiscardsLateVideoFrames = true

            guard session.canAddOutput(output) else { return }
            session.addOutput(output)

            captureSession = session
            videoOutput = output
            config.deviceId = captureDevice.uniqueID

            sessionQueue.async { [weak self] in
                session.startRunning()
                Task { @MainActor [weak self] in self?.isCapturing = true }
            }
        } catch {
            print("Camera error: \(error)")
        }
    }

    func stopCapture() {
        sessionQueue.async { [weak self] in
            self?.captureSession?.stopRunning()
            Task { @MainActor [weak self] in
                self?.isCapturing = false
                self?.currentFrame = nil
            }
        }
    }

    func captureImage() -> CGImage? {
        return currentFrame
    }
}

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }
        Task { @MainActor [weak self] in self?.currentFrame = cgImage }
    }
}
