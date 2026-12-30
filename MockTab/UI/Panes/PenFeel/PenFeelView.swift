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
    /// The pen or mouse this window is for; nil follows the one in use.
    var shownTool: DeviceRegistry.KnownTool? = nil
    /// Model axis of the bound unit — spec/catalog lookups key on this.
    private var productID: Int? { instanceKey?.productID }

    private var tool: ToolSettings { shownTool.map(settings.toolSettings(for:)) ?? settings.activeTool }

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

    /// Whether the pen shown is one of those. Before the tablet has seen
    /// it, any that turns will do.
    private var penTurns: Bool {
        guard let instanceKey, let family else { return true }
        let tools = shownTool.map { [$0] } ?? registry.tools(for: instanceKey)
        let shown = tools.filter { $0.id == tool.toolID }
        return (shown.isEmpty ? tools : shown).contains { known in
            known.toolCode.map { ToolCatalog.capabilities(forToolCode: $0, family: family).hasRotation } == true
        }
    }

    /// The settings this pane shows. A pen's or mouse's window leaves out the
    /// other kind's, which can share a layer with its own.
    private var overrideKeys: Set<String> {
        guard let shownTool else { return AppOverrideBar.pressureKeys }
        return AppOverrideBar.pressureKeys.subtracting(shownTool.isMouse ? Self.penOnlyKeys : Self.mouseOnlyKeys)
    }

    private static let penOnlyKeys = [
        SettingKey.pressureCurve, .pressureThreshold, .pressureSmoothingStrength, .invertRotation,
        .relativeCursorMovement, .tipUpAssistDelay, .dragThreshold, .requireContact,
    ].map(\.name)
    private static let mouseOnlyKeys = [SettingKey.mouseRelativeMovement, .mouseSpeed].map(\.name)

    // MARK: - Body

    var body: some View {
        let _ = BodyCounter.note("PenFeel")
        SettingsPane(
            settings: settings, tabletManager: tabletManager, registry: registry,
            instanceKey: instanceKey, shownTool: shownTool, overrideKeys: overrideKeys,
            onResetToDefaults: resetToDefaults
        ) {
            // A mouse shows only what reaches it.
            if !tool.isMouse { pressureCurveSection }

            Section {
                if !tool.isMouse { steadinessRow }

                // In use, another pen may turn; in its own window this one won't.
                if tabletDecodesRotation, !tool.isMouse, shownTool == nil || penTurns {
                    DescribedToggle(
                        "Invert Rotation Direction",
                        isOn: invertRotationBinding,
                        currentIcon: tool.invertRotation ? "arrow.counterclockwise" : "arrow.clockwise",
                        current: tool.invertRotation ? " Counter-clockwise." : " Clockwise.",
                        help: penTurns
                            ? "Swaps clockwise and counter-clockwise for barrel rotation. Set it per app with the override bar above."
                            : "Works with pens that rotate, such as the Art Pen. Available while one is in use.")
                    .disabled(!penTurns)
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

                    steadinessRow
                }
            } header: {
                // A mouse has no pressure, so its name goes here.
                if tool.isMouse { PaneSectionHeader("Movement") { toolNameLabel } } else { SectionHeading("Movement") }
            }

            Section(heading: "Pan View") {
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
                    tool.isMouse
                        ? "At 1.00, content moves as far as the mouse. Assign Pan View to a button in the Buttons pane."
                        : "At 1.00, content moves as far as the pen. Assign Pan View to a button in the Buttons pane.")

                DescribedToggle(
                    "Reverse Direction",
                    isOn: panScrollReverseBinding,
                    description: tool.isMouse
                        ? (tool.panScrollReverse ? "Content moves opposite the mouse." : "Content follows the mouse.")
                        : (tool.panScrollReverse ? "Content moves opposite the pen." : "Content follows the pen."),
                    help: "Like a classic mouse wheel.")

                DescribedToggle(
                    "Momentum Scrolling",
                    isOn: panScrollMomentumBinding,
                    description: "Inertia scrolling. Compatibility varies by app.",
                    help: "Pan View keeps coasting after you let go. Turn it on only for apps where it works, with the override bar above.")
            }

            Section(heading: "Click Behavior") {
                SettingSliderRow(
                    "Double-Click Distance",
                    value: doubleClickBinding,
                    in: 0...Double(SettingKey.doubleClickTravelStops.count - 1),
                    step: 1,
                    valueText: doubleClickLabel,
                    caption:
                        "Radius for reliable double-clicks."
                )
                .help(
                    tool.isMouse
                        ? "How close a second click must be to the first to count as a double-click."
                        : "How close a second tap must land to the first to count as a double-click.")

                if !tool.isMouse {
                    SettingSliderRow(
                        "Tip-up Assist",
                        value: tipUpAssistBinding,
                        in: 0...200,
                        step: 10,
                        valueText: Self.tipUpAssistLabel(tool.tipUpAssistDelay),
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
                        valueText: Self.dragThresholdLabel(tool.dragThreshold),
                        caption:
                            "Movement before a tap becomes a drag."
                    )
                    .help(
                        "Absorbs tremor and pressure jitter as the tip touches down. Grows when a small tablet is mapped to a large display. Drag to Off to disable.")

                    requireContactRow
                        .help(
                            "Checked actions wait for the tip to touch and end when it lifts. Others act as soon as you press the button.")
                }
            }
        }
    }

    private var toolNameLabel: some View {
        ToolNameLabel(
            tabletManager: tabletManager, registry: registry, instanceKey: instanceKey,
            shownToolID: tool.toolID, shownTool: shownTool)
    }

    private var steadinessRow: some View {
        SettingSliderRow(
            "Steadiness",
            value: smoothingBinding,
            in: 0...1,
            valueText: smoothingLabel,
            caption: "Higher values add lag and reduce precision during fast motion."
        )
        .help(
            "Steadies the cursor, clicks, and taps.")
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
        let toolSpec = shownTool.map(ButtonsView.spec(of:))
            ?? ctx.flatMap { ToolCatalog.spec(forToolCode: $0.lastKnownToolCode) }
        let device = productID.flatMap { ButtonsView.layoutSpec(productID: $0, context: ctx) }
        let count = tool.isMouse || toolSpec?.toolType == .mouse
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
            HStack(alignment: .top, spacing: 16) {
                PressureCurveCanvas(settings: settings, tool: tool)
                    .frame(width: 168, height: 168)
                    .background {
                        // The same well as the configuration file's in Profiles.
                        let well = RoundedRectangle(cornerRadius: 10, style: .continuous)
                        well.fill(Color(NSColor.controlBackgroundColor))
                        well.strokeBorder(Color(NSColor.separatorColor))
                    }

                VStack(alignment: .leading, spacing: 0) {
                    PressurePresetControl(tool: tool, choose: choosePreset)
                    Spacer(minLength: 12)
                    SettingSliderRow(
                        "Click Threshold",
                        value: pressureThresholdBinding,
                        in: 0...0.5,
                        valueText: pressureThresholdLabel,
                        caption: "Force needed before the tip responds."
                    )
                    .help(
                        "Sets how much pressure the tip needs before it counts as contact. It works like sensitivity, but for the point where contact starts rather than the response curve. Raise it for a firmer, more deliberate click, or lower it for the lightest possible touch. At Off, the tip registers from the sensor's own floor.")
                    Spacer(minLength: 12)
                    SettingSliderRow(
                        "Smoothing",
                        value: pressureSmoothingBinding,
                        in: 0...1,
                        valueText: pressureSmoothingLabel,
                        caption: "Evens out slow, light strokes."
                    )
                    .help(
                        "Reduces line-width variation from sensor noise at light pressure. Firm pressure passes through unchanged.")
                }
            }
            .padding(.vertical, 4)
        } header: {
            PaneSectionHeader("Pressure") { toolNameLabel }
        }
    }

    private func choosePreset(_ preset: PressurePreset) {
        let tool = self.tool  // undo targets this pen, not whichever is active later
        let old = tool.pressureCurve
        guard old != preset.curve else { return }
        tool.pressureCurve = preset.curve
        settings.recordToggle(preset.undoName, from: old, to: preset.curve) { tool.pressureCurve = $0 }
    }

    // MARK: - Reset to Defaults

    /// Every field this pane owns (`AppOverrideBar.pressureKeys`).
    private typealias ResetState = (
        curve: BezierCurve, smoothing: Double, pressureSmoothing: Double, pressureThreshold: Double,
        panSpeed: Double, panMomentum: Bool, panReverse: Bool,
        doubleClick: Double, invertRotation: Bool,
        tipUpAssist: Double, dragThreshold: Double, requireContact: RequireContactActions,
        relative: Bool, mouseSpeed: Double
    )

    private func resetToDefaults() {
        let old: ResetState = (
            tool.pressureCurve, tool.smoothingStrength, tool.pressureSmoothingStrength, tool.pressureThreshold,
            tool.panScrollSpeed, tool.panScrollMomentum, tool.panScrollReverse,
            tool.doubleClickTravel, tool.invertRotation,
            tool.tipUpAssistDelay, tool.dragThreshold, tool.requireContact,
            isRelative, tool.mouseSpeed
        )
        let threshold = ToolSettings.deviceDefaultPressureThreshold(prefix: settings.devicePrefix)
        let defaults: ResetState = (
            .linear, 0, 0, threshold, 1.0, false, false,
            SettingKey.doubleClickTravel.defaultDouble, false, 0, TouchdownGuard.defaultRadius, [],
            tool.isMouse, 1.0)
        applyReset(defaults, undoTo: old, on: tool)
    }

    /// Self-recursive so "Reset to Defaults" can also be redone.
    private func applyReset(_ new: ResetState, undoTo old: ResetState, on tool: ToolSettings) {
        (tool.smoothingStrength, tool.panScrollSpeed, tool.panScrollMomentum, tool.panScrollReverse, tool.doubleClickTravel) =
            (new.smoothing, new.panSpeed, new.panMomentum, new.panReverse, new.doubleClick)
        // A mouse and a pen without serials share one layer, so each resets
        // only what it shows.
        if tool.isMouse {
            (tool.mouseRelativeMovement, tool.mouseSpeed) = (new.relative, new.mouseSpeed)
        } else {
            (tool.pressureCurve, tool.pressureSmoothingStrength, tool.pressureThreshold) =
                (new.curve, new.pressureSmoothing, new.pressureThreshold)
            (tool.invertRotation, tool.relativeCursorMovement) = (new.invertRotation, new.relative)
            (tool.tipUpAssistDelay, tool.dragThreshold, tool.requireContact) =
                (new.tipUpAssist, new.dragThreshold, new.requireContact)
        }
        settings.objectWillChange.send()  // the pane watches the tablet's settings, not the pen's
        settings.record(String(localized: "Reset to Defaults", comment: "Undo action name: restoring a pane's controls to their defaults")) {
            self.applyReset(old, undoTo: new, on: tool)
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
        let tool = self.tool  // undo targets this pen
        return settings.recordingBinding(
            String(localized: "Double-Click Distance"), toolOwned: true,
            get: { Double(SettingKey.doubleClickStop(nearest: tool.doubleClickTravel)) },
            set: {
                let stops = SettingKey.doubleClickTravelStops
                tool.doubleClickTravel = stops[min(max(Int($0.rounded()), 0), stops.count - 1)]
            })
    }

    private var invertRotationBinding: Binding<Bool> {
        let tool = self.tool  // undo targets this pen
        return settings.recordingBinding(
            String(localized: "Invert Rotation", comment: "Undo action name: pen barrel-rotation direction in the Pen Feel pane"), toolOwned: true,
            get: { tool.invertRotation },
            set: { tool.invertRotation = $0 })
    }

    /// The movement mode of the tool this pane shows.
    private var isRelative: Bool {
        tool.isMouse ? tool.mouseRelativeMovement : tool.relativeCursorMovement
    }

    private var mouseSpeedBinding: Binding<Double> {
        let tool = self.tool  // undo targets this mouse
        return settings.recordingBinding(
            String(localized: "Cursor Speed"), toolOwned: true,
            get: { tool.mouseSpeed },
            set: { tool.mouseSpeed = $0 })
    }

    private var relativeCursorMovementBinding: Binding<Bool> {
        let tool = self.tool  // undo targets this tool
        if tool.isMouse {
            return settings.recordingBinding(
                String(localized: "Relative Cursor Movement"), toolOwned: true,
                get: { tool.mouseRelativeMovement },
                set: { tool.mouseRelativeMovement = $0 })
        }
        return settings.recordingBinding(
            String(localized: "Relative Cursor Movement"), toolOwned: true,
            get: { tool.relativeCursorMovement },
            set: { tool.relativeCursorMovement = $0 })
    }

    private var tipUpAssistBinding: Binding<Double> {
        let tool = self.tool  // undo targets this pen
        return settings.recordingBinding(
            String(localized: "Tip-up Assist"), toolOwned: true,
            get: { tool.tipUpAssistDelay },
            set: { tool.tipUpAssistDelay = $0 })
    }

    private func requireContactBinding(_ action: RequireContactActions) -> Binding<Bool> {
        let tool = self.tool  // undo targets this pen
        return settings.recordingBinding(
            String(localized: "Require Contact", comment: "Setting label and undo action name: which side-button actions engage only while the pen touches the surface, in the Pen Feel pane"), toolOwned: true,
            get: { tool.requireContact.contains(action) },
            set: { on in
                if on { tool.requireContact.insert(action) } else { tool.requireContact.remove(action) }
            })
    }

    private var dragThresholdBinding: Binding<Double> {
        let tool = self.tool  // undo targets this pen
        return settings.recordingBinding(
            String(localized: "Drag Threshold"), toolOwned: true,
            get: { tool.dragThreshold },
            set: { tool.dragThreshold = $0 })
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

    private var doubleClickLabel: String { Self.doubleClickLabel(tool.doubleClickTravel) }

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

// MARK: - Pressure presets

private enum PressurePreset: CaseIterable {
    case soft, linear, firm

    var curve: BezierCurve {
        switch self {
        case .soft: return .soft
        case .linear: return .linear
        case .firm: return .firm
        }
    }

    var title: String {
        switch self {
        case .soft: return String(localized: "Soft", comment: "Pressure curve preset button — soft response")
        case .linear: return String(localized: "Linear", comment: "Pressure curve preset button — linear response")
        case .firm: return String(localized: "Firm", comment: "Pressure curve preset button — firm response")
        }
    }

    var help: String {
        switch self {
        case .soft:
            return String(
                localized: "Soft response. Light pressure reaches full output quickly. Good for loose, expressive work.",
                comment: "Tooltip on the Soft pressure curve button")
        case .linear:
            return String(
                localized: "Linear response. Equal pen force produces equal pressure output. Best for general use.",
                comment: "Tooltip on the Linear pressure curve button")
        case .firm:
            return String(
                localized: "Firm response. It takes more force to reach full output. Good for precise detail work.",
                comment: "Tooltip on the Firm pressure curve button")
        }
    }

    var undoName: String {
        switch self {
        case .soft: return String(localized: "Soft Curve", comment: "Undo action name: pressure curve preset in the Pen Feel pane")
        case .linear: return String(localized: "Linear Curve", comment: "Undo action name: pressure curve preset in the Pen Feel pane")
        case .firm: return String(localized: "Firm Curve", comment: "Undo action name: pressure curve preset in the Pen Feel pane")
        }
    }
}

/// Highlights the preset in use, or none for a curve shaped by hand. AppKit's
/// control, because a SwiftUI segmented picker has no tooltip per segment.
private struct PressurePresetControl: NSViewRepresentable {
    @ObservedObject var tool: ToolSettings
    let choose: (PressurePreset) -> Void

    @Environment(\.textScale) private var textScale

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let presets = PressurePreset.allCases
        let control = NSSegmentedControl(
            labels: presets.map(\.title), trackingMode: .selectOne,
            target: context.coordinator, action: #selector(Coordinator.clicked(_:)))
        control.segmentDistribution = .fillEqually
        for (i, preset) in presets.enumerated() { control.setToolTip(preset.help, forSegment: i) }
        control.setAccessibilityLabel(
            String(localized: "Pressure Curve", comment: "Undo action name: pressure curve change"))
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.choose = choose
        control.font = .systemFont(ofSize: NSFont.systemFontSize * textScale)
        // -1 clears the selection.
        control.selectedSegment = PressurePreset.allCases.firstIndex { $0.curve == tool.pressureCurve } ?? -1
    }

    @MainActor final class Coordinator: NSObject {
        var choose: ((PressurePreset) -> Void)?

        @objc func clicked(_ sender: NSSegmentedControl) {
            let presets = PressurePreset.allCases
            guard presets.indices.contains(sender.selectedSegment) else { return }
            choose?(presets[sender.selectedSegment])
        }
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
            // Inset, so a handle on the edge shows whole.
            let plot = CGRect(origin: .zero, size: geo.size).insetBy(dx: 10, dy: 10)
            // Read here so a drag redraws; the drawing closure alone isn't tracked.
            let _ = shownCurve
            CGCanvas { ctx, _ in
                drawGrid(ctx: ctx, plot: plot)
                drawThreshold(ctx: ctx, plot: plot)
                drawCurve(ctx: ctx, plot: plot)
                drawHandles(ctx: ctx, plot: plot)
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if !draggingP1 && !draggingP2 {
                            // First drag event on a handle — capture snapshot for undo
                            pressureCurveSnapshot = tool.pressureCurve
                        }
                        handle(drag: v, plot: plot)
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

    private func drawGrid(ctx: CGCanvas.Context, plot: CGRect) {
        var path = Path(plot)
        for i in 1..<4 {
            let x = plot.minX + plot.width * Double(i) / 4
            let y = plot.minY + plot.height * Double(i) / 4
            path.move(to: CGPoint(x: x, y: plot.minY))
            path.addLine(to: CGPoint(x: x, y: plot.maxY))
            path.move(to: CGPoint(x: plot.minX, y: y))
            path.addLine(to: CGPoint(x: plot.maxX, y: y))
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
    private func drawThreshold(ctx: CGCanvas.Context, plot: CGRect) {
        guard tool.pressureThreshold > 0 else { return }
        let x = plot.minX + effectiveOnset * plot.width
        let rect = CGRect(x: plot.minX, y: plot.minY, width: x - plot.minX, height: plot.height)
        ctx.fill(Path(rect), with: .color(.secondary.opacity(0.12)))
        var line = Path()
        line.move(to: CGPoint(x: x, y: plot.minY))
        line.addLine(to: CGPoint(x: x, y: plot.maxY))
        ctx.stroke(line, with: .color(.secondary.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
    }

    private func drawCurve(ctx: CGCanvas.Context, plot: CGRect) {
        var path = Path()
        let curve = shownCurve
        // Mirrors ToolSettings.buildLUT: flat at zero through the dead zone,
        // then the curve over the rescaled remainder. Drawing the bare Bézier
        // from the origin would show the tip responding inside a region where
        // the LUT actually outputs nothing.
        let t = Swift.min(Swift.max(tool.pressureThreshold, 0), 0.95)
        path.move(to: toCanvas(x: 0, y: 0, plot: plot))
        if t > 0 { path.addLine(to: toCanvas(x: t, y: 0, plot: plot)) }
        // 32-segment polyline approximation of the bezier.
        for i in 1...32 {
            let s = Double(i) / 32.0
            path.addLine(to: toCanvas(x: t + s * (1 - t), y: curve.evaluate(s), plot: plot))
        }
        var area = path
        area.addLine(to: toCanvas(x: 1, y: 0, plot: plot))
        area.closeSubpath()
        ctx.fill(area, with: .color(accent.opacity(0.15)))
        ctx.stroke(
            path, with: .color(accent), style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }

    private func drawHandles(ctx: CGCanvas.Context, plot: CGRect) {
        let curve = shownCurve
        let p0 = toCanvas(x: 0, y: 0, plot: plot)
        let p1 = toCanvas(x: curve.p1.x, y: curve.p1.y, plot: plot)
        let p2 = toCanvas(x: curve.p2.x, y: curve.p2.y, plot: plot)
        let p3 = toCanvas(x: 1, y: 1, plot: plot)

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

    private func handle(drag: DragGesture.Value, plot: CGRect) {
        let pt = fromCanvas(drag.location, plot: plot)

        let p1Canvas = toCanvas(
            x: shownCurve.p1.x,
            y: shownCurve.p1.y, plot: plot)
        let p2Canvas = toCanvas(
            x: shownCurve.p2.x,
            y: shownCurve.p2.y, plot: plot)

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
    private func toCanvas(x: Double, y: Double, plot: CGRect) -> CGPoint {
        CGPoint(x: plot.minX + x * plot.width, y: plot.minY + (1 - y) * plot.height)
    }

    private func fromCanvas(_ pt: CGPoint, plot: CGRect) -> CGPoint {
        CGPoint(
            x: Swift.min(Swift.max((pt.x - plot.minX) / plot.width, 0), 1),
            y: Swift.min(Swift.max(1 - (pt.y - plot.minY) / plot.height, 0), 1))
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
