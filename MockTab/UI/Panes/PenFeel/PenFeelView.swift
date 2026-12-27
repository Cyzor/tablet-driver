// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import TabletKit

/// Stylus feel settings: pressure curve, stabilization, click behavior, and rotation.
struct PenFeelView: View {
    @ObservedObject var settings: TabletSettings
    @ObservedObject var tabletManager: TabletManager
    @ObservedObject var registry: DeviceRegistry
    let instanceKey: DeviceInstanceKey?
    /// Model axis of the bound unit — spec/catalog lookups key on this.
    private var productID: Int? { instanceKey?.productID }

    private var tool: ToolSettings { settings.activeTool }

    /// This tablet's family, nil outside Wacom's (Xencelabs).
    private var family: DeviceFamily? {
        productID.flatMap { WacomDeviceRegistry.spec(for: $0)?.family }
    }

    /// Whether any cataloged pen's rotation decodes on this tablet. Without
    /// one, Invert Rotation can never apply, so its row is hidden.
    private var tabletDecodesRotation: Bool {
        guard instanceKey != nil else { return true }
        guard let family else { return false }
        return ToolCatalog.tools(forFamily: family).contains { $0.capabilities(forFamily: family).hasRotation }
    }

    /// Whether this tablet has seen such a pen. Invert Rotation is
    /// tablet-wide, so any one enables it.
    private var tabletHasTurningPen: Bool {
        guard let instanceKey, let family else { return true }
        return registry.tools(for: instanceKey).contains { tool in
            tool.toolCode.map { ToolCatalog.capabilities(forToolCode: $0, family: family).hasRotation } == true
        }
    }

    // MARK: - Body

    var body: some View {
        let _ = BodyCounter.note("PenFeel")
        SettingsPane(
            settings: settings, tabletManager: tabletManager, registry: registry,
            instanceKey: instanceKey, overrideKeys: AppOverrideBar.pressureKeys,
            onResetToDefaults: resetToDefaults
        ) {
            pressureCurveSection

            Section("Pressure Smoothing") {
                SettingSliderRow(
                    "Strength",
                    value: pressureSmoothingBinding,
                    in: 0...1,
                    valueText: pressureSmoothingLabel,
                    caption: "Reduces line-width variation from sensor noise at light pressure."
                )
                .help(
                    "Shows most in slow, light strokes. Firm pressure passes through unchanged.")
            }

            Section("Steadiness") {
                SettingSliderRow(
                    "Strength",
                    value: smoothingBinding,
                    in: 0...1,
                    valueText: smoothingLabel,
                    caption: "Higher values add lag and reduce precision during fast motion."
                )
                .help(
                    "Steadies the cursor, clicks, and taps.")
            }

            Section("Double-Click Distance") {
                SettingSliderRow(
                    "Distance",
                    value: doubleClickBinding,
                    in: 0...Double(SettingKey.doubleClickTravelStops.count - 1),
                    step: 1,
                    valueText: doubleClickLabel,
                    caption:
                        "Radius for reliable double-clicks."
                )
                .help(
                    "How close a second tap must land to the first to count as a double-click.")
            }

            Section("Movement") {
                if tabletDecodesRotation {
                    DescribedToggle(
                        "Invert Rotation Direction",
                        isOn: invertRotationBinding,
                        currentIcon: settings.invertRotation ? "arrow.counterclockwise" : "arrow.clockwise",
                        current: settings.invertRotation ? " Counter-clockwise." : " Clockwise.",
                        help: tabletHasTurningPen
                            ? "Swaps clockwise and counter-clockwise for barrel rotation. Set it per app with the override bar above."
                            : "Works with pens that rotate, such as the Art Pen. Available once one is used on this tablet.")
                    .disabled(!tabletHasTurningPen)
                }

                DescribedToggle(
                    "Relative Cursor Movement",
                    isOn: relativeCursorMovementBinding,
                    currentIcon: isRelative ? "cursorarrow.motionlines" : "pencil.tip",
                    current: isRelative ? " Relative, like a mouse." : " Absolute, like a stylus.",
                    help: tool.isMouse
                        ? "Turn it off to trace with a lens cursor: each point on the tablet then maps to a fixed point on screen. Pens keep their own setting."
                        : "In absolute mode, each point on the tablet maps to a fixed point on screen. In relative mode, the cursor moves by the distance you move the pen, like a mouse.")

                if tool.isMouse {
                    SettingSliderRow(
                        "Cursor Speed",
                        value: mouseSpeedBinding,
                        in: 0.25...4.0,
                        step: 0.25,
                        valueText: tool.mouseSpeed.formatted(.number.precision(.fractionLength(2))) + "×",
                        spokenValue: tool.mouseSpeed.formatted(.number.precision(.fractionLength(0...2))),
                        caption: "How fast the cursor follows the mouse."
                    )
                    .disabled(!isRelative)
                    .opacity(isRelative ? 1 : 0.5)
                    .help("Quick movements carry the cursor farther than slow ones at any speed. Needs Relative Cursor Movement.")
                }
            }

            Section("Pan View") {
                SettingSliderRow(
                    "Speed",
                    value: panScrollSpeedBinding,
                    in: 0.25...3.0,
                    step: 0.25,
                    valueText: tool.panScrollSpeed.formatted(.number.precision(.fractionLength(2))) + "×",
                    spokenValue: tool.panScrollSpeed.formatted(.number.precision(.fractionLength(0...2))),
                    caption:
                        "How fast content pans while pressing a Pan View button."
                )
                .help(
                    "At 1.00, content moves as far as the pen. Assign Pan View to a button in the Buttons pane.")

                DescribedToggle(
                    "Reverse Direction",
                    isOn: panScrollReverseBinding,
                    description: tool.panScrollReverse
                        ? "Content moves opposite the pen."
                        : "Content follows the pen.",
                    help: "Like a classic mouse wheel.")

                DescribedToggle(
                    "Momentum Scrolling",
                    isOn: panScrollMomentumBinding,
                    description: "Inertia scrolling. Compatibility varies by app.",
                    help: "Pan View keeps coasting after you let go. Turn it on only for apps where it works, with the override bar above.")
            }

            Section("Click Behavior") {
                requireContactRow
                    .help(
                        "Checked actions wait for the tip to touch and end when it lifts. Others act as soon as you press the button.")

                SettingSliderRow(
                    "Tip-up Assist",
                    value: tipUpAssistBinding,
                    in: 0...200,
                    step: 10,
                    valueText: Self.tipUpAssistLabel(settings.tipUpAssistDelay),
                    caption:
                        "Prevents accidental stroke movement when lifting pen."
                )
                .help(
                    "Holds the click this long after the tip lifts during fast strokes, so they don't break. Drag to Off to disable.")

                SettingSliderRow(
                    "Drag Threshold",
                    value: dragThresholdBinding,
                    in: 0...15,
                    step: 1,
                    valueText: Self.dragThresholdLabel(settings.dragThreshold),
                    caption:
                        "Movement before a tap becomes a drag."
                )
                .help(
                    "Absorbs tremor and pressure jitter as the tip touches down. Grows when a small tablet is mapped to a large display. Drag to Off to disable.")
            }
        }
    }

    // MARK: - Require Contact row

    /// Laid out like `SettingSliderRow`: label, then the checkboxes spread
    /// edge to edge, then the caption. Stacks when they don't fit.
    private var requireContactRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Require Contact")
                .appFont(.subheadline)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(RequireContactActions.choices.enumerated()), id: \.element.action.rawValue) { i, choice in
                        if i > 0 { Spacer(minLength: 16) }
                        requireContactCheckbox(choice)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(RequireContactActions.choices, id: \.action.rawValue) { requireContactCheckbox($0) }
                }
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Require Contact")
            Text("Checked side-button actions engage only while the pen touches the surface.")
                .appFont(.settingsLabel)
                .foregroundStyle(.secondary)
        }
    }

    private func requireContactCheckbox(
        _ choice: (action: RequireContactActions, kind: ButtonBinding.Kind)
    ) -> some View {
        Toggle(ButtonBinding(kind: choice.kind).displayLabel, isOn: requireContactBinding(choice.action))
            .toggleStyle(.checkbox)
            .appFont(.settingsLabel)
            .fixedSize()
            .help(sideButtonsUsing(choice.kind))
    }

    /// Names the current pen's side buttons set to `kind`, as the Buttons
    /// pane labels them, so a checkbox shows which buttons it reaches.
    private func sideButtonsUsing(_ kind: ButtonBinding.Kind) -> String {
        let ctx = tabletManager.context(forKey: instanceKey)
        let toolSpec = ctx.flatMap { ToolCatalog.spec(forToolCode: $0.lastKnownToolCode) }
        let device = productID.flatMap { ButtonsView.layoutSpec(productID: $0, context: ctx) }
        let count = toolSpec?.toolType == .mouse
            ? 0 : min(ButtonsView.penButtonCount(tool: toolSpec, device: device), 3)
        let bindings = [tool.penButton1Binding, tool.penButton2Binding, tool.penButton3Binding]
        let names = (0..<count).filter { bindings[$0].kind == kind }
            .map { ButtonsView.penButtonLabel($0 + 1, count: count, isMouse: false) }
        let lists = ListFormatter()
        lists.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        switch names.count {
        case 0:
            return String(
                localized: "No side button on this pen uses this action.",
                comment: "Tooltip on a Require Contact checkbox in the Pen Feel pane")
        case 1:
            return String(
                localized: "\(names[0]) uses this action.",
                comment: "Tooltip on a Require Contact checkbox: one side button set to this action, e.g. 'Side button 2'")
        default:
            let list = lists.string(from: names) ?? names.joined(separator: ", ")
            return String(
                localized: "\(list) use this action.",
                comment: "Tooltip on a Require Contact checkbox: two or more side buttons set to this action, e.g. 'Side button 1 and Side button 3'")
        }
    }

    // MARK: - Pressure curve section (with extracted canvas)

    @ViewBuilder
    private var pressureCurveSection: some View {
        Section {
            PressureCurveCanvas(settings: settings, tool: tool)
                .frame(height: 180)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))

            HStack(spacing: 4) {
                Button("Linear") {
                    let tool = self.tool  // undo targets this pen, not whichever is active later
                    let old = tool.pressureCurve
                    tool.pressureCurve = .linear
                    settings.recordToggle(String(localized: "Linear Curve", comment: "Undo action name: pressure curve preset in the Pen Feel pane"), from: old, to: .linear) { tool.pressureCurve = $0 }
                }
                .help(
                    "Linear response. Equal pen force produces equal pressure output. Best for general use.")
                Button("Soft") {
                    let tool = self.tool  // undo targets this pen, not whichever is active later
                    let old = tool.pressureCurve
                    tool.pressureCurve = .soft
                    settings.recordToggle(String(localized: "Soft Curve", comment: "Undo action name: pressure curve preset in the Pen Feel pane"), from: old, to: .soft) { tool.pressureCurve = $0 }
                }
                .help(
                    "Soft response. Light pressure reaches full output quickly. Good for loose, expressive work.")
                Button("Firm") {
                    let tool = self.tool  // undo targets this pen, not whichever is active later
                    let old = tool.pressureCurve
                    tool.pressureCurve = .firm
                    settings.recordToggle(String(localized: "Firm Curve", comment: "Undo action name: pressure curve preset in the Pen Feel pane"), from: old, to: .firm) { tool.pressureCurve = $0 }
                }
                .help(
                    "Firm response. It takes more force to reach full output. Good for precise detail work.")
            }
            .buttonStyle(.bordered)
            .appControlSize(.small)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 4, trailing: 8))

            SettingSliderRow(
                "Click Threshold",
                value: pressureThresholdBinding,
                in: 0...0.5,
                valueText: pressureThresholdLabel,
                caption: "Minimum force required before the tip registers pressure or a click."
            )
            .help(
                "Sets how much pressure the tip needs before it counts as contact. It works like sensitivity, but for the point where contact starts rather than the response curve. Raise it for a firmer, more deliberate click, or lower it for the lightest possible touch. At Off, the tip registers from the sensor's own floor.")
        } header: {
            PaneSectionHeader("Pressure") {
                ToolNameLabel(
                    tabletManager: tabletManager, registry: registry, instanceKey: instanceKey,
                    shownToolID: settings.activeTool.toolID)
            }
        }
    }

    // MARK: - Reset to Defaults

    /// Restores every field this pane owns (`AppOverrideBar.pressureKeys`) to
    /// its shipped default. Two `record` calls — one tool-owned, one
    /// device-owned — share `settings.undoManager`, so grouping them makes a
    /// single Cmd-Z undo the whole reset instead of two.
    private typealias ToolResetState = (
        curve: BezierCurve, smoothing: Double, pressureSmoothing: Double, pressureThreshold: Double,
        panSpeed: Double, panMomentum: Bool, panReverse: Bool,
        mouseRelative: Bool, mouseSpeed: Double
    )
    private typealias SettingsResetState = (
        doubleClick: Double, invertRotation: Bool, relativeCursor: Bool,
        tipUpAssist: Double, dragThreshold: Double, requireContact: RequireContactActions
    )

    private func resetToDefaults() {
        let toolOld: ToolResetState = (
            tool.pressureCurve, tool.smoothingStrength, tool.pressureSmoothingStrength, tool.pressureThreshold,
            tool.panScrollSpeed, tool.panScrollMomentum, tool.panScrollReverse,
            tool.mouseRelativeMovement, tool.mouseSpeed
        )
        let settingsOld: SettingsResetState = (
            settings.doubleClickTravel, settings.invertRotation, settings.relativeCursorMovement,
            settings.tipUpAssistDelay, settings.dragThreshold, settings.requireContact
        )
        let threshold = ToolSettings.deviceDefaultPressureThreshold(prefix: settings.devicePrefix)
        let toolDefaults: ToolResetState = (.linear, 0, 0, threshold, 1.0, false, false, true, 1.0)
        let settingsDefaults: SettingsResetState = (
            SettingKey.doubleClickTravel.defaultDouble, false,
            tool.isMouse ? settings.relativeCursorMovement : false,  // the pens' setting; not shown for a mouse
            0.0, TouchdownGuard.defaultRadius, []
        )

        settings.undoManager?.beginUndoGrouping()
        applyToolReset(toolDefaults, undoTo: toolOld, on: tool)
        applySettingsReset(settingsDefaults, undoTo: settingsOld)
        settings.undoManager?.endUndoGrouping()
    }

    /// Self-recursive so "Reset to Defaults" also redoes the tool-owned half.
    private func applyToolReset(_ new: ToolResetState, undoTo old: ToolResetState, on tool: ToolSettings) {
        (tool.pressureCurve, tool.smoothingStrength, tool.pressureSmoothingStrength, tool.pressureThreshold,
         tool.panScrollSpeed, tool.panScrollMomentum, tool.panScrollReverse, _, _) = new
        // Not shown for a pen, and a mouse may share these with it.
        if tool.isMouse {
            (tool.mouseRelativeMovement, tool.mouseSpeed) = (new.mouseRelative, new.mouseSpeed)
        }
        settings.record(String(localized: "Reset to Defaults", comment: "Undo action name: restoring a pane's controls to their defaults")) {
            self.applyToolReset(old, undoTo: new, on: tool)
        }
    }

    /// Self-recursive so "Reset to Defaults" also redoes the settings-owned half.
    private func applySettingsReset(_ new: SettingsResetState, undoTo old: SettingsResetState) {
        (settings.doubleClickTravel, settings.invertRotation, settings.relativeCursorMovement,
         settings.tipUpAssistDelay, settings.dragThreshold, settings.requireContact) = new
        settings.record(String(localized: "Reset to Defaults", comment: "Undo action name: restoring a pane's controls to their defaults")) {
            self.applySettingsReset(old, undoTo: new)
        }
    }

    // MARK: - Bindings with undo support

    private var smoothingBinding: Binding<Double> {
        let tool = self.tool  // undo targets this pen
        return settings.recordingBinding(
            String(localized: "Steadiness"), toolOwned: true,
            get: { tool.smoothingStrength },
            set: { tool.smoothingStrength = $0 })
    }

    private var pressureSmoothingBinding: Binding<Double> {
        let tool = self.tool  // undo targets this pen
        return settings.recordingBinding(
            String(localized: "Pressure Smoothing"), toolOwned: true,
            get: { tool.pressureSmoothingStrength },
            set: { tool.pressureSmoothingStrength = $0 })
    }

    private var pressureThresholdBinding: Binding<Double> {
        let tool = self.tool  // undo targets this pen
        return settings.recordingBinding(
            String(localized: "Click Threshold", comment: "Undo action name: minimum pressure before tip contact registers, in the Pen Feel pane"), toolOwned: true,
            get: { tool.pressureThreshold },
            set: { tool.pressureThreshold = $0 })
    }

    private var panScrollSpeedBinding: Binding<Double> {
        let tool = self.tool  // undo targets this pen
        return settings.recordingBinding(
            String(localized: "Pan View Speed", comment: "Undo action name: Pan View pan speed multiplier in the Pen Feel pane"), toolOwned: true,
            get: { tool.panScrollSpeed },
            set: { tool.panScrollSpeed = $0 })
    }

    private var panScrollMomentumBinding: Binding<Bool> {
        let tool = self.tool  // undo targets this pen
        return settings.recordingBinding(
            String(localized: "Pan View Momentum", comment: "Undo action name: Pan View trackpad-style momentum toggle in the Pen Feel pane"), toolOwned: true,
            get: { tool.panScrollMomentum },
            set: { tool.panScrollMomentum = $0 })
    }

    private var panScrollReverseBinding: Binding<Bool> {
        let tool = self.tool  // undo targets this pen
        return settings.recordingBinding(
            String(localized: "Pan View Direction", comment: "Undo action name: Pan View reverse-direction toggle in the Pen Feel pane"), toolOwned: true,
            get: { tool.panScrollReverse },
            set: { tool.panScrollReverse = $0 })
    }

    /// Double-Click Distance by stop, 0 (Off) through 4 (Max).
    private var doubleClickBinding: Binding<Double> {
        settings.recordingBinding(
            String(localized: "Double-Click Distance"),
            get: { Double(SettingKey.doubleClickStop(nearest: settings.doubleClickTravel)) },
            set: {
                let stops = SettingKey.doubleClickTravelStops
                settings.doubleClickTravel = stops[min(max(Int($0.rounded()), 0), stops.count - 1)]
            })
    }

    private var invertRotationBinding: Binding<Bool> {
        settings.recordingBinding(
            String(localized: "Invert Rotation", comment: "Undo action name: pen barrel-rotation direction in the Pen Feel pane"),
            get: { settings.invertRotation },
            set: { settings.invertRotation = $0 })
    }

    /// The movement mode of the tool this pane shows.
    private var isRelative: Bool {
        tool.isMouse ? tool.mouseRelativeMovement : settings.relativeCursorMovement
    }

    private var mouseSpeedBinding: Binding<Double> {
        let tool = self.tool  // undo targets this mouse
        return settings.recordingBinding(
            String(localized: "Cursor Speed"), toolOwned: true,
            get: { tool.mouseSpeed },
            set: { tool.mouseSpeed = $0 })
    }

    private var relativeCursorMovementBinding: Binding<Bool> {
        let tool = self.tool  // undo targets this mouse
        if tool.isMouse {
            return settings.recordingBinding(
                String(localized: "Relative Cursor Movement"), toolOwned: true,
                get: { tool.mouseRelativeMovement },
                set: { tool.mouseRelativeMovement = $0 })
        }
        return settings.recordingBinding(
            String(localized: "Relative Cursor Movement"),
            get: { settings.relativeCursorMovement },
            set: { settings.relativeCursorMovement = $0 })
    }

    private var tipUpAssistBinding: Binding<Double> {
        settings.recordingBinding(
            String(localized: "Tip-up Assist"),
            get: { settings.tipUpAssistDelay },
            set: { settings.tipUpAssistDelay = $0 })
    }

    private func requireContactBinding(_ action: RequireContactActions) -> Binding<Bool> {
        settings.recordingBinding(
            String(localized: "Require Contact", comment: "Setting label and undo action name: which side-button actions engage only while the pen touches the surface, in the Pen Feel pane"),
            get: { settings.requireContact.contains(action) },
            set: { on in
                if on { settings.requireContact.insert(action) } else { settings.requireContact.remove(action) }
            })
    }

    private var dragThresholdBinding: Binding<Double> {
        settings.recordingBinding(
            String(localized: "Drag Threshold"),
            get: { settings.dragThreshold },
            set: { settings.dragThreshold = $0 })
    }

    // MARK: - Smoothing label

    private var smoothingLabel: String { Self.steadinessLabel(tool.smoothingStrength) }

    /// Shared with the Profiles pane's pen summary.
    static func steadinessLabel(_ strength: Double) -> String {
        switch strength {
        // Any strength above zero smooths, so only zero reads Off.
        case ...0: return String(localized: "Off", comment: "Steadiness strength — disabled")
        case ..<0.4: return String(localized: "Low", comment: "Steadiness strength label")
        case 0.4..<0.65: return String(localized: "Medium", comment: "Steadiness strength label")
        case 0.65..<0.85: return String(localized: "High", comment: "Steadiness strength label")
        default:
            return String(localized: "Max", comment: "Steadiness strength label — maximum value")
        }
    }

    private var doubleClickLabel: String { Self.doubleClickLabel(settings.doubleClickTravel) }

    /// The label of the stop nearest `travel`, in points of pen travel.
    static func doubleClickLabel(_ travel: Double) -> String {
        switch SettingKey.doubleClickStop(nearest: travel) {
        case 0: return String(localized: "Off", comment: "Double-click distance — disabled")
        case 1: return String(localized: "Low", comment: "Double-click distance label")
        case 2: return String(localized: "Medium", comment: "Double-click distance label")
        case 3: return String(localized: "High", comment: "Double-click distance label")
        default:
            return String(
                localized: "Max", comment: "Double-click distance label — maximum value")
        }
    }

    private var pressureSmoothingLabel: String { Self.pressureSmoothingLabel(tool.pressureSmoothingStrength) }

    static func pressureSmoothingLabel(_ strength: Double) -> String {
        switch strength {
        case ...0:
            return String(localized: "Off", comment: "Pressure smoothing strength — disabled")
        case ..<0.4: return String(localized: "Low", comment: "Pressure smoothing strength label")
        case 0.4..<0.65:
            return String(localized: "Medium", comment: "Pressure smoothing strength label")
        case 0.65..<0.85:
            return String(localized: "High", comment: "Pressure smoothing strength label")
        default:
            return String(
                localized: "Max", comment: "Pressure smoothing strength label — maximum value")
        }
    }

    private var pressureThresholdLabel: String { Self.pressureThresholdLabel(tool.pressureThreshold) }

    static func tipUpAssistLabel(_ delay: Double) -> String {
        delay < 1
            ? String(localized: "Off", comment: "Feature disabled — tip-up assist slider at minimum value")
            : String(localized: "\(Int(delay)) ms", comment: "Delay in milliseconds, e.g. '80 ms'")
    }

    /// Words, not points: dense mappings grow the radius past the setting.
    /// Low (1–4 pt) ends at or before AppKit's 4 pt drag start, so wobble
    /// can still turn clicks into drags.
    static func dragThresholdLabel(_ distance: Double) -> String {
        switch distance {
        case ..<1:
            return String(localized: "Off", comment: "Feature disabled — drag threshold slider at minimum value")
        case ..<5: return String(localized: "Low", comment: "Drag threshold label")
        case ..<9: return String(localized: "Medium", comment: "Drag threshold label")
        case ..<15: return String(localized: "High", comment: "Drag threshold label")
        default: return String(localized: "Max", comment: "Drag threshold label — maximum value")
        }
    }

    static func pressureThresholdLabel(_ threshold: Double) -> String {
        // Anything that rounds to 0% reads as "Off" — the dead zone is then
        // narrower than InputInjector.tipPressureThreshold anyway, so it has
        // no effect the user could observe.
        threshold < 0.005
            ? String(localized: "Off", comment: "Click threshold — disabled, previous behavior")
            : threshold.formatted(.percent.precision(.fractionLength(0)))
    }
}

// MARK: - Pressure Curve Canvas (extracted for clarity)

private enum PressureCurvePoint { case p1, p2 }

private struct PressureCurveCanvas: View {
    @Environment(\.controlActiveState) private var controlActiveState
    private var accent: Color { .windowAccent(controlActiveState) }

    let settings: TabletSettings
    @ObservedObject var tool: ToolSettings

    @State private var draggingP1 = false
    @State private var draggingP2 = false
    @State private var pressureCurveSnapshot: BezierCurve = .linear
    /// The curve while a handle is dragged; saved to the tool on release, so
    /// other windows and the stored settings update once.
    @State private var dragCurve: BezierCurve?
    private var shownCurve: BezierCurve { dragCurve ?? tool.pressureCurve }
    @FocusState private var isFocused: Bool

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            // Read here so a drag redraws; the drawing closure alone isn't tracked.
            let _ = shownCurve
            CGCanvas { ctx, _ in
                drawGrid(ctx: ctx, size: size)
                drawThreshold(ctx: ctx, size: size)
                drawCurve(ctx: ctx, size: size)
                drawHandles(ctx: ctx, size: size)
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if !draggingP1 && !draggingP2 {
                            // First drag event on a handle — capture snapshot for undo
                            pressureCurveSnapshot = tool.pressureCurve
                        }
                        handle(drag: v, size: size)
                    }
                    .onEnded { _ in
                        // Register one undo entry for the entire drag
                        if draggingP1 || draggingP2, let dragCurve {
                            tool.pressureCurve = dragCurve
                            settings.recordToggle(String(localized: "Pressure Curve"), from: self.pressureCurveSnapshot, to: tool.pressureCurve) {
                                tool.pressureCurve = $0
                            }
                        }
                        draggingP1 = false
                        draggingP2 = false
                        dragCurve = nil
                    }
            )
            .accessibilityRepresentation { accessibilityControls }
            .modifier(PressureCurveKeyboardModifier(
                isFocused: $isFocused,
                onNudge: { dx, dy, target in nudgeControlPoint(dx: dx, dy: dy, target: target) }))
        }
    }

    // MARK: - Accessibility (VoiceOver)

    /// Parallel control tree exposed to VoiceOver via
    /// `.accessibilityRepresentation`. The visual Canvas remains the
    /// authoritative surface for sighted-mouse users.
    private var accessibilityControls: some View {
        // Stacked over the whole canvas, so keyboard focus rings the curve
        // rather than four strips of it.
        ZStack {
            Slider(value: bindingFor(.p1, axis: .x), in: 0...1) {
                Text(String(
                    localized: "Pressure curve point 1 input",
                    comment: "Accessibility label: VoiceOver slider for the X coordinate of the first Bézier control point"))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Slider(value: bindingFor(.p1, axis: .y), in: 0...1) {
                Text(String(
                    localized: "Pressure curve point 1 output",
                    comment: "Accessibility label: VoiceOver slider for the Y coordinate of the first Bézier control point"))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Slider(value: bindingFor(.p2, axis: .x), in: 0...1) {
                Text(String(
                    localized: "Pressure curve point 2 input",
                    comment: "Accessibility label: VoiceOver slider for the X coordinate of the second Bézier control point"))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Slider(value: bindingFor(.p2, axis: .y), in: 0...1) {
                Text(String(
                    localized: "Pressure curve point 2 output",
                    comment: "Accessibility label: VoiceOver slider for the Y coordinate of the second Bézier control point"))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private enum Axis { case x, y }

    private func bindingFor(_ point: PressureCurvePoint, axis: Axis) -> Binding<Double> {
        Binding(
            get: {
                let p = (point == .p1) ? tool.pressureCurve.p1 : tool.pressureCurve.p2
                return axis == .x ? p.x : p.y
            },
            set: { newValue in
                let clamped = Swift.min(Swift.max(newValue, 0), 1)
                let snapshot = tool.pressureCurve
                var curve = tool.pressureCurve
                if point == .p1 {
                    curve.p1 = CGPoint(
                        x: axis == .x ? clamped : curve.p1.x,
                        y: axis == .y ? clamped : curve.p1.y)
                } else {
                    curve.p2 = CGPoint(
                        x: axis == .x ? clamped : curve.p2.x,
                        y: axis == .y ? clamped : curve.p2.y)
                }
                guard curve.p1 != tool.pressureCurve.p1 || curve.p2 != tool.pressureCurve.p2 else { return }
                tool.pressureCurve = curve
                settings.recordToggle(String(localized: "Pressure Curve"), from: snapshot, to: curve) { tool.pressureCurve = $0 }
            }
        )
    }

    // MARK: - Keyboard nudging (macOS 14+)

    private func nudgeControlPoint(dx: Double, dy: Double, target: PressureCurvePoint) {
        let clamp01: (Double) -> Double = { Swift.min(Swift.max($0, 0), 1) }
        let snapshot = tool.pressureCurve
        var curve = tool.pressureCurve
        if target == .p1 {
            curve.p1 = CGPoint(x: clamp01(curve.p1.x + dx), y: clamp01(curve.p1.y + dy))
        } else {
            curve.p2 = CGPoint(x: clamp01(curve.p2.x + dx), y: clamp01(curve.p2.y + dy))
        }
        guard curve.p1 != tool.pressureCurve.p1 || curve.p2 != tool.pressureCurve.p2 else { return }
        tool.pressureCurve = curve
        settings.recordToggle(String(localized: "Pressure Curve"), from: snapshot, to: curve) { tool.pressureCurve = $0 }
    }

    // MARK: - Drawing helpers

    private func drawGrid(ctx: CGCanvas.Context, size: CGSize) {
        var path = Path()
        for i in 1..<4 {
            let x = size.width * Double(i) / 4
            let y = size.height * Double(i) / 4
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: size.height))
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))
        }
        ctx.stroke(path, with: .color(.secondary.opacity(0.2)), lineWidth: 0.5)
    }

    /// Normalized input below which no contact registers — read back from the
    /// LUT rather than from `tool.pressureThreshold` directly, so it accounts
    /// for both halves of the dead zone: the user's threshold, and the fact
    /// that a soft curve keeps output under `tipPressureThreshold` for a while
    /// after the threshold is crossed. Using the raw setting here would draw
    /// the marker short of where contact actually begins.
    private var effectiveOnset: Double {
        let lut = tool.pressureLUT
        var lastSilent = -1
        for (i, v) in lut.enumerated() where v <= InputInjector.tipPressureThreshold {
            lastSilent = i
        }
        guard lastSilent >= 0 else { return 0 }
        return Swift.min(Double(lastSilent) / 255.0, 1)
    }

    /// Shades the dead zone — the same idea as Wacom's "click threshold"
    /// triangle marker on its pressure curve UI.
    private func drawThreshold(ctx: CGCanvas.Context, size: CGSize) {
        guard tool.pressureThreshold > 0 else { return }
        let x = effectiveOnset * size.width
        let rect = CGRect(x: 0, y: 0, width: x, height: size.height)
        ctx.fill(Path(rect), with: .color(.secondary.opacity(0.12)))
        var line = Path()
        line.move(to: CGPoint(x: x, y: 0))
        line.addLine(to: CGPoint(x: x, y: size.height))
        ctx.stroke(line, with: .color(.secondary.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
    }

    private func drawCurve(ctx: CGCanvas.Context, size: CGSize) {
        var path = Path()
        let curve = shownCurve
        // Mirrors ToolSettings.buildLUT: flat at zero through the dead zone,
        // then the curve over the rescaled remainder. Drawing the bare Bézier
        // from the origin would show the tip responding inside a region where
        // the LUT actually outputs nothing.
        let t = Swift.min(Swift.max(tool.pressureThreshold, 0), 0.95)
        path.move(to: toCanvas(x: 0, y: 0, size: size))
        if t > 0 { path.addLine(to: toCanvas(x: t, y: 0, size: size)) }
        // 32-segment polyline approximation of the bezier.
        for i in 1...32 {
            let s = Double(i) / 32.0
            path.addLine(to: toCanvas(x: t + s * (1 - t), y: curve.evaluate(s), size: size))
        }
        ctx.stroke(
            path, with: .color(accent), style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }

    private func drawHandles(ctx: CGCanvas.Context, size: CGSize) {
        let curve = shownCurve
        let p0 = toCanvas(x: 0, y: 0, size: size)
        let p1 = toCanvas(x: curve.p1.x, y: curve.p1.y, size: size)
        let p2 = toCanvas(x: curve.p2.x, y: curve.p2.y, size: size)
        let p3 = toCanvas(x: 1, y: 1, size: size)

        // Guide lines from anchors to control points
        var guides = Path()
        guides.move(to: p0)
        guides.addLine(to: p1)
        guides.move(to: p3)
        guides.addLine(to: p2)
        ctx.stroke(guides, with: .color(.secondary.opacity(0.4)), lineWidth: 1)

        // Control point handles
        for pt in [p1, p2] {
            let r: CGFloat = 6
            let rect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
            ctx.fill(Path(ellipseIn: rect), with: .color(.white))
            ctx.stroke(Path(ellipseIn: rect), with: .color(accent), lineWidth: 1.5)
        }
    }

    // MARK: - Drag handling

    private func handle(drag: DragGesture.Value, size: CGSize) {
        let pt = fromCanvas(drag.location, size: size)

        let p1Canvas = toCanvas(
            x: shownCurve.p1.x,
            y: shownCurve.p1.y, size: size)
        let p2Canvas = toCanvas(
            x: shownCurve.p2.x,
            y: shownCurve.p2.y, size: size)

        let hitRadius: Double = 16
        if !draggingP1 && !draggingP2 {
            let d1 = dist(drag.location, p1Canvas)
            let d2 = dist(drag.location, p2Canvas)
            if d1 < hitRadius && d1 <= d2 {
                draggingP1 = true
            } else if d2 < hitRadius {
                draggingP2 = true
            }
        }

        let clamp01: (Double) -> Double = { Swift.min(Swift.max($0, 0), 1) }
        var curve = shownCurve
        if draggingP1 {
            curve.p1 = CGPoint(x: clamp01(pt.x), y: clamp01(pt.y))
        } else if draggingP2 {
            curve.p2 = CGPoint(x: clamp01(pt.x), y: clamp01(pt.y))
        } else {
            return
        }
        dragCurve = curve
    }

    // MARK: - Coordinate utilities

    /// Map curve space [0,1]² → canvas pixels. Y axis is flipped (0 = bottom).
    private func toCanvas(x: Double, y: Double, size: CGSize) -> CGPoint {
        CGPoint(x: x * size.width, y: (1 - y) * size.height)
    }

    private func fromCanvas(_ pt: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(
            x: Swift.min(Swift.max(pt.x / size.width, 0), 1),
            y: Swift.min(Swift.max(1 - pt.y / size.height, 0), 1))
    }

    private func dist(_ a: CGPoint, _ b: CGPoint) -> Double {
        sqrt(pow(a.x - b.x, 2) + pow(a.y - b.y, 2))
    }
}

// MARK: - Keyboard nudge modifier (pressure curve)
//
//   ←/→/↑/↓          nudge control point 1 by 1%   (Y flipped: ↑ = +y)
//   Shift + arrow    nudge control point 1 by 10%
//   Option + arrow   nudge control point 2 by 1%
//   Shift + Option   nudge control point 2 by 10%
//
// Tab is deliberately *not* repurposed for cycling between control points —
// stealing Tab inside a focusable element would break standard focus
// traversal. Option-modifier targeting keeps Tab free for its normal role.
//
// `.onKeyPress` requires macOS 14+; on macOS 13 the canvas remains mouse-
// only, but VoiceOver still has the slider representation.
private struct PressureCurveKeyboardModifier: ViewModifier {
    @FocusState.Binding var isFocused: Bool
    let onNudge: (Double, Double, PressureCurvePoint) -> Void

    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content
                .focusable()
                .focused($isFocused)
                // Suppress the default focus ring; on a Canvas it draws a
                // thick rectangle that competes with the curve and handles.
                // The control-point handles already convey focus by being
                // the interactive surface.
                .focusEffectDisabled()
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow],
                            phases: .down) { press in
                    let step: Double = press.modifiers.contains(.shift) ? 0.10 : 0.01
                    let target: PressureCurvePoint =
                        press.modifiers.contains(.option) ? .p2 : .p1
                    switch press.key {
                    case .leftArrow:  onNudge(-step, 0, target)
                    case .rightArrow: onNudge( step, 0, target)
                    case .upArrow:    onNudge(0,  step, target)  // curve y increases upward
                    case .downArrow:  onNudge(0, -step, target)
                    default: return .ignored
                    }
                    return .handled
                }
        } else {
            content
        }
    }
}
