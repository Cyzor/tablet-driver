// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI
import TabletKit

// MARK: - ButtonsView

struct ButtonsView: View {
    @ObservedObject var settings: TabletSettings
    @ObservedObject var tabletManager: TabletManager
    @ObservedObject var registry: DeviceRegistry
    /// Ring mode names, passed down from here, can name a file.
    @ObservedObject private var openTargetNames = OpenTargetNames.shared
    let instanceKey: DeviceInstanceKey?
    /// The pen or mouse this window is for, shown without the tablet's own
    /// controls; nil follows the one in use.
    var shownTool: DeviceRegistry.KnownTool? = nil
    /// Sections only, for an ExpressKey Remote folded into its tablet's pane.
    var isEmbeddedRemote = false
    /// Model axis of the bound unit — spec/catalog lookups key on this.
    var productID: Int? { instanceKey?.productID }

    @Environment(\.controlActiveState) private var controlActiveState
    @State private var isLiveResizing = false
    /// Bumped when the ring diagram's center is clicked, starting recording
    /// in the Center row's binding field — direct manipulation on the diagram.
    @State var centerRecordToken = 0
    /// Same for the pen and mouse diagrams' parts: tip, eraser, buttons 1–5.
    @State var penRecordTokens = [0, 0, 0, 0, 0, 0, 0]
    /// Same for the tablet diagram's keys and the second dial's toggle.
    @State var keyRecordTokens = Array(repeating: 0, count: 16)
    @State var dial2RecordToken = 0
    @State var bezelRecordTokens = Array(repeating: 0, count: ControlTarget.bezelSlotCount)

    /// Live button state, zeroed when this window is not key or is live-resizing.
    /// Zeroing during resize stops ~100 Hz tablet events from compounding the
    /// window-geometry invalidations that already occur every resize frame.
    private var liveButtons: LiveButtonState {
        guard controlActiveState == .key, !isLiveResizing else { return LiveButtonState() }
        return liveSource?.liveButtons ?? LiveButtonState()
    }

    /// This window's tablet when connected, else the active one, shown
    /// muffled so it doesn't read as this tablet working.
    /// Each dial's turning state, zeroed like `liveButtons`.
    var dialsTurning: [Bool] {
        guard controlActiveState == .key, !isLiveResizing else { return [false, false] }
        return liveSource?.dialsTurning ?? [false, false]
    }

    /// The mouse wheel's turning state, zeroed like `liveButtons`.
    var mouseWheelTurning: Bool {
        guard controlActiveState == .key, !isLiveResizing else { return false }
        return liveSource?.mouseWheelTurning ?? false
    }

    private var liveSource: DeviceContext? {
        if let shownTool {
            return tabletManager.context(forKey: instanceKey).flatMap { $0.isConnected && $0.isInUse(shownTool) ? $0 : nil }
        }
        if let own = tabletManager.context(forKey: instanceKey), own.isConnected { return own }
        return tabletManager.activeContext
    }

    var liveInputMuffled: Bool {
        shownTool == nil && instanceKey != nil && liveSource !== tabletManager.context(forKey: instanceKey)
    }

    // Not private: read from the ButtonsView extension in
    // ButtonsView+Bindings.swift.
    var tool: ToolSettings { shownTool.map(settings.toolSettings(for:)) ?? settings.activeTool }

    var spec: TabletSpec? {
        guard let pid = productID else { return nil }
        return Self.layoutSpec(productID: pid, context: tabletManager.context(forKey: instanceKey))
    }

    /// A listed tool's catalog entry; an eraser end gives its pen's.
    static func spec(of tool: DeviceRegistry.KnownTool) -> ToolSpec? {
        guard let spec = tool.toolCode.flatMap({ ToolCatalog.spec(forToolCode: $0) }) else { return nil }
        return spec.toolType == .eraser ? pen(forEraser: spec) ?? spec : spec
    }

    var activeToolSpec: ToolSpec? {
        if let shownTool { return Self.spec(of: shownTool) }
        guard let ctx = tabletManager.context(forKey: instanceKey) else { return nil }
        // Use the last-known tool, not just the currently-in-proximity one:
        // otherwise the button layout reverts to a generic default every
        // time the pen briefly lifts off, since activeToolCode goes back to
        // 0 on proximity exit.
        let tool = ToolCatalog.spec(forToolCode: ctx.lastKnownToolCode)
        // A flipped pen reports its eraser end as the tool. The pane shows the
        // pen it belongs to, so its buttons and drawing stay put.
        guard let eraser = tool, eraser.toolType == .eraser else { return tool }
        return Self.pen(forEraser: eraser) ?? eraser
    }

    /// The pen whose eraser end is `eraser`, or nil if none is listed.
    static func pen(forEraser eraser: ToolSpec) -> ToolSpec? {
        let pen = ToolCatalog.allTools.values.first { $0.eraserToolCode == eraser.toolCode }
            // Erasers set bit 3 of their pen's code.
            ?? ToolCatalog.allTools[eraser.toolCode & ~UInt16(0x0008)]
        guard let pen, pen.toolType != .eraser, pen.toolType != .mouse else { return nil }
        return pen
    }

    /// False only for a known pen the catalog lists without an eraser end,
    /// and only until one is seen: an eraser recorded for it wins.
    var penHasEraser: Bool {
        guard let pen = activeToolSpec, pen.toolType != .mouse, !pen.hasEraserVariant else { return true }
        return registry.allKnownTools.contains { known in
            guard let code = known.toolCode, code != pen.toolCode else { return false }
            if let eraser = ToolCatalog.spec(forToolCode: code) {
                return eraser.toolType == .eraser && Self.pen(forEraser: eraser)?.toolCode == pen.toolCode
            }
            return code & ~UInt16(0x0008) == pen.toolCode
        }
    }

    var hasTouchRing: Bool { spec?.hasTouchRing == true }
    var hasDualRings: Bool { spec?.hasDualRings == true }
    var hasTouchStrips: Bool { spec?.hasTouchStrips == true }
    var touchStripCount: Int { spec?.touchStripCount ?? 0 }
    var hasIndependentStrips: Bool { spec?.hasIndependentStrips == true }
    /// Each strip has its own toggle and modes (Cintiq 21UX2).
    var hasStripToggles: Bool { spec?.hasStripToggles == true }
    /// True for PTK-470/670/870 (Intuos Pro gen 3): mechanical rotate-only
    /// dials rather than a capacitive touch ring. Drives the "Dial" vs.
    /// "Touch Ring" section label and hides the center-click row: these dials
    /// don't press, and mode cycling lives on an ExpressKey ("Dial toggle").
    /// See `TabletSpec.hasMechanicalDial`.
    var hasMechanicalDial: Bool { spec?.hasMechanicalDial == true }

    /// Whether to draw the split left/right *pad* layout (three toggle buttons
    /// plus five express keys per side, sixteen fixed slots). That shape is a
    /// Cintiq 24HD trait, not a consequence of having two rings: the gen-3
    /// Intuos Pro also sets `hasDualRings` but has a single eight-key column.
    /// Keyed on the family rather than `buttonCount`, since the Cintiq itself
    /// declares `buttonCount: 8` while filling all sixteen slots — the
    /// dual-sided layout has never respected that field for anyone.
    var hasSplitPadLayout: Bool { spec?.hasSplitPadLayout == true }
    /// What each ring or dial's modes do, for jump-to-mode labels.
    var ringModeNames: [[String]] { settings.rotaryModeNames }
    var bezelButtonCount: Int { spec?.bezelButtonCount ?? 0 }
    var firstBezelButtonSlot: Int { spec?.firstBezelButtonSlot ?? 0 }
    /// ExpressKey Remote: keys and a ring, no pen. Its firmware owns the
    /// ring's mode button, so that row is omitted.
    var isRemote: Bool { spec?.format == .expressKeyRemote }

    // MARK: - Companion peripheral (e.g. Xencelabs Quick Keys puck/dongle)

    /// PID of an aux-only companion peripheral for this tablet: the Quick
    /// Keys puck/dongle or an ExpressKey Remote. A live connection wins
    /// (`DeviceCompanions.connectedCompanion`); failing that, a
    /// companion seen earlier this session still resolves so its section
    /// stays visible — grayed via `companionIsConnected` — instead of
    /// vanishing while the accessory is detached (disable-vs-hide rule:
    /// disconnection is temporary state, not a capability change).
    var companionProductID: Int? {
        productID.flatMap { Self.companionProductID(forProductID: $0, in: tabletManager) }
    }

    /// The companion of tablet `pid`; see `companionProductID`. Shared
    /// with the Info pane.
    static func companionProductID(forProductID pid: Int, in tabletManager: TabletManager) -> Int? {
        if let live = DeviceCompanions.connectedCompanion(
            forProductID: pid, connectedProductIDs: tabletManager.connectedProductIDs)
        {
            return live
        }
        return VendorDeviceRegistry.profile(forProductID: pid)?.companions
            .first { tabletManager.contexts[$0] != nil }
    }

    /// This window's own device, live right now. Distinct from
    /// `companionIsConnected`: when the puck has no pen-bearing partner it
    /// gets its own window and *is* the bound device, so the Quick Keys
    /// Hardware rows gate on this instead.
    private var isSelfConnected: Bool {
        tabletManager.context(forKey: instanceKey)?.isConnected == true
    }

    var companionIsConnected: Bool {
        companionContext?.isConnected == true
    }

    var companionContext: DeviceContext? {
        companionProductID.flatMap { tabletManager.contexts[$0] }
    }

    var companionSpec: TabletSpec? {
        guard let pid = companionProductID, let ctx = companionContext else { return nil }
        return VendorDeviceRegistry.drivableSpec(forVendorID: ctx.vendorID, productID: pid)
    }

    /// Live button state for the companion, zeroed under the same
    /// not-key/live-resizing conditions as the tablet's own `liveButtons`.
    var companionLiveButtons: LiveButtonState {
        guard controlActiveState == .key, !isLiveResizing else { return LiveButtonState() }
        return companionContext?.liveButtons ?? LiveButtonState()
    }

    /// Whether the companion's dial is turning, zeroed like `companionLiveButtons`.
    var companionDialTurning: Bool {
        guard controlActiveState == .key, !isLiveResizing else { return false }
        return companionContext?.dialsTurning.first == true
    }

    /// Number of express-key rows to display in the single-sided section.
    /// Driven by the active device spec so PTK-670/870 (8 keys — the dials
    /// themselves have no press action at all; their mode-cycle toggle is
    /// itself an ExpressKey function, not a separate control counted here)
    /// and DTU (4 keys) get the right row count instead of a hard-coded 8.
    /// Clamped to the storage limit of `expressKeyBindings` (16) for safety.
    var expressKeyCount: Int {
        let count = spec?.buttonCount ?? 8
        return min(max(count, 0), 16)
    }

    // MARK: - Body

    var body: some View {
        let _ = BodyCounter.note("Buttons")
        Group {
            if isEmbeddedRemote {
                singleSidedSection(lb: liveButtons)
            } else {
                pane
            }
        }
        .environment(\.liveInputMuffled, liveInputMuffled)
    }

    /// The settings this pane shows; in a pen's or mouse's window, only its own.
    private var overrideKeys: Set<String> {
        guard let shownTool else { return AppOverrideBar.buttonKeys }
        return AppOverrideBar.buttonKeys.filter {
            SettingKey.named($0)?.group == .pen
                && !(shownTool.isMouse && [SettingKey.tipBinding.name, SettingKey.eraserBinding.name].contains($0))
        }
    }

    private var pane: some View {
        SettingsPane(
            settings: settings, tabletManager: tabletManager, registry: registry,
            instanceKey: instanceKey, shownTool: shownTool, overrideKeys: overrideKeys,
            onResetToDefaults: resetToDefaults,
            onResetAppOverride: shownTool != nil ? nil : { bundleID in
                companionContext?.settings.removeAppOverride(
                    bundleID: bundleID, keyScope: AppOverrideBar.buttonKeys, fromDeviceDefaults: true)
                followChipSelection()
            }
        ) {
            // Aux-only devices (Quick Keys puck/dongle) have no pen digitizer,
            // so the pen-buttons section is structurally inapplicable — and
            // instead of the generic express-key/ring layout they get the
            // exact same QuickKeysSectionView that quickKeysSection folds into
            // a tablet's window, just fed from this window's own settings and
            // live state. One component, identical look and behavior (LED
            // color wells included) wherever the puck's controls appear.
            if shownTool != nil {
                penButtonsSection(lb: liveButtons)
            } else if spec?.format == .xencelabs && spec?.maxX == 0 {
                QuickKeysSectionView(
                    settings: settings, spec: spec, liveButtons: liveButtons,
                    dialTurning: dialsTurning[0],
                    isDeviceConnected: isSelfConnected,
                    nameLabel: DeviceNameLabel(
                        tabletManager: tabletManager, registry: registry, instanceKey: instanceKey))
            } else if isRemote {
                singleSidedSection(lb: liveButtons)
            } else {
                penButtonsSection(lb: liveButtons)
                tabletSection(lb: liveButtons)
                if hasSplitPadLayout {
                    dualSidedSection(lb: liveButtons)
                } else {
                    singleSidedSection(lb: liveButtons)
                }
                if bezelButtonCount > 0 {
                    bezelButtonsSection(lb: liveButtons)
                }
            }
        }
        .background(
            LiveResizeDetector(isResizing: $isLiveResizing)
                .allowsHitTesting(false)
        )
        // A companion seen in a *previous* session has a registry row but no
        // context yet, and `companionProductID` resolves through contexts —
        // without this the Quick Keys section vanishes until the puck powers
        // on (or its standalone window happens to create the context). Stub
        // it up front so the section renders (editable, with a "Not
        // connected" header hint) instead of disappearing.
        .onAppear {
            if let pid = productID, shownTool == nil {
                tabletManager.ensureCompanionStubs(forOwnerProductID: pid)
            }
            followChipSelection()
        }
        .onChange(of: settings.activeAppOverride?.bundleID) { _ in followChipSelection() }
        .onChange(of: companionProductID) { _ in followChipSelection() }
        // Another tablet's window may share the companion and show another app.
        .onChange(of: controlActiveState) { if $0 == .key { followChipSelection() } }
        // Undo can move the companion to another app without the chip changing.
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange, object: settings.undoManager)) { _ in
            followChipSelection()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange, object: settings.undoManager)) { _ in
            followChipSelection()
        }
    }

    /// The companion keeps its own per-app overrides. Its section here shows
    /// the one for the app chosen in this window's chip bar.
    private func followChipSelection() {
        guard shownTool == nil else { return }
        let selected = settings.activeAppOverride
        companionContext?.settings.followAppOverride(
            bundleID: selected?.bundleID, appName: selected?.appName)
    }

    // MARK: - Reset to Defaults

    /// Restores every setting in `AppOverrideBar.buttonKeys` to its shipped
    /// default. Pen and bezel buttons are cleared rather than set, so each
    /// tool and model falls back to its own.
    private typealias ButtonSettingsState = (
        expressKeys: [ButtonBinding], bezelButtons: String, touchRingButton: ButtonBinding, touchRingButton2: ButtonBinding,
        touchRingSlots: [ControlSlot], touchRingActiveSlot: Int, touchRingActiveSlot2: Int,
        rotaries: RotarySet, reverseRingDirection: Bool
    )

    private func resetToDefaults() {
        guard shownTool == nil else {
            return applyButtonToolReset(.init(), undoTo: tool.storedBindings, on: tool)
        }
        // The Global chip selects Global just before this; the companion
        // would otherwise follow only after the pane redraws.
        followChipSelection()
        let settingsOld: ButtonSettingsState = (
            settings.expressKeyBindings, settings.bezelButtonRaw, settings.touchRingButtonBinding, settings.touchRingButtonBinding2,
            settings.touchRingSlots, settings.touchRingActiveSlotIndex, settings.touchRingActiveSlotIndex2,
            settings.rotaries, settings.reverseRingDirection
        )
        let vendorID = tabletManager.context(forKey: instanceKey)?.vendorID ?? 0x056A
        let defaults = settings.defaultAssignments(
            expressKeys: TabletSettings.defaultExpressKeyBindings(
                vendorID: vendorID, splitPad: hasSplitPadLayout,
                modeKeys: spec.map { TabletControlMap.modeKeyDefaults(productID: $0.productID, spec: $0) } ?? [:]),
            carry: turnCarry(from: .landscape, to: settings.tabletOrientation))
        let defaultRotaries = RotarySet(
            controls: defaults.rotaries ?? settings.rotaries.controls,
            controlsAreIndependent: settings.rotaries.controlsAreIndependent)
        let settingsDefaults: ButtonSettingsState = (
            defaults.expressKeys, "", defaults.center, defaults.center2,
            defaults.sharedSlots, defaults.activeSlot, defaults.activeSlot2, defaultRotaries, defaults.reverseDirection
        )

        settings.undoManager?.beginUndoGrouping()
        applyButtonToolReset(.init(), undoTo: settings.activeTool.storedBindings, on: settings.activeTool)
        applyButtonSettingsReset(settingsDefaults, undoTo: settingsOld)

        // A connected companion puck/dongle (Quick Keys) keeps its own,
        // separate TabletSettings instance — see quickKeysSection's doc
        // comment. Without this, "Reset Pane to Defaults" only touched the
        // tablet's own bindings and silently left the companion's express
        // keys/dial exactly as the user had them, even though its rows are
        // folded into this same pane.
        if let companionSettings = companionContext?.settings {
            companionSettings.editingSelection {
                let companionSettingsOld: ButtonSettingsState = (
                    companionSettings.expressKeyBindings, companionSettings.bezelButtonRaw,
                    companionSettings.touchRingButtonBinding,
                    companionSettings.touchRingButtonBinding2,
                    companionSettings.touchRingSlots, companionSettings.touchRingActiveSlotIndex,
                    companionSettings.touchRingActiveSlotIndex2,
                    companionSettings.rotaries, companionSettings.reverseRingDirection
                )
                let companionVendorID = companionContext?.vendorID ?? vendorID
                let companionSettingsDefaults: ButtonSettingsState = (
                    TabletSettings.defaultExpressKeyBindings(vendorID: companionVendorID),
                    "", ButtonBinding(kind: .ringCycle), ButtonBinding(kind: .ringCycle2),
                    ControlSlot.defaults, 0, 0, companionSettings.rotaries.resetToDefaults(), false
                )
                applyButtonSettingsReset(
                    companionSettingsDefaults, undoTo: companionSettingsOld, on: companionSettings)
            }
        }

        settings.undoManager?.endUndoGrouping()
    }

    /// Self-recursive so "Reset to Defaults" also redoes the tool-owned half.
    private func applyButtonToolReset(_ new: ToolSettings.StoredBindings, undoTo old: ToolSettings.StoredBindings, on t: ToolSettings) {
        t.storedBindings = new
        settings.objectWillChange.send()
        settings.record(String(localized: "Reset to Defaults", comment: "Undo action name: restoring a pane's controls to their defaults")) {
            self.applyButtonToolReset(old, undoTo: new, on: t)
        }
    }

    /// Self-recursive so "Reset to Defaults" also redoes the settings-owned half.
    /// `on` defaults to the pane's own tablet settings; the companion
    /// puck/dongle reset (see `resetToDefaults`) passes its own instance so
    /// undo/redo replays against the correct device's storage.
    private func applyButtonSettingsReset(
        _ new: ButtonSettingsState, undoTo old: ButtonSettingsState, on target: TabletSettings? = nil
    ) {
        let target = target ?? settings
        target.expressKeyBindings = new.expressKeys
        target.bezelButtonRaw = new.bezelButtons
        target.touchRingButtonBinding = new.touchRingButton
        target.touchRingButtonBinding2 = new.touchRingButton2
        target.touchRingSlots = new.touchRingSlots
        target.touchRingActiveSlotIndex = new.touchRingActiveSlot
        target.touchRingActiveSlotIndex2 = new.touchRingActiveSlot2
        target.rotaries = new.rotaries
        target.reverseRingDirection = new.reverseRingDirection
        target.record(String(localized: "Reset to Defaults", comment: "Undo action name: restoring a pane's controls to their defaults")) {
            self.applyButtonSettingsReset(old, undoTo: new, on: target)
        }
    }

    // MARK: - Touch ring / strip slots section

    /// The mode block for a ring or strip: label row, then the mode list,
    /// with the clickable ring diagram when `showsDiagram` is set.
    ///
    /// `ring` picks the control by where you see it: `.primary` for a single
    /// ring, a strip, or the first of two rings or dials; `.secondary` for
    /// the second. `showsLabel` is false directly under a heading that says
    /// the same; the mode list shows the control in use by itself. Modes are
    /// numbered by place too, so Mode 1 is always the diagram's upper left,
    /// where the tablet lights it.
    enum RingIdentity { case primary, secondary }

    @ViewBuilder
    func touchRingSlotsSection(
        _ label: String, showsLabel: Bool = true, isActive: Bool, showsDiagram: Bool = false,
        showsModeBadge: Bool = false,
        ring: RingIdentity = .primary,
        onCenterTap: (() -> Void)? = nil,
        centerBinding: Binding<ButtonBinding>? = nil,
        side: Image? = nil,
        strip: Int? = nil,
        scrollTarget: ControlTarget? = nil
    ) -> some View {
        // A strip with modes of its own is the rotary in its place.
        let place = strip ?? (ring == .primary ? 0 : 1)
        let shown = placed(strip != nil && hasIndependentStrips ? .strip(place)
            : hasMechanicalDial ? .dial(place) : .ring(place))
        let physical = shown.index
        // Label row — "Touch Ring", or a strip's side, with live-active
        // indicator. A strip's side shows as a symbol, with its words for VoiceOver.
        // A diagram click on the ring, dial, or strip scrolls here.
        let scrollID = rowID(scrollTarget ?? shown)
        if showsLabel {
            HStack(spacing: 6) {
                activeIndicator(isActive)
                if let side {
                    side
                        .foregroundStyle(isActive ? .primary : .secondary)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(label)
                } else {
                    labelText(label, isActive: isActive)
                }
                Spacer(minLength: 0)
            }
            .id(scrollID)
        }

        // Show only as many slots as the spec declares (default 4); model always stores 4.
        let ringSlotCount = spec?.ringSlotCount ?? 4
        let control: RotaryIndex = physical == 0 ? .first : .second
        let rotary = settings.rotary(control)
        // Mode m as you see it is saved slot `saved(m)`: only a ring with
        // lamps at its corners moves them as the tablet turns.
        let shift = showsDiagram && rotary.slots.count == 4 ? ringLampShift : 0
        let saved: (Int) -> Int = { ($0 + shift) % 4 }
        let slots = shift == 0 ? rotary.slots : rotary.slots.indices.map { rotary.slots[saved($0)] }
        let activeIndex = shift == 0 ? rotary.activeSlotIndex : (rotary.activeSlotIndex - shift + 4) % 4
        let modes = TouchRingModeListView(
            slots: slots,
            shownSlotCount: min(rotary.slots.count, ringSlotCount),
            ringSlotCount: ringSlotCount,
            // Another tablet's ring isn't this one's.
            isRingActive: isActive && !liveInputMuffled,
            activeSlotIndex: activeIndex,
            // No physical center action on mechanical-dial hardware (see
            // `hasMechanicalDial`), so the diagram's center dot never lights
            // regardless of whatever `touchRingButtonDown` happens to read.
            centerDown: hasMechanicalDial || liveInputMuffled ? false : centerDown(physical, lb: liveButtons),
            showsDiagram: showsDiagram,
            showsModeBadge: showsModeBadge,
            actionBinding: { self.slotActionBinding(control: control, at: shift == 0 ? $0 : saved($0)) },
            speedBinding: { self.slotSpeedBinding(control: control, at: shift == 0 ? $0 : saved($0)) },
            cwBinding: { self.slotBinding(control: control, for: shift == 0 ? $0 : saved($0), direction: .cw) },
            ccwBinding: { self.slotBinding(control: control, for: shift == 0 ? $0 : saved($0), direction: .ccw) },
            onCenterTap: onCenterTap,
            centerBinding: centerBinding
        )
        if showsLabel { modes } else { modes.id(scrollID) }
    }

    // buttonRow / activeIndicator / labelText live in ButtonRow.swift,
    // shared with QuickKeysSectionView.

}

#Preview("ExpressKey Remote") {
    let key = DeviceInstanceKey(productID: 0x0331, instance: "preview")
    ButtonsView(
        settings: TabletSettings(instanceKey: key), tabletManager: .shared,
        registry: .shared, instanceKey: key)
        .frame(width: 620, height: 900)
}

// MARK: - Shared row labels

/// Static so the Display pane's toggle hint names each button as this pane does.
extension ButtonsView {
    /// The spec that decides this pane's layout.
    static func layoutSpec(productID pid: Int, context ctx: DeviceContext?) -> TabletSpec? {
        // Most devices are in the registry keyed by their own PID.
        // The ACK-40401 wireless dongle's own registry entry is a
        // name-only placeholder (maxX/maxY/buttonCount all 0) — skip it
        // and fall back to the paired tablet's PID reported over the RF
        // link instead of showing an empty Buttons pane.
        if let s = WacomDeviceRegistry.spec(for: pid), s.maxX > 0 || s.isAuxOnly { return s }
        guard let ctx else { return nil }
        if ctx.pairedProductID > 0 { return WacomDeviceRegistry.spec(for: ctx.pairedProductID) }
        // Non-Wacom drivable devices (Xencelabs) aren't in WacomDeviceRegistry
        // at all — use the same spec the session attached the live driver with.
        return VendorDeviceRegistry.drivableSpec(forVendorID: ctx.vendorID, productID: pid)
    }

    /// Mice show all 5 HID-path button slots: `buttonCount` describes only
    /// the digitizer path. `tool` is nil until a pen first reports in; 3
    /// covers the Xencelabs 3 Button Pen until then.
    static func penButtonCount(tool: ToolSpec?, device: TabletSpec?) -> Int {
        tool?.toolType == .mouse ? 5 : (tool?.buttonCount ?? (device?.format == .xencelabs ? 3 : 2))
    }

    /// Label for pen or mouse button `n`, counting from 1.
    static func penButtonLabel(_ n: Int, count: Int, isMouse: Bool) -> String {
        if isMouse {
            switch n {
            case 1: return String(localized: "Button 1", comment: "Pen button row label: mouse button 1")
            case 2: return String(localized: "Button 2", comment: "Pen button row label: mouse button 2")
            case 3: return String(localized: "Button 3", comment: "Pen button row label: mouse button 3")
            case 4: return String(localized: "Button 4", comment: "Pen button row label: mouse button 4")
            default: return String(localized: "Button 5", comment: "Pen button row label: mouse button 5")
            }
        }
        switch n {
        case 1 where count == 1: return String(localized: "Side button", comment: "Pen button row label: single side button")
        case 1: return String(localized: "Side button 1", comment: "Pen button row label: first side button")
        case 2: return String(localized: "Side button 2", comment: "Pen button row label: second side button")
        case 3: return String(localized: "Side button 3", comment: "Pen button row label: third side button")
        case 4: return String(localized: "Side button 4", comment: "Pen button row label: fourth side button")
        default: return String(localized: "Side button 5", comment: "Pen button row label: fifth side button")
        }
    }

    /// Split-pad slots per side: three toggle buttons, then five express keys.
    static func splitPadKeyLabel(slot: Int) -> (side: String, label: String) {
        let side = slot < 8
            ? String(localized: "Left", comment: "Left touch strip row label")
            : String(localized: "Right", comment: "Right touch strip row label")
        let i = slot % 8
        let label = i < 3
            ? String(localized: "Button \(i + 1)", comment: "Toggle button N label, e.g. 'Button 1'")
            : String(localized: "Key \(i - 2)", comment: "Express key N label, e.g. 'Key 1'")
        return (side, label)
    }

    // ExpressKey Remote slots by group, numbered as the drawing shows them,
    // ring at the right: the ring's keys clockwise from the top, the outer
    // ones along the top and then the bottom, as on Quick Keys. The groups are
    // Wacom's; nobody names the keys. Indices follow libwacom's layout (wire
    // bit N+1 → key N; bit 0 is the ring toggle). Slot 16 arrives past the 16
    // express-key slots, in bezel binding 0.
    static let remoteRingKeySlots = [0, 1, 2, 3, 4]
    static let remoteOuterKeySlots = [15, 11, 8, 5, 16, 13, 10, 7]
    static let remoteInnerKeySlots = [14, 12, 9, 6]

    /// A key's label in its group's section.
    static func remoteKeyLabel(slot: Int) -> String {
        let group = [remoteRingKeySlots, remoteOuterKeySlots, remoteInnerKeySlots].first { $0.contains(slot) }
        let n = (group?.firstIndex(of: slot) ?? 0) + 1
        return String(localized: "Key \(n)", comment: "Express key N label, e.g. 'Key 1'")
    }

    /// A key's name where its section doesn't say which group it's in.
    static func remoteKeyName(slot: Int) -> String {
        if let n = remoteRingKeySlots.firstIndex(of: slot) {
            return String(localized: "Ring Key \(n + 1)", comment: "ExpressKey Remote: a key around the touch ring, outside its section")
        }
        if let n = remoteOuterKeySlots.firstIndex(of: slot) {
            return String(localized: "Outer Key \(n + 1)", comment: "ExpressKey Remote: one of the outer keys, outside its section")
        }
        let n = (remoteInnerKeySlots.firstIndex(of: slot) ?? 0) + 1
        return String(localized: "Inner Key \(n)", comment: "ExpressKey Remote: one of the inner keys, outside its section")
    }
}
