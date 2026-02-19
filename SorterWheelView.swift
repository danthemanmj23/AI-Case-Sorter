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

    @State private var chuteAngle: Angle = .degrees(180)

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
                                Text("Slot \(slot)").tag(nil as UUID?)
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

                // Chute arm overlay
                ChuteArmShape(length: outerRadius * 0.85)
                    .fill(Color.accentColor.opacity(0.6))
                    .frame(width: size, height: size)
                    .rotationEffect(chuteAngle)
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
                    Text("IN")
                        .font(.system(size: max(8, size * 0.025), weight: .bold))
                        .foregroundStyle(.blue)
                }
                .position(feedPoint)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .onChange(of: targetSlot) { _, newSlot in
            withAnimation(.spring(response: 0.5, dampingFraction: 0.7)) {
                chuteAngle = angleForSlot(newSlot)
            }
        }
        .onAppear {
            chuteAngle = angleForSlot(targetSlot)
        }
    }

    private var slotAngularWidth: Angle {
        .degrees(360.0 / Double(slotCount)) * 0.9  // 90% fill, 10% gap
    }

    func angleForSlot(_ slot: Int) -> Angle {
        let slotAngle = 360.0 / Double(slotCount)
        // 90 degrees = bottom (6 o'clock) in SwiftUI's coordinate system where 0 = right (3 o'clock)
        return .degrees(90 + Double(slot) * slotAngle)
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
