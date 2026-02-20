//
//  SorterWheelView.swift
//  AICaseSorter
//

import SwiftUI

struct SorterWheelView: View {
    @EnvironmentObject var appState: AppState
    let slotCount: Int
    let targetSlot: Int
    let slotCounts: [Int: Int]
    let slotLabels: [Int: String]  // slot -> headstamp name
    let showCameraPreview: Bool

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let outerRadius = size * 0.45
            let innerRadius = size * 0.18
            let labelRadius = (outerRadius + innerRadius) / 2

            ZStack {
                // Background ring
                Circle()
                    .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                    .frame(width: outerRadius * 2, height: outerRadius * 2)
                    .position(center)

                Circle()
                    .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                    .frame(width: innerRadius * 2, height: innerRadius * 2)
                    .position(center)

                // Mount gap indicator at 6 o'clock
                let mountAngle = Angle.degrees(90) // 6 o'clock in SwiftUI coords
                let mountPoint = CGPoint(
                    x: center.x + (outerRadius + size * 0.04) * cos(mountAngle.radians),
                    y: center.y + (outerRadius + size * 0.04) * sin(mountAngle.radians)
                )
                VStack(spacing: 1) {
                    Image(systemName: "mount.fill")
                        .font(.system(size: max(8, size * 0.025)))
                        .foregroundStyle(.secondary.opacity(0.5))
                    Text("MOUNT")
                        .font(.system(size: max(7, size * 0.02), weight: .medium))
                        .foregroundStyle(.secondary.opacity(0.5))
                }
                .position(mountPoint)

                // Bucket wedges
                ForEach(0..<slotCount, id: \.self) { slot in
                    let startAngle = angleForSlot(slot) - slotAngularWidth / 2
                    let endAngle = angleForSlot(slot) + slotAngularWidth / 2

                    // Wedge fill
                    Path { path in
                        path.addArc(center: center, radius: outerRadius,
                                    startAngle: startAngle, endAngle: endAngle, clockwise: false)
                        path.addArc(center: center, radius: innerRadius,
                                    startAngle: endAngle, endAngle: startAngle, clockwise: true)
                        path.closeSubpath()
                    }
                    .fill(bucketFill(for: slot))

                    // Wedge border
                    Path { path in
                        path.addArc(center: center, radius: outerRadius,
                                    startAngle: startAngle, endAngle: endAngle, clockwise: false)
                        path.addArc(center: center, radius: innerRadius,
                                    startAngle: endAngle, endAngle: startAngle, clockwise: true)
                        path.closeSubpath()
                    }
                    .stroke(slot == targetSlot ? Color.accentColor : Color.secondary.opacity(0.3),
                            lineWidth: slot == targetSlot ? 2.5 : 1)

                    // Scoop indicator (semicircle on inner edge)
                    let scoopAngle = angleForSlot(slot)
                    let scoopCenter = CGPoint(
                        x: center.x + innerRadius * cos(scoopAngle.radians),
                        y: center.y + innerRadius * sin(scoopAngle.radians)
                    )
                    Circle()
                        .fill(bucketFill(for: slot).opacity(0.6))
                        .frame(width: size * 0.025, height: size * 0.025)
                        .position(scoopCenter)
                }

                // Bucket labels, inline pickers, and counts
                ForEach(0..<slotCount, id: \.self) { slot in
                    let angle = angleForSlot(slot)
                    let labelPoint = CGPoint(
                        x: center.x + labelRadius * cos(angle.radians),
                        y: center.y + labelRadius * sin(angle.radians)
                    )

                    VStack(spacing: 2) {
                        if slot == 0 {
                            Text("Catch-All")
                                .font(.system(size: max(9, size * 0.028), weight: .medium))
                                .foregroundStyle(.orange)
                        } else {
                            Picker("", selection: slotBinding(for: slot)) {
                                Text("Bin \(slot)").tag(nil as UUID?)
                                if let model = appState.selectedModel {
                                    ForEach(availableHeadstamps(for: slot, in: model)) { hs in
                                        Text(hs.name).tag(hs.id as UUID?)
                                    }
                                }
                            }
                            .labelsHidden()
                            .controlSize(.mini)
                            .fixedSize()
                        }

                        Text("\(slotCounts[slot] ?? 0)")
                            .font(.system(size: max(8, size * 0.024), design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(.secondary.opacity(0.1), in: Capsule())
                    }
                    .position(labelPoint)
                }

                // Camera preview in center (optional)
                if showCameraPreview, let frame = appState.camera.currentFrame {
                    Image(decorative: frame, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: innerRadius * 1.4, height: innerRadius * 1.4)
                        .clipShape(Circle())
                        .position(center)
                } else {
                    // Center pivot circle
                    Circle()
                        .fill(Color.secondary.opacity(0.1))
                        .frame(width: innerRadius * 1.4, height: innerRadius * 1.4)
                        .position(center)
                }

                // Chute arm overlay — directly driven by targetSlot
                ChuteArmShape(length: outerRadius * 0.85)
                    .fill(Color.accentColor.opacity(0.6))
                    .frame(width: size, height: size)
                    .rotationEffect(angleForSlot(targetSlot))
                    .animation(.spring(response: 0.5, dampingFraction: 0.7), value: targetSlot)
                    .position(center)

                // Feed point indicator at 12 o'clock
                let feedPoint = CGPoint(
                    x: center.x,
                    y: center.y - outerRadius - size * 0.04
                )
                VStack(spacing: 1) {
                    Image(systemName: "arrowtriangle.down.fill")
                        .font(.system(size: max(10, size * 0.035)))
                        .foregroundStyle(.blue)
                }
                .position(feedPoint)
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    // MARK: - Slot Layout
    //
    // Physical hardware layout:
    //   - 6 o'clock is the mount (no bin)
    //   - Bin 0 is at 5 o'clock (just clockwise of mount)
    //   - Bins go counter-clockwise: 1 at ~4 o'clock, 2 at ~3 o'clock, etc.
    //   - Last bin (slotCount-1) is at 7 o'clock (just counter-clockwise of mount)
    //
    // In SwiftUI angles: 0° = 3 o'clock (right), 90° = 6 o'clock (down),
    // positive = clockwise. So we start bin 0 just before 90° (5 o'clock)
    // and step counter-clockwise (negative direction).

    /// Angular width of each bin wedge, with a gap reserved for the mount.
    private var slotAngularWidth: Angle {
        let totalArc = 360.0 - mountGapDegrees
        return .degrees((totalArc / Double(slotCount)) * 0.9) // 90% fill, 10% gap
    }

    /// Degrees reserved for the mount gap at 6 o'clock.
    private let mountGapDegrees: Double = 40.0

    func angleForSlot(_ slot: Int) -> Angle {
        // Distribute bins across (360° - gap), centered around the mount gap at 90° (6 o'clock).
        // Bin 0 starts just clockwise of the gap (5 o'clock side),
        // bins increase counter-clockwise (toward 7 o'clock and beyond).
        let usableArc = 360.0 - mountGapDegrees
        let stepSize = usableArc / Double(slotCount)
        // 90° is 6 o'clock. Gap centered there. Bin 0 starts half-gap clockwise of 90°.
        // "Clockwise of 90°" means smaller angle in SwiftUI coords.
        let bin0Angle = 90.0 - (mountGapDegrees / 2.0) - (stepSize / 2.0)
        // Counter-clockwise = subtract more angle (going toward 3 o'clock, 2 o'clock, etc.)
        return .degrees(bin0Angle - Double(slot) * stepSize)
    }

    private func bucketFill(for slot: Int) -> Color {
        if slot == targetSlot {
            return Color.accentColor.opacity(0.3)
        } else if slot == 0 {
            return Color.orange.opacity(0.15)
        } else if slotLabels[slot] != nil {
            return Color.accentColor.opacity(0.1)
        } else {
            return Color.secondary.opacity(0.05)
        }
    }

    // MARK: - Slot Binding

    private func availableHeadstamps(for slot: Int, in model: HeadstampModel) -> [Headstamp] {
        model.headstamps
            .filter { $0.slotAssignment == nil || $0.slotAssignment == slot }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func slotBinding(for slot: Int) -> Binding<UUID?> {
        Binding(
            get: { appState.selectedModel?.headstamps.first { $0.slotAssignment == slot }?.id },
            set: { newId in
                guard var model = appState.selectedModel else { return }
                for i in 0..<model.headstamps.count {
                    if model.headstamps[i].slotAssignment == slot {
                        model.headstamps[i].slotAssignment = nil
                    }
                }
                if let id = newId, let idx = model.headstamps.firstIndex(where: { $0.id == id }) {
                    model.headstamps[idx].slotAssignment = slot
                }
                appState.updateModel(model)
                appState.selectedModel = model
            }
        )
    }
}

// MARK: - Chute Arm Shape

struct ChuteArmShape: Shape {
    let length: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let baseWidth: CGFloat = 10

        // Arm points upward from center (0 degrees = up, rotation applied externally)
        // Triangle from center to outer edge pointing up
        path.move(to: CGPoint(x: center.x - baseWidth / 2, y: center.y))
        path.addLine(to: CGPoint(x: center.x, y: center.y - length))
        path.addLine(to: CGPoint(x: center.x + baseWidth / 2, y: center.y))
        path.closeSubpath()

        // Pivot circle
        path.addEllipse(in: CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12))

        return path
    }
}
