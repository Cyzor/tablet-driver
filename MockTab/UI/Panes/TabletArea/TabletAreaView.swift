// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import TabletKit

/// Interactive tablet active-area editor.
/// Shows the full digitizer surface with a crop-tool-style draggable
/// active area rectangle — resizable from all four edges and corners,
/// repositionable by dragging the interior.
struct TabletAreaView: View {
    @Environment(\.controlActiveState) private var controlActiveState
    @ObservedObject var settings: TabletSettings

    @ObservedObject var tabletManager: TabletManager
    @ObservedObject var registry: DeviceRegistry

    /// The physical unit this view is currently showing.
    let boundKey: DeviceInstanceKey?
    /// Model axis of the bound unit — spec/catalog lookups key on this.
    private var boundProductID: Int? { boundKey?.productID }

    @AppStorage(AppearancePrefs.storageKey) private var textSizeIndex: Int = AppearancePrefs.defaultIndex
    private var textScale: CGFloat { AppearancePrefs.scale(forIndex: textSizeIndex) }

    /// Width of the leading status-glyph column in the calibration section, so
    /// every row's label starts on the same edge whatever glyph precedes it.
    static let statusGutter: CGFloat = 20

    /// Cursor offset is a nudge on top of calibration, not a mapping control —
    /// ±20 pt is well past any real parallax and keeps the pad's arrow on-pad.
    static let parallaxLimit: Double = 20

    static func clampParallax(_ value: Double) -> Double {
        Swift.min(Swift.max(value, -parallaxLimit), parallaxLimit)
    }

    /// True if the bound device is a pen display (Cintiq / Xencelabs-class),
    /// connected or not. Resolved from a persistent registry so the calibration
    /// section stays visible — grayed out — while the display is unplugged, per
    /// the gray-out-vs-hide convention. The `VendorDeviceRegistry` fallback is
    /// what keeps Xencelabs displays (absent from `WacomDeviceRegistry`) from
    /// collapsing to false and hiding the section on disconnect.
    private var activeDeviceIsPenDisplay: Bool {
        if let pid = boundProductID {
            if let s = tabletManager.context(forKey: boundKey)?.tabletDevice?.spec { return s.isPenDisplay }
            if let s = WacomDeviceRegistry.spec(for: pid) { return s.isPenDisplay }
            if let p = VendorDeviceRegistry.profile(forProductID: pid) { return p.isPenDisplay }
        }
        return false
    }

    /// The bound tablet drawn from parts, before turning for orientation.
    /// Only Wacom models have layouts; other brands draw as a plain body.
    private var tabletFigure: TabletFigure {
        let pid = boundProductID ?? TabletFigure.fallbackProductID
        // The live device's vendor, else the saved one; a tablet saved before
        // vendors were recorded counts as Wacom.
        let vendorID = tabletManager.context(forKey: boundKey)?.vendorID
            ?? registry.knownTablets.first { $0.productID == pid }?.vendorID ?? 0x056A
        let isWacom = vendorID == 0x056A
        // Other brands' product IDs can match a Wacom model's, so only their own layouts count.
        let hasLayout = isWacom || TabletLayoutExtras.productIDs.contains(pid)
        var figure = TabletFigure(
            layoutProductID: hasLayout ? pid : nil,
            surfaceMM: tabletManager.surfaceSizeMM(for: boundKey),
            aspect: activeAspectRatio,
            isPenDisplay: activeDeviceIsPenDisplay)
        // Drawn like the Buttons pane's diagram, at low contrast.
        if hasLayout { figure.controls = TabletControlMap.figureControls(productID: pid) }
        return figure
    }

    /// True if the bound device is currently physically connected.
    private var activeDeviceIsConnected: Bool {
        guard boundKey != nil else { return false }
        return tabletManager.context(forKey: boundKey)?.isConnected == true
    }

    /// Real shape the tablet maps to in the current display mode; see
    /// `MappingDestination`.
    private var screenAreaAspect: Double? {
        MappingDestination.current(for: settings).shape
    }

    /// Largest screen-area-shaped active area, kept around its current center.
    private func fitActiveAreaToScreen() {
        guard let shape = screenAreaAspect else { return }
        let before = TabletSettings.AreaSnapshot(
            x: settings.activeAreaX, y: settings.activeAreaY,
            w: settings.activeAreaWidth, h: settings.activeAreaHeight)
        let r = TabletSettings.fittedRegion(
            tabletAspect: shape, displayAspect: orientedAspectRatio,
            centerX: before.x + before.w / 2, centerY: before.y + before.h / 2)
        guard (r.x, r.y, r.w, r.h) != (before.x, before.y, before.w, before.h) else { return }
        settings.activeAreaX = r.x; settings.activeAreaY = r.y
        settings.activeAreaWidth = r.w; settings.activeAreaHeight = r.h
        settings.recordAreaDrag(before: before)
    }

    // Deliberately a checkbox, not a switch: Finder still uses checkboxes
    // for inline options like this.
    private var proportionalMappingToggle: some View {
        Toggle("Proportional mapping", isOn: proportionalMappingBinding)
            .toggleStyle(.checkbox)
            .help("Matches the tablet's proportions to the screen's, so drawing keeps its shape.")
    }

    private var fitToScreenAreaButton: some View {
        Button("Fit to Screen Area") { fitActiveAreaToScreen() }
            .buttonStyle(.bordered)
            .appControlSize(.small)
            .disabled(screenAreaAspect == nil)
            .help("Make the active area the screen area's shape, as large as the tablet allows, so drawing keeps its shape.")
    }

    private var resetToFullAreaButton: some View {
        Button("Reset to Full Area") {
            let snap = TabletSettings.AreaSnapshot(
                x: settings.activeAreaX, y: settings.activeAreaY,
                w: settings.activeAreaWidth, h: settings.activeAreaHeight)
            settings.activeAreaX = 0; settings.activeAreaY = 0
            settings.activeAreaWidth = 1; settings.activeAreaHeight = 1
            settings.recordAreaDrag(before: snap)
        }
        .buttonStyle(.bordered)
        .appControlSize(.small)
        .help("Reset the active area to the full tablet surface (undoable).")
    }

    private var activeAspectRatio: Double {
        tabletManager.surfaceAspectRatio(for: boundKey)
    }

    /// Aspect ratio adjusted for the user's tablet orientation (90°/270° swap
    /// the canvas axes); passed through to `NormalizedAreaEditor`.
    private var orientedAspectRatio: Double {
        settings.tabletOrientation.applying(toAspectRatio: activeAspectRatio)
    }

    /// Smallest dimension (as a fraction of the surface) the user can shrink
    /// the active area to — enforced by both the `NormalizedAreaEditor` drag
    /// gestures and the size caption's clamping below.
    private static let minFraction: Double = 0.05

    /// Single rect binding over the four `activeArea*` settings, the form the
    /// shared crop editor consumes.  The editor writes the binding once on
    /// drag-end, so this doesn't cause 60 Hz `persist(...)` calls.
    private var activeAreaBinding: Binding<NormalizedRect> {
        Binding(
            get: {
                NormalizedRect(
                    x: settings.activeAreaX, y: settings.activeAreaY,
                    w: settings.activeAreaWidth, h: settings.activeAreaHeight)
            },
            set: { r in
                settings.activeAreaX = r.x
                settings.activeAreaY = r.y
                settings.activeAreaWidth = r.w
                settings.activeAreaHeight = r.h
            }
        )
    }

    var body: some View {
        let _ = BodyCounter.note("TabletArea")
        SettingsPane(
            settings: settings, tabletManager: tabletManager, registry: registry,
            instanceKey: boundKey, overrideKeys: AppOverrideBar.areaKeys,
            onResetToDefaults: resetToDefaults
        ) {
                Section {
                    TabletBezelFrame(figure: tabletFigure.oriented(settings.tabletOrientation)) {
                        NormalizedAreaEditor(
                            aspectRatio: orientedAspectRatio,
                            rect: activeAreaBinding,
                            onCommit: { oldRect in
                                settings.recordAreaDrag(before: TabletSettings.AreaSnapshot(
                                    x: oldRect.x, y: oldRect.y, w: oldRect.w, h: oldRect.h))
                            }
                        ) { areaRect, cs in
                            Canvas { ctx, _ in
                                // areaRect is the crop box's LIVE canvas-pixel
                                // rect (tracks a drag in progress), not the
                                // last-committed settings value — converting it
                                // back to a fraction here (rather than reading
                                // activeAreaBinding) is what makes the
                                // letterbox preview track the drag instead of
                                // only updating on drag-end.
                                let liveFraction = NormalizedRect(
                                    x: areaRect.minX / cs.width, y: areaRect.minY / cs.height,
                                    w: areaRect.width / cs.width, h: areaRect.height / cs.height)
                                if let crop = proportionalCropRect(insetting: liveFraction) {
                                    let cropRect = CGRect(
                                        x: crop.x * cs.width, y: crop.y * cs.height,
                                        width: crop.w * cs.width, height: crop.h * cs.height)
                                    letterboxOverlay(ctx: ctx, activeAreaRect: areaRect, liveRect: cropRect)
                                }
                                tabletBadge(ctx: ctx, areaRect: areaRect)
                            }
                            .frame(width: cs.width, height: cs.height)
                        }
                        .snapping(
                            to: screenAreaAspect,
                            label: String(localized: "Matches screen area", comment: "Badge on the tablet-area crop while its shape snaps to the mapped screen area"))
                        .speaking(
                            as: String(localized: "Tablet Area"),
                            size: .tablet(tabletManager.surfaceSizeMM(for: boundKey), orientation: settings.tabletOrientation))
                        .editMappingMenu(enabled: screenAreaAspect != nil) {
                            MappingSheetPresenter.present(
                                from: windowRef.window, settings: settings,
                                tabletAspect: orientedAspectRatio,
                                tabletCaption: deviceLabel,
                                tabletSizeMM: tabletManager.surfaceSizeMM(for: boundKey),
                                destination: MappingDestination.current(for: settings))
                        }
                    }
                    .background(WindowReader(ref: windowRef))
                    .frame(height: TabletBezelFrame<EmptyView>.height(settings.tabletOrientation))
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 12, trailing: 0))

                    sizeCaption
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 12, trailing: 0))

                    // Stacks when the labels outgrow one line, as German and French do at larger text sizes.
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            proportionalMappingToggle
                            Spacer()
                            fitToScreenAreaButton
                            resetToFullAreaButton
                        }
                        VStack(alignment: .leading) {
                            proportionalMappingToggle
                            HStack {
                                Spacer()
                                fitToScreenAreaButton
                                resetToFullAreaButton
                            }
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                } header: {
                    sectionHeading
                }

                if activeDeviceIsPenDisplay {
                    Section(heading: "Pen Display Calibration") {
                        // Calibration status + actions. Both rows in this section
                        // share a fixed leading gutter so their labels start on one
                        // column regardless of which status glyph is showing.
                        HStack(spacing: 8) {
                            Group {
                                if !activeDeviceIsConnected {
                                    Image(systemName: "display.trianglebadge.exclamationmark")
                                        .foregroundStyle(.secondary)
                                } else if activeCalibration != nil {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                } else {
                                    // "scope" rather than a plain circle, which read as a
                                    // radio button or a stray letter O next to the label.
                                    Image(systemName: "scope")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .scaledFrame(width: Self.statusGutter)
                            .accessibilityHidden(true)

                            if !activeDeviceIsConnected {
                                Text("Display not connected")
                                    .foregroundStyle(.secondary)
                            } else if let cal = activeCalibration {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Calibrated")
                                        .appFont(.body)
                                    Text(cal.calibratedAt, format: .dateTime.month(.abbreviated).day().year())
                                        .appFont(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                Text("Default Calibration")
                            }
                            Spacer()
                            Button("Calibrate…") {
                                startCalibration()
                            }
                            .buttonStyle(.bordered)
                            .disabled(!activeDeviceIsConnected || calibrationDisplayID == nil)
                            .help(calibrationDisplayID == nil && activeDeviceIsConnected
                                ? "Map the pen to its own display, or include that display in Toggle, to calibrate."
                                : "Open the calibration overlay to tap crosshair targets on your pen display.")
                            if activeCalibration != nil {
                                Button("Reset") {
                                    resetCalibration()
                                }
                                .buttonStyle(.bordered)
                            }
                        }

                        // Cursor offset — the gap between where the pen touches and
                        // where the cursor lands. Shown as a pad rather than two
                        // number fields: the arrow's position *is* the offset, so
                        // the magnitude never needs spelling out.
                        HStack(spacing: 8) {
                            Image(systemName: "cursorarrow.square")
                                .foregroundStyle(.secondary)
                                .scaledFrame(width: Self.statusGutter)
                                .accessibilityHidden(true)
                            // `.disabled` grays the controls but not plain Text
                            // labels, so dim this one to match the status row
                            // above when the display is unplugged.
                            Text("Pointer Offset")
                                .foregroundStyle(activeDeviceIsConnected ? .primary : .secondary)
                            Spacer()
                            CursorOffsetPad(
                                offsetX: settings.parallaxOffsetX,
                                offsetY: settings.parallaxOffsetY,
                                limit: Self.parallaxLimit,
                                onCommit: { toX, toY in
                                    applyParallaxChange(
                                        toX: toX, toY: toY,
                                        undoX: settings.parallaxOffsetX,
                                        undoY: settings.parallaxOffsetY,
                                        name: String(localized: "Parallax Offset", comment: "Undo action name: sub-pixel cursor fine-tune offset in the Tablet Area pane"))
                                },
                                onNudge: { dx, dy in
                                    let fromX = settings.parallaxOffsetX
                                    let fromY = settings.parallaxOffsetY
                                    applyParallaxChange(
                                        toX: Self.clampParallax(fromX + dx),
                                        toY: Self.clampParallax(fromY + dy),
                                        undoX: fromX, undoY: fromY, name: String(localized: "Parallax Offset", comment: "Undo action name: sub-pixel cursor fine-tune offset in the Tablet Area pane"))
                                })
                            // Second spacer pulls the pad in off the trailing edge,
                            // toward the middle of the window.
                            Spacer()
                            Button("Reset Offset") {
                                applyParallaxChange(
                                    toX: 0, toY: 0,
                                    undoX: settings.parallaxOffsetX, undoY: settings.parallaxOffsetY,
                                    name: String(localized: "Reset Offset"))
                            }
                            .buttonStyle(.bordered)
                            .disabled(settings.parallaxOffsetX == 0 && settings.parallaxOffsetY == 0)
                        }
                        .help("Apply a small constant offset on top of calibration for sub-pixel fine-tuning.")
                    }
                    // Whole section grays out when the display is unplugged: the
                    // status row already explains why ("Display not connected"),
                    // and nothing here — calibrating or nudging the offset — is
                    // meaningful without the panel in front of you.
                    .disabled(!activeDeviceIsConnected)
                }

                Section(heading: "Orientation") {
                    OrientationPickerView(
                        settings: settings, figure: tabletFigure, ringLampsTurn: ringLampsTurn)
                }
        }
    }

    // MARK: - Reset to Defaults

    /// Its ring has a lamp at each corner; see `TabletControlMap.ringLampsTurn`.
    private var ringLampsTurn: Bool {
        boundProductID.flatMap(WacomDeviceRegistry.spec(for:)).map(TabletControlMap.ringLampsTurn) ?? false
    }

    /// Restores this pane's settings to their shipped defaults: full-surface
    /// active area, proportional mapping (off for a pen display, as on its
    /// first connection), no parallax offset, landscape orientation. The last
    /// two are shared by every profile, so a reset made in one leaves them.
    /// Calibration has its own reset control above.
    private typealias AreaState = (
        x: Double, y: Double, w: Double, h: Double, proportional: Bool,
        parallaxX: Double, parallaxY: Double
    )

    private func resetToDefaults() {
        let old: AreaState = (
            settings.activeAreaX, settings.activeAreaY,
            settings.activeAreaWidth, settings.activeAreaHeight,
            settings.proportionalMapping,
            settings.parallaxOffsetX, settings.parallaxOffsetY
        )
        let sharesTablet = settings.activeProfile != nil
        let defaults: AreaState = (
            0, 0, 1, 1, !activeDeviceIsPenDisplay, sharesTablet ? old.parallaxX : 0, sharesTablet ? old.parallaxY : 0)
        settings.undoManager?.beginUndoGrouping()
        if !sharesTablet {
            // Turned as the picker turns it, so the assignments move back too.
            settings.turn(to: .landscape, undoName: String(localized: "Reset to Defaults", comment: "Undo action name: restoring a pane's controls to their defaults")) { [tabletFigure, ringLampsTurn] old, new in
                tabletFigure.turnCarry(from: old, to: new, ringLampsTurn: ringLampsTurn)
            }
        }
        applyAreaState(defaults, undoTo: old)
        settings.undoManager?.endUndoGrouping()
    }

    /// Self-recursive so "Reset to Defaults" also redoes: each invocation
    /// applies one state and registers the swap as the next undo (which,
    /// from the redo stack, replays as the next redo) — see
    /// `TabletSettings.recordAreaDrag` for the same pattern.
    private func applyAreaState(_ new: AreaState, undoTo old: AreaState) {
        settings.undoManager?.beginUndoGrouping()
        (settings.activeAreaX, settings.activeAreaY,
         settings.activeAreaWidth, settings.activeAreaHeight,
         settings.proportionalMapping,
         settings.parallaxOffsetX, settings.parallaxOffsetY) = new
        settings.record(String(localized: "Reset to Defaults", comment: "Undo action name: restoring a pane's controls to their defaults")) {
            self.applyAreaState(old, undoTo: new)
        }
        settings.undoManager?.endUndoGrouping()
    }

    /// Moves both offset axes as one undoable step. Self-recursive so the change
    /// also redoes. Both axes go together because a drag changes them together —
    /// recording them separately would take two undos to put back one gesture.
    private func applyParallaxChange(
        toX: Double, toY: Double, undoX: Double, undoY: Double, name: String
    ) {
        guard toX != undoX || toY != undoY else { return }
        settings.parallaxOffsetX = toX
        settings.parallaxOffsetY = toY
        settings.record(name, returning: false) {
            self.applyParallaxChange(
                toX: undoX, toY: undoY, undoX: toX, undoY: toY, name: name)
        }
    }

    // MARK: - Device identity

    private var deviceLabel: DeviceRegistry.Caption {
        registry.caption(forProductID: boundProductID, tabletManager: tabletManager)
    }

    // MARK: - Section heading

    private var sectionHeading: some View {
        PaneSectionHeader("Active Area") {
            DeviceNameLabel(tabletManager: tabletManager, registry: registry, instanceKey: boundKey)
        }
    }

    // MARK: - Calibration

    /// The active calibration entry for the current orientation and display, if any.
    private var activeCalibration: CalibrationEntry? {
        let uuid = resolveCurrentDisplayUUID()
        return settings.calibration(for: settings.tabletOrientation, displayUUID: uuid)
    }

    /// The pen display this tablet draws on, when the mapping can reach it:
    /// mapped to it alone or included in Toggle. All Displays and Span are
    /// excluded because calibration applies per display.
    private var calibrationDisplayID: CGDirectDisplayID? {
        guard let pid = boundProductID, let id = TabletManager.penDisplayID(forProductID: pid, settings: settings) else { return nil }
        switch settings.targetDisplayIndex {
        case TabletSettings.displayModeAll, TabletSettings.displayModeSpan:
            return nil
        case TabletSettings.displayModeToggle:
            let rotation = settings.toggleDisplayIDSet
            return rotation.isEmpty || rotation.contains(id) ? id : nil
        default:
            return mappedDisplayID == id ? id : nil
        }
    }

    /// The single display the mapping targets, resolved as DisplayMapper does.
    private var mappedDisplayID: CGDirectDisplayID {
        DisplayMapper.specificDisplay(
            index: settings.targetDisplayIndex, uuid: settings.targetDisplayUUID,
            in: DisplayMapper.activeDisplayIDs())
    }

    /// Persistent UUID of the display calibration applies to, or "" when none.
    private func resolveCurrentDisplayUUID() -> String {
        calibrationDisplayID.map(CalibrationKey.uuidString(for:)) ?? ""
    }

    /// Insets `rect` (the active area, in the same [0,1] fraction space as
    /// `activeAreaBinding`) by `proportionalMapping`'s aspect-ratio
    /// letterbox — i.e. the region that actually receives pen input once
    /// the letterbox is applied. `nil` when proportional mapping is off or
    /// the display aspect ratio can't be resolved (no letterbox drawn —
    /// the full active area is live).
    ///
    /// Takes `rect` as a parameter, rather than reading
    /// `activeAreaBinding.wrappedValue` directly, so the caller can pass
    /// `NormalizedAreaEditor`'s live drag-in-progress rect and have the
    /// letterbox preview track the crop box while it's being dragged,
    /// instead of only updating once the drag commits.
    private func proportionalCropRect(insetting rect: NormalizedRect) -> NormalizedRect? {
        // The screen area's shape, not the whole display's: the mapping crops
        // against the region, so a cropped screen changes the bands.
        guard settings.proportionalMapping, let displayAspect = screenAreaAspect else {
            return nil
        }
        // Work in the same oriented, unit-free space DisplayMapper/
        // CalibrationSession use: effMaxX/effMaxY of 1.0 each, since the
        // rect here is already fractional (0-1) rather than raw device
        // units — the crop math is unit-free by design (see
        // DisplayMapper.proportionalCrop's doc comment).
        let surfaceAspect = orientedAspectRatio
        let (x, y, w, h) = DisplayMapper.proportionalCrop(
            areaX: rect.x, areaY: rect.y, areaW: rect.w, areaH: rect.h,
            effMaxX: 1.0, effMaxY: 1.0,
            surfaceAspect: surfaceAspect, displayAspect: displayAspect)
        return NormalizedRect(x: x, y: y, w: w, h: h)
    }

    @State private var calibrationWindow: CalibrationOverlayWindow?
    @State private var windowRef = WindowRef()

    /// Launch the calibration overlay on the target display.
    private func startCalibration() {
        // One session at a time: a second click brings the running one forward.
        if let running = calibrationWindow, running.isVisible {
            running.makeKeyAndOrderFront(nil)
            return
        }
        guard let displayID = calibrationDisplayID else { return }
        let displayUUID = CalibrationKey.uuidString(for: displayID)
        guard !displayUUID.isEmpty else { return }

        // Fit against the configured screen area so calibration agrees with
        // mapToScreen. Toggle ignores the area, as DisplayMapper does.
        let bounds = CGDisplayBounds(displayID)
        let calibrationBounds = settings.targetDisplayIndex == TabletSettings.displayModeToggle
            ? bounds : DisplayMapper.applyDisplayRegion(bounds, snapshot: settings.makeInjectionSnapshot())

        let session = CalibrationSession(
            settings: settings,
            tabletManager: tabletManager,
            displayUUID: displayUUID,
            displayBounds: calibrationBounds,
            orientation: settings.tabletOrientation)

        let window = CalibrationOverlayWindow(session: session)
        calibrationWindow = window
        window.beginCalibration()
    }

    /// Clear calibration data for the current orientation and display.
    private func resetCalibration() {
        let uuid = resolveCurrentDisplayUUID()
        let key = CalibrationKey(orientation: settings.tabletOrientation.rawValue, displayUUID: uuid)
        let oldJSON = settings.calibrationJSON
        var entries = settings.calibrationEntries
        entries.removeAll { $0.key == key }
        settings.calibrationEntries = entries
        let newJSON = settings.calibrationJSON
        settings.recordToggle(String(localized: "Reset Calibration", comment: "Undo action name: clearing calibration data in the Tablet Area pane"), from: oldJSON, to: newJSON, returning: false) {
            settings.calibrationJSON = $0
        }
        tabletManager.activeContext?.injector.invalidateCalibrationCache()
    }

    /// Binding that registers undo when proportional mapping is toggled.
    private var proportionalMappingBinding: Binding<Bool> {
        Binding(
            get: { settings.proportionalMapping },
            set: { newValue in
                let oldValue = settings.proportionalMapping
                settings.proportionalMapping = newValue
                settings.recordToggle(String(localized: "Proportional Mapping", comment: "Undo action name: proportional-vs-full-area mapping toggle in the Tablet Area pane"), from: oldValue, to: newValue) {
                    settings.proportionalMapping = $0
                }
            }
        )
    }

    // MARK: - Size caption

    /// The active area's size in the Mac's measurement system, each number
    /// editable in place, then whether its shape matches the screen area's
    /// (Mac screens rarely have a familiar ratio), else its familiar ratio.
    private var sizeCaption: some View {
        let lengths = AreaLengths(surfaceMM: tabletManager.surfaceSizeMM(for: boundKey)
            .map { settings.tabletOrientation.swapsAxes ? CGSize(width: $0.height, height: $0.width) : $0 })
        let aspect = orientedAspectRatio * settings.activeAreaWidth / settings.activeAreaHeight
        let matchesScreen = screenAreaAspect.map { abs(aspect / $0 - 1) < 0.01 } ?? false
        let shape = matchesScreen ? nil : AreaLengths.shapeName(aspect: aspect)
        return HStack(spacing: 4) {
            Text("Active area").foregroundStyle(.secondary)
            lengthField(horizontal: true, lengths)
            Text(verbatim: "×").foregroundStyle(.secondary).accessibilityHidden(true)
            lengthField(horizontal: false, lengths)
            Text(lengths.symbol).foregroundStyle(.secondary).accessibilityHidden(true)
            if matchesScreen {
                Text(verbatim: "·").foregroundStyle(.secondary).accessibilityHidden(true)
                Label {
                    Text(String(localized: "Matches screen area", comment: "Badge on the tablet-area crop while its shape snaps to the mapped screen area"))
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.windowAccent(controlActiveState))
                }
                .foregroundStyle(.secondary)
            } else if let shape {
                Text(verbatim: "·").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(verbatim: shape).foregroundStyle(.secondary)
                    .help("The active area's shape")
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func lengthField(horizontal: Bool, _ lengths: AreaLengths) -> some View {
        let fraction = horizontal ? settings.activeAreaWidth : settings.activeAreaHeight
        return InlineNumberField(
            shown: lengths.shown(fraction, horizontal: horizontal),
            label: horizontal ? String(localized: "Width") : String(localized: "Height"),
            spokenValue: lengths.spoken(fraction, horizontal: horizontal),
            help: horizontal
                ? String(localized: "Click to type a width", comment: "Tooltip on the Tablet Area pane's width")
                : String(localized: "Click to type a height", comment: "Tooltip on the Tablet Area pane's height"),
            identifier: horizontal ? "inlineEdit.areaWidth" : "inlineEdit.areaHeight"
        ) { typed in
            guard let typedFraction = lengths.fraction(fromTyped: typed, horizontal: horizontal) else { return }
            setSize(typedFraction, horizontal: horizontal)
        }
    }

    /// Sets one dimension, keeping the area's near edge unless the new size
    /// would run off the surface, and makes it undoable like a drag.
    private func setSize(_ fraction: Double, horizontal: Bool) {
        let size = Swift.min(Swift.max(fraction, Self.minFraction), 1)
        let before = TabletSettings.AreaSnapshot(
            x: settings.activeAreaX, y: settings.activeAreaY,
            w: settings.activeAreaWidth, h: settings.activeAreaHeight)
        if horizontal {
            guard abs(size - before.w) > 1e-6 else { return }
            settings.activeAreaWidth = size
            settings.activeAreaX = Swift.min(before.x, 1 - size)
        } else {
            guard abs(size - before.h) > 1e-6 else { return }
            settings.activeAreaHeight = size
            settings.activeAreaY = Swift.min(before.y, 1 - size)
        }
        settings.recordAreaDrag(before: before)
    }

    // MARK: - Badge

    /// Draws a dark translucent badge with the tablet nickname and model name
    /// centered inside `areaRect`, matching the display-pane caption style.
    private func tabletBadge(ctx: GraphicsContext, areaRect: CGRect) {
        let label = deviceLabel

        let line1Resolved = ctx.resolve(
            Text(label.primary).font(Font.appFont(.badgeTitle, scale: textScale)).bold().foregroundColor(.white))
        let line2Resolved = label.secondary.map {
            ctx.resolve(Text($0).font(Font.appFont(.badgeSubtitle, scale: textScale)).foregroundColor(.white))
        }

        let hPad: CGFloat = 6
        let vPad: CGFloat = 4
        let gap:  CGFloat = 4
        let maxTextW = areaRect.width - hPad * 2 - 4

        guard maxTextW > 16 else { return }

        let measureBound = CGSize(width: maxTextW, height: 40)
        let s1 = line1Resolved.measure(in: measureBound)
        let s2 = line2Resolved?.measure(in: measureBound) ?? .zero

        // Vanish if area is too narrow; avoids text wrapping/measurement changes
        guard areaRect.width >= 140 else { return }

        let maxTextWidth = max(s1.width, s2.width)
        let twoLines = line2Resolved != nil
        let textH    = twoLines ? s1.height + gap + s2.height : s1.height

        let badgeW   = min(maxTextWidth + hPad * 2, areaRect.width - 4)
        let badgeH   = textH + vPad * 2

        let badgeX   = areaRect.midX - badgeW / 2
        let badgeY   = areaRect.midY - badgeH / 2

        let badgeRect = CGRect(x: badgeX, y: badgeY, width: badgeW, height: badgeH)
        let badgePath = Path(roundedRect: badgeRect, cornerRadius: 3, style: .continuous)
        let clipPath  = Path(areaRect.insetBy(dx: 2, dy: 2))

        ctx.drawLayer { layer in
            layer.clip(to: clipPath)
            layer.fill(badgePath, with: .color(.black.opacity(0.42)))

            // Drawn in the rects they were measured in: drawn at a point, a
            // name too wide for the area stayed on one line and ran past
            // the badge, which was sized for it wrapped.
            func lineRect(_ size: CGSize, centerY: CGFloat) -> CGRect {
                let w = size.width.rounded(.up) + 1
                return CGRect(x: areaRect.midX - w / 2, y: centerY - size.height / 2, width: w, height: size.height)
            }
            if twoLines, let r2 = line2Resolved {
                let top = areaRect.midY - textH / 2
                let y1 = top + s1.height / 2
                let y2 = top + s1.height + gap + s2.height / 2
                layer.draw(line1Resolved, in: lineRect(s1, centerY: y1))
                layer.draw(r2, in: lineRect(s2, centerY: y2))
            } else {
                layer.draw(line1Resolved, in: lineRect(s1, centerY: areaRect.midY))
            }
        }
    }

    // MARK: - Proportional-mapping letterbox preview

    /// Dims the strip(s) of the active area that `proportionalMapping`
    /// excludes from live pen input — the region between `activeAreaRect`
    /// (the user's configured crop) and `liveRect` (that crop further inset
    /// to match the target display's aspect ratio, per
    /// `DisplayMapper.proportionalCrop`). Mirrors the exterior-dimming
    /// technique `NormalizedAreaEditor.cropOverlay` already uses for the
    /// area outside the active-area rect (even-odd fill), one layer deeper.
    private func letterboxOverlay(ctx: GraphicsContext, activeAreaRect: CGRect, liveRect: CGRect) {
        guard liveRect != activeAreaRect else { return }
        var region = Path(activeAreaRect)
        region.addRect(liveRect)
        ctx.fill(region, with: .color(.black.opacity(0.25)), style: FillStyle(eoFill: true))
    }

}

// MARK: - Cursor offset pad

/// Square pad showing where the cursor lands relative to the pen tip.
///
/// The crosshair is the pen's contact point; the arrow is the cursor. Drag the
/// arrow away from the crosshair to offset one from the other.
///
/// `limit` maps onto the pad's usable half-extent, so the edge is always the
/// maximum offset. At the shipped ±20 pt limit that works out to exactly one
/// point of travel per point of offset, making the pad a literal 1:1 preview of
/// the screen gap; a different limit would still fill the pad, just not at 1:1.
/// No number is drawn — exact values stay reachable through the tooltip and the
/// accessibility value.
private struct CursorOffsetPad: View {
    let offsetX: Double
    let offsetY: Double
    let limit: Double
    /// Called once when a drag ends, with the final value. Matching the area
    /// editor above, the drag itself only moves local state — writing `settings`
    /// per frame would mean 60 Hz `persist(...)` calls and snapshot rebuilds, and
    /// there's nothing to preview live since the pen isn't in proximity while
    /// the mouse is dragging here.
    var onCommit: (Double, Double) -> Void
    /// Arrow-key nudge, in points. Records its own undo step per press.
    var onNudge: (Double, Double) -> Void

    private static let side: CGFloat = 60
    private static let crosshair: CGFloat = 18
    /// Half-extent the arrow may travel from center. Stated outright rather than
    /// derived from a glyph size: `cursorarrow` measures 12×17 here, so the worst
    /// case is vertical at 20 + 17/2 = 28.5 against the 30 pt half-width.
    ///
    /// The glyph is centered on the offset point rather than hung from its tip —
    /// an arrow's ink sits down-right of its tip, so tip-anchoring made the reach
    /// look twice as far right/down as left/up even though the values matched.
    private static let travel: CGFloat = 20

    /// In-flight drag position. Non-nil only between gesture start and end; the
    /// committed `offsetX`/`offsetY` drive the arrow the rest of the time.
    @State private var dragging: (x: Double, y: Double)?
    @FocusState private var focused: Bool

    private var shownX: Double { dragging?.x ?? offsetX }
    private var shownY: Double { dragging?.y ?? offsetY }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.06))

            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    focused ? Color.accentColor.opacity(0.55)
                            : Color.secondary.opacity(0.35),
                    lineWidth: focused ? 1.5 : 1
                )

            CrosshairShape()
                .stroke(Color.secondary.opacity(0.50), lineWidth: 1)
                .frame(width: Self.crosshair, height: Self.crosshair)

            ZStack {
                Image(systemName: "cursorarrow")
                    .appFont(size: 14, weight: .medium)
                    .foregroundStyle(Color.white.opacity(0.95))
                    .offset(x: padPosition(shownX), y: padPosition(shownY))

                Image(systemName: "cursorarrow")
                    .appFont(size: 14, weight: .medium)
                    .foregroundStyle(Color.primary.opacity(0.78))
                    .offset(x: padPosition(shownX), y: padPosition(shownY))
            }
        }

        .frame(width: Self.side, height: Self.side)
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    dragging = (offsetValue(from: value.location.x),
                                offsetValue(from: value.location.y))
                }
                .onEnded { _ in
                    if let final = dragging { onCommit(final.x, final.y) }
                    dragging = nil
                }
        )
        .focusable()
        .focused($focused)
        .modifier(SuppressSystemFocusRing())
        .onMoveCommand { direction in
            switch direction {
            case .left:  onNudge(-1, 0)
            case .right: onNudge(1, 0)
            case .up:    onNudge(0, -1)
            case .down:  onNudge(0, 1)
            @unknown default: break
            }
        }
        .help(Text("Drag the arrow to set where the cursor appears relative to the pen tip.")
            + Text(verbatim: " ") + Text(readout))
        .accessibilityElement()
        .accessibilityLabel(Text("Pointer Offset"))
        .accessibilityValue(Text(readout))
        // The pad is two-dimensional, so one adjustable action can't cover it.
        .accessibilityAction(named: Text("Move Left", comment: "VoiceOver action on the Pointer Offset pad")) { onNudge(-1, 0) }
        .accessibilityAction(named: Text("Move Right", comment: "VoiceOver action on the Pointer Offset pad")) { onNudge(1, 0) }
        .accessibilityAction(named: Text("Move Up", comment: "VoiceOver action on the Pointer Offset pad")) { onNudge(0, -1) }
        .accessibilityAction(named: Text("Move Down", comment: "VoiceOver action on the Pointer Offset pad")) { onNudge(0, 1) }
    }

    /// Offset value → the arrow tip's position within the pad, in points from center.
    private func padPosition(_ value: Double) -> CGFloat {
        CGFloat(value / limit) * Self.travel
    }

    /// A point in pad coordinates → the offset value it represents.
    private func offsetValue(from coordinate: CGFloat) -> Double {
        let fromCenter = coordinate - Self.side / 2
        return clamp(Double(fromCenter / Self.travel) * limit)
    }

    private func clamp(_ value: Double) -> Double {
        Swift.min(Swift.max(value, -limit), limit)
    }

    /// Exact values for the tooltip and VoiceOver — the pad itself stays wordless.
    private var readout: LocalizedStringKey {
        "Horizontal \(formatted(offsetX)), vertical \(formatted(offsetY))"
    }

    private func formatted(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1))) + " pt"
    }
}

/// Drops the system focus ring, which draws a heavy full-strength outline around
/// the whole control and reads as an error state at rest. The pad tints its own
/// border instead. Same trade the crop editor makes in `KeyboardNudgeModifier`;
/// `.focusEffectDisabled()` is macOS 14+, so on 13 the system ring still shows.
private struct SuppressSystemFocusRing: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.focusEffectDisabled()
        } else {
            content
        }
    }
}
