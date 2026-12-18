// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Shared row layout for a single button binding — a proximity/press
/// indicator, a label, and the shortcut-recorder control. Used by every
/// pane section that lists assignable buttons (pen buttons, express keys,
/// bezel buttons, Quick Keys) so they stay visually identical.
@MainActor @ViewBuilder
func buttonRow(
    _ label: String, isActive: Bool,
    binding: Binding<ButtonBinding>,
    ringSlotCount: Int = 4,
    offersSecondDial: Bool = false,
    offersEraser: Bool = false,
    modeNames: [[String]] = [],
    isMechanicalDialHardware: Bool = false,
    isStripHardware: Bool = false,
    dialToggleControl: RotaryIndex? = nil,
    placement: RotaryPlacement = .upright,
    offersRingModes: Bool = false,
    offersModeJumps: Bool = false,
    recordRequestToken: Int = 0,
    storedActionUnreadable: Bool = false,
    showsNoneAsValue: Bool = false
) -> some View {
    OpenTargetDropRow(binding: binding) { isDropTargeted, editURL in
        HStack(spacing: 0) {
            activeIndicator(isActive)
            ButtonLabelCell(label: label, isActive: isActive)
            ButtonBindingControl(
                binding: binding, ringSlotCount: ringSlotCount,
                offersSecondDial: offersSecondDial,
                offersEraser: offersEraser,
                modeNames: modeNames,
                isMechanicalDialHardware: isMechanicalDialHardware,
                isStripHardware: isStripHardware,
                dialToggleControl: dialToggleControl,
                placement: placement,
                offersRingModes: offersRingModes,
                offersModeJumps: offersModeJumps,
                recordRequestToken: recordRequestToken,
                storedActionUnreadable: storedActionUnreadable,
                showsNoneAsValue: showsNoneAsValue,
                isDropTargeted: isDropTargeted)
                .equatable()
                // VoiceOver can't open a right-click menu, so it gets the item as an action.
                .accessibilityAction(named: Text("Edit URL", comment: "VoiceOver action on a button row: type the URL the button opens")) {
                    editURL()
                }
            Spacer(minLength: 0)
        }
    }
    .background(RecordFlash(token: recordRequestToken))
}

/// The whole row takes the drop, a bigger target than the field, while the
/// field shows where it lands. Its right-click menu offers Edit URL…, for a
/// URL that has nothing to drag or needs fixing.
private struct OpenTargetDropRow<Content: View>: View {
    let binding: Binding<ButtonBinding>
    @ViewBuilder let content: (Bool, @escaping () -> Void) -> Content
    @State private var isTargeted = false
    @State private var editsURL = false

    var body: some View {
        content(isTargeted) { editsURL = true }
            .overlay(OpenTargetDropTarget(binding: binding, isTargeted: $isTargeted))
            .overlay(RightClickMenuHost { _ in
                let menu = NSMenu()
                let item = NSMenuItem(
                    title: String(localized: "Edit URL…", comment: "Button row right-click menu: type the URL the button opens"),
                    action: #selector(RingMenuTarget.selectAction(_:)), keyEquivalent: "")
                item.target = RingMenuTarget.shared
                item.representedObject = RingMenuAction { editsURL = true }
                menu.addItem(item)
                return menu
            })
            .sheet(isPresented: $editsURL) { EditURLSheet(binding: binding) }
    }
}


/// Brief accent flash across a binding row when a diagram click targets it.
/// Clicking the diagram with the pen also lights the tip row's live-press
/// checkmark (honestly — the tip really is down), so the *chosen* row needs
/// the louder signal or the eye lands on the wrong one.
private struct RecordFlash: View {
    let token: Int
    @State private var flash = false

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.accentColor.opacity(flash ? 0.165 : 0))
            .padding(.horizontal, -4)
            .allowsHitTesting(false)
            .onChange(of: token) { _ in
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { flash = true }
                withAnimation(.easeOut(duration: 0.9).delay(0.1)) { flash = false }
            }
    }
}

extension EnvironmentValues {
    /// Live input shown belongs to another tablet, since this window's isn't
    /// connected. Highlights go neutral so they read as "arriving, not here."
    @Entry var liveInputMuffled = false
}

/// Green checkmark when a hardware button is currently held; invisible
/// when idle so the label column stays stable without a ghost shape.
func activeIndicator(_ isActive: Bool) -> some View {
    ActiveIndicator(isActive: isActive)
}

private struct ActiveIndicator: View {
    let isActive: Bool
    @Environment(\.liveInputMuffled) private var muffled

    var body: some View {
        Image(systemName: muffled ? "circle" : "checkmark.circle.fill")
            .foregroundStyle(muffled ? Color.secondary : Color.green)
            .imageScale(.small)
            .opacity(isActive ? (muffled ? 0.5 : 1) : 0)
            .accessibilityHidden(true)
    }
}

func labelText(_ label: String, isActive: Bool) -> some View {
    LabelText(label: label, isActive: isActive)
}

/// One label column per section, as wide as its longest label in the
/// current language and at least 100 pt, so every binding control in the
/// section starts at the same x.
@MainActor
final class ButtonLabelColumn: ObservableObject {
    struct Widths: Equatable { var regular: CGFloat; var semibold: CGFloat }
    @Published private var widths: [UUID: Widths] = [:]

    /// Widens only when a label overflows `minimum` at its resting weight,
    /// then makes room for the semibold form so a press never moves it.
    func width(minimum: CGFloat) -> CGFloat {
        guard widths.values.contains(where: { $0.regular > minimum }) else { return minimum }
        return widths.values.map(\.semibold).max() ?? minimum
    }

    func set(_ width: Widths?, for id: UUID) {
        if widths[id] != width { widths[id] = width }
    }
}

extension EnvironmentValues {
    @Entry var buttonLabelColumn: ButtonLabelColumn? = nil
}

private struct AlignsButtonLabels: ViewModifier {
    @StateObject private var column = ButtonLabelColumn()

    func body(content: Content) -> some View {
        content.environment(\.buttonLabelColumn, column)
    }
}

extension View {
    /// Shares one label column among the button rows inside.
    func alignsButtonLabels() -> some View { modifier(AlignsButtonLabels()) }
}

private struct ButtonLabelCell: View {
    let label: String
    let isActive: Bool
    @Environment(\.buttonLabelColumn) private var column

    var body: some View {
        if let column {
            AlignedLabel(label: label, isActive: isActive, column: column)
        } else {
            labelText(label, isActive: isActive)
                .scaledFrame(minWidth: 100, alignment: .trailing)
        }
    }
}

private struct AlignedLabel: View {
    let label: String
    let isActive: Bool
    @ObservedObject var column: ButtonLabelColumn
    @Environment(\.textScale) private var scale
    @State private var id = UUID()
    @State private var regular: CGFloat = 0
    @State private var semibold: CGFloat = 0

    var body: some View {
        labelText(label, isActive: isActive)
            .background {
                ZStack {
                    measure(Text(label)) { regular = $0 }
                    measure(Text(label).fontWeight(.semibold)) { semibold = $0 }
                }
                .hidden()
            }
            // Switching panes hides rows without remeasuring them.
            .onAppear { report() }
            .onDisappear { column.set(nil, for: id) }
            .frame(minWidth: column.width(minimum: 100 * scale), alignment: .trailing)
    }

    private func measure(_ text: Text, _ store: @escaping (CGFloat) -> Void) -> some View {
        text
            .padding(.horizontal, 5)
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                store(width)
                report()
            }
    }

    private func report() {
        guard regular > 0, semibold > 0 else { return }
        column.set(.init(regular: regular, semibold: semibold), for: id)
    }
}

private struct LabelText: View {
    let label: String
    let isActive: Bool
    @Environment(\.liveInputMuffled) private var muffled
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Text(label)
            // An explicit style ignores the disabled state, so dim it here.
            .foregroundStyle(isEnabled ? Color.primary : Color(nsColor: .disabledControlTextColor))
            .fontWeight(isActive && !muffled ? .semibold : .regular)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(
                        (muffled ? Color.secondary : Color.accentColor)
                            .opacity(isActive ? (muffled ? 0.10 : 0.12) : 0))
            )
    }
}
