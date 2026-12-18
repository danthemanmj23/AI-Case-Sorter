//
//  RawFrameRecorder.swift
//  AICaseSorter
//
//  Debug capture of full-resolution camera frames for designing and validating the
//  case locator offline. Files: Debug/Frames/<session>/<seq>_<label>_<burst>.jpg + .json
//

import SorterKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import SwiftUI

nonisolated final class RawFrameRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var sequence = 0
    let root: URL

    init(appSupport: URL) {
        root = appSupport.appendingPathComponent("Debug/Frames", isDirectory: true)
    }

    func sessionURL(_ session: String) -> URL {
        root.appendingPathComponent(Self.safe(session), isDirectory: true)
    }

    /// Saves one frame as high-quality JPEG plus a JSON sidecar. Returns the image URL.
    @discardableResult
    func save(_ image: CGImage, session: String, label: String?, burst: Int = 0,
              metadata: [String: Any] = [:]) -> URL? {
        let dir = sessionURL(session)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let seq = lock.withLock { () -> Int in
            if sequence == 0 { sequence = Self.nextSequence(in: dir) }
            sequence += 1
            return sequence
        }
        let stem = String(format: "%05d_%@_%d", seq, Self.safe(label ?? "unknown"), burst)
        let url = dir.appendingPathComponent(stem + ".jpg")
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        var meta = metadata
        meta["label"] = label ?? "unknown"
        meta["burst"] = burst
        meta["width"] = image.width
        meta["height"] = image.height
        meta["time"] = ISO8601DateFormatter().string(from: Date())
        if let data = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent(stem + ".json"), options: .atomic)
        }
        return url
    }

    func frameCount(session: String) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: sessionURL(session).path)) ?? []
        return files.filter { $0.hasSuffix(".jpg") }.count
    }

    /// Resumes numbering after the highest existing sequence in a session folder.
    private static func nextSequence(in dir: URL) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return files.compactMap { Int($0.prefix(5)) }.max() ?? 0
    }

    static func safe(_ s: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-. "))
        let cleaned = String(s.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "unknown" : cleaned
    }

    static func defaultSessionName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HHmm"
        return f.string(from: Date())
    }
}

/// Settings → Advanced: record raw frames for the locator dataset.
struct RawFrameCaptureSection: View {
    @EnvironmentObject var appState: AppState
    @AppStorage("debugRecordRawFrames") private var recording = false
    @AppStorage("debugRawSession") private var session = RawFrameRecorder.defaultSessionName()
    @State private var label = "case"
    private let presets = ["case", "empty", "skip", "led120", "led255"]
    @State private var burstSize = 5
    @State private var busy = false
    @State private var count = 0

    var body: some View {
        Section("Raw Frame Capture (locator dataset)") {
            Toggle("Record raw frames during Train and Run", isOn: $recording)
            LabeledContent("Session") {
                HStack {
                    TextField("", text: $session)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 180)
                    Button("New") { session = RawFrameRecorder.defaultSessionName() }
                }
            }
            LabeledContent("Label") {
                Picker("", selection: $label) {
                    ForEach(presets, id: \.self) { Text($0).tag($0) }
                    if !presets.contains(label) { Text(label).tag(label) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(minWidth: 320)
            }
            LabeledContent("Custom label") {
                TextField("", text: $label, prompt: Text("type any label"))
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 180)
            }
            Stepper("Frames per burst: \(burstSize)", value: $burstSize, in: 1...10)
            HStack {
                Button("Capture Burst") { capture(feed: false) }
                    .help("Saves \(burstSize) consecutive frames of whatever is under the camera (no feeding)")
                Button("Feed + Burst") { capture(feed: true) }
                    .disabled(!appState.serial.connectionState.isConnected)
                    .help("Feeds one case (to bin 0), then saves a burst")
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Text("\(count) frames").monospacedDigit().foregroundStyle(.secondary)
                Button("Open Folder") {
                    let url = appState.rawRecorder.sessionURL(session)
                    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(url)
                }
            }
            .disabled(!appState.camera.isCapturing && !busy)
            Text("Full-resolution JPEGs (~0.6 MB each) with JSON sidecars, in Application Support/AICaseSorter/Debug/Frames/<session>.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear { count = appState.rawRecorder.frameCount(session: session) }
        .onChange(of: session) { _, s in count = appState.rawRecorder.frameCount(session: s) }
    }

    private func capture(feed: Bool) {
        busy = true
        let session = session
        let label = label.isEmpty ? nil : label
        let burst = burstSize
        Task {
            defer { busy = false }
            do {
                if feed { try await appState.serial.feed() }
                let settle = Duration.milliseconds(appState.serial.config.feedSettleDelay)
                let frames = try await appState.camera.frames.frames(after: .now + settle, count: burst)
                let meta = appState.rawFrameMetadata(source: feed ? "feed-burst" : "burst")
                let recorder = appState.rawRecorder
                await Task.detached(priority: .utility) {
                    for (i, frame) in frames.enumerated() {
                        recorder.save(frame, session: session, label: label, burst: i, metadata: meta)
                    }
                }.value
                count = recorder.frameCount(session: session)
            } catch {
                appState.showError(error.localizedDescription)
            }
        }
    }
}
