// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import TabletKit

// The bindings behind ButtonsView's rows, each recording Undo: pen buttons,
// tip, and eraser, then ring, strip, and dial modes.
extension ButtonsView {
    /// Direction for `slotBinding(control:for:direction:)`.
    enum SlotDirection { case cw, ccw }

    var pen1Binding: Binding<ButtonBinding> {
        Binding(
            get: { tool.penButton1Binding },
            set: { newValue in
                let t = self.settings.activeTool
                let oldValue = t.penButton1Binding
                t.penButton1Binding = newValue
                self.settings.objectWillChange.send()
                self.settings.recordToggle(String(localized: "Button 1"), from: oldValue, to: newValue) {
                    t.penButton1Binding = $0
                    self.settings.objectWillChange.send()
                }
            }
        )
    }
    var pen2Binding: Binding<ButtonBinding> {
        Binding(
            get: { tool.penButton2Binding },
            set: { newValue in
                let t = self.settings.activeTool
                let oldValue = t.penButton2Binding
                t.penButton2Binding = newValue
                self.settings.objectWillChange.send()
                self.settings.recordToggle(String(localized: "Button 2"), from: oldValue, to: newValue) {
                    t.penButton2Binding = $0
                    self.settings.objectWillChange.send()
                }
            }
        )
    }
    var pen3Binding: Binding<ButtonBinding> {
        Binding(
            get: { tool.penButton3Binding },
            set: { newValue in
                let t = self.settings.activeTool
                let oldValue = t.penButton3Binding
                t.penButton3Binding = newValue
                self.settings.objectWillChange.send()
                self.settings.recordToggle(String(localized: "Button 3"), from: oldValue, to: newValue) {
                    t.penButton3Binding = $0
                    self.settings.objectWillChange.send()
                }
            }
        )
    }
    var pen4Binding: Binding<ButtonBinding> {
        Binding(
            get: { tool.penButton4Binding },
            set: { newValue in
                let t = self.settings.activeTool
                let oldValue = t.penButton4Binding
                t.penButton4Binding = newValue
                self.settings.objectWillChange.send()
                self.settings.recordToggle(String(localized: "Button 4"), from: oldValue, to: newValue) {
                    t.penButton4Binding = $0
                    self.settings.objectWillChange.send()
                }
            }
        )
    }
    var pen5Binding: Binding<ButtonBinding> {
        Binding(
            get: { tool.penButton5Binding },
            set: { newValue in
                let t = self.settings.activeTool
                let oldValue = t.penButton5Binding
                t.penButton5Binding = newValue
                self.settings.objectWillChange.send()
                self.settings.recordToggle(String(localized: "Button 5"), from: oldValue, to: newValue) {
                    t.penButton5Binding = $0
                    self.settings.objectWillChange.send()
                }
            }
        )
    }
    var tipBinding: Binding<ButtonBinding> {
        Binding(
            get: { tool.tipBinding },
            set: { newValue in
                let t = self.settings.activeTool
                let oldValue = t.tipBinding
                t.tipBinding = newValue
                self.settings.objectWillChange.send()
                self.settings.recordToggle(String(localized: "Tip Button", comment: "Undo action name: pen/tip/eraser button binding in the Buttons pane"), from: oldValue, to: newValue) {
                    t.tipBinding = $0
                    self.settings.objectWillChange.send()
                }
            }
        )
    }
    var eraserBinding: Binding<ButtonBinding> {
        Binding(
            get: { tool.eraserBinding },
            set: { newValue in
                let t = self.settings.activeTool
                let oldValue = t.eraserBinding
                t.eraserBinding = newValue
                self.settings.objectWillChange.send()
                self.settings.recordToggle(String(localized: "Eraser Button", comment: "Undo action name: pen/tip/eraser button binding in the Buttons pane"), from: oldValue, to: newValue) {
                    t.eraserBinding = $0
                    self.settings.objectWillChange.send()
                }
            }
        )
    }

    // MARK: - Ring, strip, and dial modes

    private func rotarySlots(_ control: RotaryIndex) -> [ControlSlot] {
        settings.rotary(control).slots
    }

    private func writeRotarySlot(
        _ control: RotaryIndex, _ index: Int, _ undoName: String,
        _ mutate: @escaping (inout ControlSlot) -> Void
    ) {
        let oldSlots = rotarySlots(control)
        guard oldSlots.indices.contains(index) else { return }
        var newSlots = oldSlots
        mutate(&newSlots[index])
        settings.setSlots(newSlots, for: control)
        settings.recordToggle(undoName, from: oldSlots, to: newSlots) {
            self.settings.setSlots($0, for: control)
        }
    }

    func slotActionBinding(control: RotaryIndex, at index: Int) -> Binding<ControlSlot.Action> {
        Binding(
            get: {
                let slots = self.rotarySlots(control)
                return slots.indices.contains(index) ? slots[index].action : .scroll
            },
            set: { newAction in
                self.writeRotarySlot(
                    control, index,
                    String(localized: "Ring Slot \(index + 1) Action",
                           comment: "Undo action name: touch ring slot action mode in the Buttons pane")
                ) { $0.setAction(newAction) }
            })
    }

    func slotSpeedBinding(control: RotaryIndex, at index: Int) -> Binding<Double> {
        Binding(
            get: {
                let slots = self.rotarySlots(control)
                return slots.indices.contains(index) ? slots[index].speed : 1.0
            },
            set: { newSpeed in
                self.writeRotarySlot(
                    control, index,
                    String(localized: "Ring Slot \(index + 1) Speed",
                           comment: "Undo action name: touch ring slot rotation speed in the Buttons pane")
                ) { $0.speed = ControlSlot.clampedSpeed(newSpeed, for: $0.action) }
            })
    }

    func slotBinding(
        control: RotaryIndex, for index: Int, direction: SlotDirection
    ) -> Binding<ButtonBinding> {
        Binding(
            get: {
                let slots = self.rotarySlots(control)
                guard slots.indices.contains(index) else { return .none }
                return direction == .cw ? slots[index].cwBinding : slots[index].ccwBinding
            },
            set: { newBinding in
                let undoName = direction == .cw
                    ? String(localized: "Ring Slot \(index + 1) CW",
                             comment: "Undo action name: touch ring slot rotation binding in the Buttons pane")
                    : String(localized: "Ring Slot \(index + 1) CCW",
                             comment: "Undo action name: touch ring slot rotation binding in the Buttons pane")
                self.writeRotarySlot(control, index, undoName) { slot in
                    if direction == .cw { slot.cwBinding = newBinding }
                    else { slot.ccwBinding = newBinding }
                }
            })
    }
}
