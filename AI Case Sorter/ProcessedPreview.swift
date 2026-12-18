//
//  ProcessedPreview.swift
//  AICaseSorter
//
//  "What the model sees" for the Run screen: the located, cropped and processed case.
//  During a run it shows the image each case was actually classified from; otherwise it
//  processes the live camera at ~5 fps with the selected model's settings.
//

import SorterKit
import SwiftUI
import Observation

@MainActor
@Observable
final class ProcessedPreview {
    private(set) var image: CGImage?
    /// Detected/used crop circle in camera-frame pixels (top-left origin), and the frame size.
    private(set) var circle: CGRect?
    private(set) var frameSize: CGSize = .zero
    /// True while a frame was processed but no case was visible.
    private(set) var noCase = false

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var users = 0

    func start(_ appState: AppState) {
        users += 1
        guard task == nil else { return }
        task = Task { [weak self, weak appState] in
            var lastSerial = -1
            while !Task.isCancelled {
                guard let self, let appState else { return }
                if appState.runEngine.phase.isActive {
                    let (prepared, serial) = appState.ml.classifier.latestPrepared()
                    if serial != lastSerial {
                        lastSerial = serial
                        self.publish(prepared)
                    }
                } else if appState.camera.isCapturing {
                    let frames = appState.camera.frames
                    let model = appState.selectedModel
                    let prepared: ImageProcessor.PreparedCase?
                    if model?.isV2 ?? true {
                        // v2: locate → canonical crop → render exactly as the model would see it.
                        let locator = appState.locator(for: model)
                        let render = model?.activeRender ?? RenderSettings()
                        let calibrated = model?.calibration?.primerRatio
                        prepared = await Task.detached(priority: .utility) { () -> ImageProcessor.PreparedCase? in
                            guard let frame = frames.latestImage() else { return nil }
                            let capture = CaptureService.analyze(frame, locator: locator)
                            guard capture.verdict != .empty, let raw = capture.rawCrop, let rim = capture.location.rim,
                                  let image = CaseRenderer.shared.render(raw, settings: render,
                                                                         primerRatio: capture.location.primerRatio,
                                                                         calibratedPrimerRatio: calibrated,
                                                                         faceLuma: capture.faceLuma) else { return nil }
                            return ImageProcessor.PreparedCase(image: image, circle: (rim.x, rim.y, rim.r), detected: true,
                                                               frameSize: CGSize(width: frame.width, height: frame.height))
                        }.value
                    } else {
                        let processor = appState.imageProcessor
                        let rig = appState.serial.imageProcessingConfig
                        let processing = model?.processing ?? ProcessingSettings()
                        prepared = await Task.detached(priority: .utility) { () -> ImageProcessor.PreparedCase? in
                            guard let frame = frames.latestImage() else { return nil }
                            return processor.prepareCase(from: frame, rig: rig, processing: processing)
                        }.value
                    }
                    self.publish(prepared)
                } else {
                    self.image = nil
                    self.circle = nil
                    self.noCase = false
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    func stop() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        task?.cancel()
        task = nil
    }

    private func publish(_ prepared: ImageProcessor.PreparedCase?) {
        image = prepared?.image
        noCase = prepared == nil
        if let p = prepared {
            circle = CGRect(x: p.circle.x - p.circle.radius, y: p.circle.y - p.circle.radius,
                            width: p.circle.radius * 2, height: p.circle.radius * 2)
            frameSize = p.frameSize
        } else {
            circle = nil
        }
    }
}

/// Small raw camera view with the crop circle drawn on it.
struct RawCameraThumbnail: View {
    let frame: CGImage
    let circle: CGRect?
    let frameSize: CGSize
    var primer: CGRect? = nil
    var color: Color = .blue

    var body: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / CGFloat(frame.width), geo.size.height / CGFloat(frame.height))
            let shown = CGSize(width: CGFloat(frame.width) * scale, height: CGFloat(frame.height) * scale)
            let origin = CGPoint(x: (geo.size.width - shown.width) / 2, y: (geo.size.height - shown.height) / 2)
            ZStack(alignment: .topLeading) {
                Image(decorative: frame, scale: 1.0)
                    .resizable()
                    .frame(width: shown.width, height: shown.height)
                    .offset(x: origin.x, y: origin.y)
                if let circle, frameSize.width > 0 {
                    let s = shown.width / frameSize.width
                    Circle()
                        .stroke(color, lineWidth: 2)
                        .frame(width: circle.width * s, height: circle.height * s)
                        .offset(x: origin.x + circle.minX * s, y: origin.y + circle.minY * s)
                    if let primer {
                        Circle()
                            .stroke(Color.cyan, lineWidth: 1.5)
                            .frame(width: primer.width * s, height: primer.height * s)
                            .offset(x: origin.x + primer.minX * s, y: origin.y + primer.minY * s)
                    }
                }
            }
        }
        .aspectRatio(CGFloat(frame.width) / CGFloat(frame.height), contentMode: .fit)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.4), lineWidth: 1))
        .shadow(radius: 4)
    }
}
