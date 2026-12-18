//
//  SettingControls.swift
//  AICaseSorter
//
//  Controls bound to a board setting: they edit the saved profile and send the
//  firmware setter. Sliders send once, on release, so dragging doesn't flood the
//  serial link.
//

import SorterKit
import SwiftUI

struct BoardSettingSlider: View {
    @EnvironmentObject var appState: AppState
    let title: String
    let key: SetterKey
    let value: KeyPath<HardwareConfig, Int>
    let range: ClosedRange<Int>
    var unit: String = ""

    @State private var dragValue: Double?

    var body: some View {
        HStack {
            Text(title)
            Slider(
                value: Binding(
                    get: { dragValue ?? Double(appState.serial.config[keyPath: value]) },
                    set: { dragValue = $0 }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound),
                onEditingChanged: { editing in
                    if !editing, let v = dragValue {
                        appState.serial.set(key, Int(v.rounded()))
                        dragValue = nil
                    }
                }
            )
            Text("\(Int((dragValue ?? Double(appState.serial.config[keyPath: value])).rounded()))\(unit)")
                .monospacedDigit()
                .frame(width: 50, alignment: .trailing)
        }
    }
}

struct BoardSettingStepper: View {
    @EnvironmentObject var appState: AppState
    let title: String
    let key: SetterKey
    let value: KeyPath<HardwareConfig, Int>
    let range: ClosedRange<Int>
    var step: Int = 1

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Stepper(
                "\(appState.serial.config[keyPath: value])",
                value: Binding(
                    get: { appState.serial.config[keyPath: value] },
                    set: { appState.serial.set(key, $0) }
                ),
                in: range,
                step: step
            )
            .monospacedDigit()
        }
    }
}
