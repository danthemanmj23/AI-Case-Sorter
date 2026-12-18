//
//  CameraManager.swift
//  AICaseSorter
//
//  Capture runs on a background queue. Every frame lands in a lock-protected
//  `FrameStore` with its arrival time; the UI preview is refreshed at ~10 fps.
//  `FrameStore.frame(after:)` hands the run/train loops a frame that arrived
//  after a given moment, so a photo is never taken while the wheel is moving.
//

import SorterKit
import Foundation
import Combine
@preconcurrency import AVFoundation
import CoreImage
import AppKit

/// Latest camera frame + waiters for "the first frame after time T".
nonisolated final class FrameStore: @unchecked Sendable {
    private let lock = NSLock()
    private let ciContext = CIContext()
    private var latest: (buffer: CVPixelBuffer, arrival: ContinuousClock.Instant)?
    private struct Waiter {
        let id: UInt64
        let after: ContinuousClock.Instant
        let margin: Duration
        let continuation: CheckedContinuation<TimedFrame, any Error>
    }

    struct TimedFrame: @unchecked Sendable {
        let image: CGImage
        let arrival: ContinuousClock.Instant
    }
    private var waiters: [Waiter] = []
    private var nextWaiterID: UInt64 = 0

    /// Frames are timestamped on arrival; exposure happened up to ~a frame earlier.
    static let exposureMargin: Duration = .milliseconds(50)

    struct Timeout: LocalizedError {
        var errorDescription: String? { "The camera stopped delivering frames" }
    }

    func publish(_ buffer: CVPixelBuffer) {
        let now = ContinuousClock.now
        let ready: [CheckedContinuation<TimedFrame, any Error>] = lock.withLock {
            latest = (buffer, now)
            let due = waiters.filter { $0.after + $0.margin <= now }
            waiters.removeAll { $0.after + $0.margin <= now }
            return due.map(\.continuation)
        }
        guard !ready.isEmpty else { return }
        guard let image = makeImage(buffer) else {
            ready.forEach { $0.resume(throwing: Timeout()) }
            return
        }
        ready.forEach { $0.resume(returning: TimedFrame(image: image, arrival: now)) }
    }

    func latestImage() -> CGImage? {
        guard let buffer = lock.withLock({ latest?.buffer }) else { return nil }
        return makeImage(buffer)
    }

    /// The first frame that arrived after `instant` (+ exposure margin).
    func frame(after instant: ContinuousClock.Instant, timeout: Duration = .seconds(3)) async throws -> CGImage {
        try await timedFrame(after: instant, timeout: timeout).image
    }

    /// `count` consecutive frames, the first arriving after `instant` (+ exposure margin).
    func frames(after instant: ContinuousClock.Instant, count: Int) async throws -> [CGImage] {
        var out: [CGImage] = []
        var after = instant
        for i in 0..<max(1, count) {
            let f = try await timedFrame(after: after, margin: i == 0 ? Self.exposureMargin : .milliseconds(1))
            out.append(f.image)
            after = f.arrival
        }
        return out
    }

    func timedFrame(after instant: ContinuousClock.Instant, margin: Duration = FrameStore.exposureMargin,
                    timeout: Duration = .seconds(3)) async throws -> TimedFrame {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<TimedFrame, any Error>) in
            let id = lock.withLock { () -> UInt64 in
                nextWaiterID += 1
                waiters.append(Waiter(id: nextWaiterID, after: instant, margin: margin, continuation: c))
                return nextWaiterID
            }
            Task.detached { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.expire(id)
            }
        }
    }

    func reset() {
        let pending = lock.withLock { () -> [CheckedContinuation<TimedFrame, any Error>] in
            latest = nil
            defer { waiters.removeAll() }
            return waiters.map(\.continuation)
        }
        pending.forEach { $0.resume(throwing: Timeout()) }
    }

    private func expire(_ id: UInt64) {
        let waiter: Waiter? = lock.withLock {
            guard let i = waiters.firstIndex(where: { $0.id == id }) else { return nil }
            return waiters.remove(at: i)
        }
        waiter?.continuation.resume(throwing: Timeout())
    }

    private func makeImage(_ buffer: CVPixelBuffer) -> CGImage? {
        let ciImage = CIImage(cvPixelBuffer: buffer)
        return ciContext.createCGImage(ciImage, from: ciImage.extent)
    }
}

/// Which capture path the run uses: a locator means pipeline v2 (burst + locate + crop).
nonisolated final class CaptureMode: @unchecked Sendable {
    private let lock = NSLock()
    private var _locator: CaseLocator?
    var locator: CaseLocator? {
        get { lock.withLock { _locator } }
        set { lock.withLock { _locator = newValue } }
    }
}

/// RunEngine frame source backed by the camera.
nonisolated struct CameraFrameSource: FrameSource {
    let store: FrameStore
    let mode: CaptureMode
    @concurrent
    func frame(after instant: ContinuousClock.Instant) async throws -> CaptureFrame {
        if let locator = mode.locator {
            let capture = try await CaptureService.capture(from: store, after: instant, locator: locator)
            return CaptureFrame(image: capture.frame, capture: capture)
        }
        return CaptureFrame(image: try await store.frame(after: instant), capture: nil)
    }
}

@MainActor
class CameraManager: NSObject, ObservableObject {
    @Published var availableCameras: [CameraDevice] = []
    /// Preview image, refreshed at ~10 fps. For captures use `frames.frame(after:)`.
    @Published var currentFrame: CGImage?
    @Published var isCapturing = false
    @Published var config = CameraConfig()
    @Published var activeResolution: String?
    /// Exposure / white-balance / focus lock state, for display.
    @Published private(set) var imagingLock = "Auto"
    /// Why the camera couldn't start, if it couldn't.
    @Published var lastError: String?
    private var activeDevice: AVCaptureDevice?
    private var lockTask: Task<Void, Never>?

    nonisolated let frames = FrameStore()
    private var captureSession: AVCaptureSession?
    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let processingQueue = DispatchQueue(label: "camera.processing")
    private var previewTask: Task<Void, Never>?

    struct CameraDevice: Identifiable, Hashable {
        let id: String
        let name: String
        let device: AVCaptureDevice

        static func == (lhs: CameraDevice, rhs: CameraDevice) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    /// True if `id` is the camera already started or starting.
    func isActive(_ id: String) -> Bool { activeDeviceID == id && captureSession != nil }

    override init() {
        super.init()
        scanForCameras()
        let center = NotificationCenter.default
        center.addObserver(forName: AVCaptureDevice.wasConnectedNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scanForCameras()
                if !self.isCapturing, let camera = self.rememberedCamera() { self.startCapture(with: camera) }
            }
        }
        center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self else { return }
                let gone = (note.object as? AVCaptureDevice)?.uniqueID
                self.scanForCameras()
                if let gone, gone == self.activeDeviceID { self.stopCapture() }
            }
        }
    }

    /// The remembered camera: same unique ID, else the only camera with the same model (vendor/product).
    func rememberedCamera() -> CameraDevice? {
        if let id = config.deviceId, let exact = availableCameras.first(where: { $0.id == id }) { return exact }
        guard let model = config.modelID else { return nil }
        let sameKind = availableCameras.filter { $0.device.modelID == model }
        return sameKind.count == 1 ? sameKind[0] : nil
    }

    /// The camera currently started (set immediately, before the session reports running).
    private(set) var activeDeviceID: String?

    func scanForCameras() {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .builtInWideAngleCamera],
            mediaType: .video,
            position: .unspecified
        )
        // USB (UVC) webcams first — the sorter's camera — then built-in/Continuity cameras.
        availableCameras = discovery.devices
            .sorted { ($0.modelID.hasPrefix("UVC") ? 0 : 1) < ($1.modelID.hasPrefix("UVC") ? 0 : 1) }
            .map { CameraDevice(id: $0.uniqueID, name: $0.localizedName, device: $0) }
    }

    /// Latest frame for one-off captures (e.g. Fine Tuning "Capture").
    func captureNow() -> CGImage? { frames.latestImage() }

    func startCapture(with camera: CameraDevice? = nil) {
        let device: AVCaptureDevice?
        if let camera = camera {
            device = camera.device
        } else if let remembered = rememberedCamera() {
            device = remembered.device
        } else {
            device = availableCameras.first?.device
        }

        guard let captureDevice = device else {
            lastError = availableCameras.isEmpty ? "No camera found — is the sorter's USB plugged in?" : "Choose a camera in Setup"
            return
        }

        do {
            let old = captureSession
            sessionQueue.async { old?.stopRunning() }

            let session = AVCaptureSession()
            // .high gives 1920x1080 on the CS7.2 camera; the saved circle calibration assumes it.
            session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high

            let input = try AVCaptureDeviceInput(device: captureDevice)
            guard session.canAddInput(input) else { lastError = "The camera is busy (in use by another app?)"; return }
            session.addInput(input)

            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.setSampleBufferDelegate(self, queue: processingQueue)
            output.alwaysDiscardsLateVideoFrames = true

            guard session.canAddOutput(output) else { lastError = "Couldn't read video from the camera"; return }
            session.addOutput(output)

            captureSession = session
            config.deviceId = captureDevice.uniqueID
            config.modelID = captureDevice.modelID
            activeDeviceID = captureDevice.uniqueID
            activeDevice = captureDevice
            relockImaging(after: .seconds(2))
            let dims = CMVideoFormatDescriptionGetDimensions(captureDevice.activeFormat.formatDescription)
            activeResolution = "\(dims.width)×\(dims.height)"

            sessionQueue.async { [weak self] in
                session.startRunning()
                Task { @MainActor [weak self] in
                    self?.isCapturing = true
                    self?.lastError = nil
                    self?.startPreviewUpdates()
                }
            }
        } catch {
            lastError = "Camera error: \(error.localizedDescription)"
        }
    }

    func stopCapture() {
        let session = captureSession
        previewTask?.cancel()
        previewTask = nil
        activeDeviceID = nil
        captureSession = nil
        sessionQueue.async { [weak self] in
            session?.stopRunning()
            Task { @MainActor [weak self] in
                self?.isCapturing = false
                self?.currentFrame = nil
                self?.frames.reset()
            }
        }
    }

    /// Lets exposure/white balance adapt to the current light, then locks them (and focus) so
    /// lighting can't drift between training and sorting. Call after the LED level changes.
    func relockImaging(after delay: Duration = .milliseconds(1500)) {
        lockTask?.cancel()
        guard let device = activeDevice else { imagingLock = "Auto"; return }
        let canLock = device.isExposureModeSupported(.locked) || device.isWhiteBalanceModeSupported(.locked)
            || device.isFocusModeSupported(.locked)
        guard canLock else {
            imagingLock = "Auto (this camera can't lock)"
            return
        }
        // Back to automatic so it can adapt to the new light first.
        if (try? device.lockForConfiguration()) != nil {
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            device.unlockForConfiguration()
        }
        imagingLock = "Adjusting…"
        lockTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            var waited = 0
            while (device.isAdjustingExposure || device.isAdjustingWhiteBalance) && waited < 30 && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                waited += 1
            }
            guard !Task.isCancelled, (try? device.lockForConfiguration()) != nil else { return }
            if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
            if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
            if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
            device.unlockForConfiguration()
            self?.imagingLock = "Locked"
        }
    }

    private func startPreviewUpdates() {
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            while !Task.isCancelled {
                if let self, let image = await Task.detached(operation: { [frames = self.frames] in frames.latestImage() }).value {
                    self.currentFrame = image
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        frames.publish(pixelBuffer)
    }
}
