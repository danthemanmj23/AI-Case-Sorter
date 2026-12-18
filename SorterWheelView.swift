//
//  SorterWheelView.swift
//  AICaseSorter
//

import SorterKit
import SwiftUI

struct SorterWheelView: View {
    @EnvironmentObject var appState: AppState
    let slotCount: Int
    /// Where the arm physically is (nil = unknown, drawn at home).
    let armSlot: Int?
    /// Where the arm goes on the next feed (the case in transit's bin).
    var queuedSlot: Int? = nil
    let slotCounts: [Int: Int]
    let slotLabels: [Int: String]  // slot -> headstamp name
    let showCameraPreview: Bool
    /// Processed case image shown in the center (what the model sees).
    var centerImage: CGImage? = nil
    /// True when the latest frame showed no case.
    var centerNoCase = false
    /// Bin highlighted in the inspector (clicking a slice selects it).
    @Binding var selectedBin: Int?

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
                    .stroke(slot == armSlot ? Color.accentColor : (slot == selectedBin ? Color.blue.opacity(0.6) : Color.secondary.opacity(0.3)),
                            lineWidth: slot == armSlot ? 2.5 : (slot == selectedBin ? 2 : 1))

                    if let queuedSlot, queuedSlot == slot, queuedSlot != armSlot {
                        Path { path in
                            path.addArc(center: center, radius: outerRadius,
                                        startAngle: startAngle, endAngle: endAngle, clockwise: false)
                            path.addArc(center: center, radius: innerRadius,
                                        startAngle: endAngle, endAngle: startAngle, clockwise: true)
                            path.closeSubpath()
                        }
                        .stroke(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    }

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

                    // Display only: bins are edited in the Run inspector; clicking selects the bin there.
                    VStack(spacing: 2) {
                        Text(slot == 0 ? "Catch-all" : binTitle(slot))
                            .font(.system(size: max(9, size * 0.026), weight: slot == selectedBin ? .bold : .medium))
                            .foregroundStyle(slot == 0 ? .orange : .primary)
                            .lineLimit(1)
                        Text("\(slotCounts[slot] ?? 0)")
                            .font(.system(size: max(8, size * 0.024), design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(.secondary.opacity(0.1), in: Capsule())
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { selectedBin = slot }
                    .help(slot == 0 ? "Catch-all (bin 0): everything not assigned to a bin" : "Bin \(slot) — click to edit in the inspector")
                    .position(labelPoint)
                }

                // Center: the processed case image (what the model sees)
                if showCameraPreview, let image = centerImage {
                    Image(decorative: image, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: innerRadius * 1.4, height: innerRadius * 1.4)
                        .clipShape(Circle())
                        .position(center)
                } else if showCameraPreview, centerNoCase {
                    Circle()
                        .fill(Color.secondary.opacity(0.1))
                        .frame(width: innerRadius * 1.4, height: innerRadius * 1.4)
                        .overlay(Text("No case").font(.caption).foregroundStyle(.secondary))
                        .position(center)
                } else {
                    // Center pivot circle
                    Circle()
                        .fill(Color.secondary.opacity(0.1))
                        .frame(width: innerRadius * 1.4, height: innerRadius * 1.4)
                        .position(center)
                }

                // Chute arm: follows the arm's real position. The shape points to
                // 12 o'clock while slot angles are measured from 3 o'clock, hence +90°.
                ChuteArmShape(length: outerRadius * 0.85)
                    .fill(Color.accentColor.opacity(armSlot == nil ? 0.25 : 0.6))
                    .frame(width: size, height: size)
                    .rotationEffect(angleForSlot(armSlot ?? 0) + .degrees(90))
                    .animation(.spring(response: 0.5, dampingFraction: 0.7), value: armSlot)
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
        if slot == armSlot {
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

    /// "Bin 3", "FC 20", or "FC 20 +2" when several headstamps share the bin.
    private func binTitle(_ slot: Int) -> String {
        let names = (appState.selectedModel?.headstamps ?? [])
            .filter { $0.slotAssignment == slot }
            .map(\.name)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        guard let first = names.first else { return "Bin \(slot)" }
        return names.count == 1 ? first : "\(first) +\(names.count - 1)"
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
