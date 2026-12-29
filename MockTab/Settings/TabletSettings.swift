// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab Authors
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Carbon
import Foundation
import OSLog
import SwiftUI
import TabletKit

let settingsLogger = Logger(subsystem: "com.cyzor.mocktab", category: "settings")

/// All user-configurable settings, persisted via UserDefaults with a per-device
/// key prefix so each tablet remembers its own configuration independently.
///
/// ── Inheritance model ──────────────────────────────────────────────────────
/// A read walks the layers below, most specific first; the first layer that
/// stores the key wins. A write goes to the most specific layer in use
/// (`Arrangement.writeLayer`). The full order is `Arrangement.chain`.
///
///     1. Profile's app override   device-0x357.preset-<id>.appOverride-<app>.
///     2. Tablet's app override    device-0x357.appOverride-<app>.
///     3. Profile                  device-0x357.preset-<id>.
///     4. Tablet                   device-0x357.
///
/// App overrides apply while their app is frontmost; profiles are selected
/// manually.
///
/// Pen settings add "tool-<pen>." inside each layer, and a pen's own value
/// comes before the layer's general one (`SettingsRules.penLayers`). Only the
/// hidden app-wide keys fall back to a bare key.
///
/// Activating/deactivating any overlay republishes all @Published properties
/// so SwiftUI views re-render against the effective composed value.
///
/// This file holds every stored property (Swift extensions can't) plus init,
/// per-device loading, and undo/redo. The sibling `TabletSettings+*.swift`
/// extensions hold profile handling (+Profiles), per-app overrides
/// (+AppOverrides), turning the tablet (+Turn), what announces changes
/// (+Changes), and the UserDefaults layer (+Persistence). Everything runs on
/// the main actor.
@MainActor
final class TabletSettings: ObservableObject {

    // MARK: - Per-device backing store

    /// Current UserDefaults key prefix, e.g. `"device-0x357."`.
    /// Changed by `loadForDevice(_:)` when a tablet connects.
    private(set) var devicePrefix = "device-default."

    /// Suppresses UserDefaults writes during `loadForDevice()` / `activate()`.
    var isLoading = false

    /// Set when the last load of a composite JSON blob (profiles, app
    /// overrides, pressure curve, touch ring slots) found data but couldn't
    /// parse it — e.g. this is an older build than whatever wrote it. The
    /// corresponding save function then refuses to overwrite that key, so an
    /// old build can't clobber settings format it doesn't understand.
    /// Cleared as soon as that blob is next saved successfully.
    var profileListLoadFailed = false
    var appOverridesLoadFailed = false
    var pressureCurveLoadFailed = false
    var touchRingSlotsLoadFailed = false
    /// Separate from `touchRingSlotsLoadFailed` so an unreadable
    /// `rotariesJSON` doesn't block saving slots.
    var rotariesLoadFailed = false
    var calibrationLoadFailed = false

    /// Undo manager for this device's settings. Owned by the device, not by
    /// whichever window happens to be open for it — multiple windows for the
    /// same device (e.g. Cmd-N "New Window") share this one instance rather
    /// than each claiming their own, which used to silently clobber the
    /// previous window's `settings.undoManager` reference and left its Edit
    /// menu showing stale, orphaned undo entries. Companion devices (the
    /// Xencelabs Quick Keys puck) explicitly adopt their owner's manager so
    /// the two share one undo timeline within the same window — hence this
    /// stays settable rather than a `let`; see `shareUndo(with:)`.
    private(set) var undoManager: UndoManager? = UndoManager()

    /// The device whose undo manager this companion shares.
    private weak var undoOwner: TabletSettings?

    /// Joins `owner`'s undo timeline, for a companion shown in its window.
    func shareUndo(with owner: TabletSettings) {
        undoManager = owner.undoManager
        undoOwner = owner
    }

    /// What the edit being made has added to a profile, app override, or pen
    /// that held no such value, by full key. Its undo step takes this along
    /// and removes them again, so the settings follow the layers below.
    private var addedByEdit: Set<String> = []
    /// Counts edits: the writes up to an undo step belong to one edit.
    private var editNumber = 0
    private var editIsRecorded = false
    /// Values changed with no undo step, as by the tablet's own buttons, with
    /// the number of the edit under way at the time.
    private var changedWithoutUndo: [String: Int] = [:]
    private var isChangeWithoutUndo = false
    /// What the undo now running has written, and the part of it that a
    /// profile, app override, or pen didn't hold just before, by full key.
    private var writtenByUndo: Set<String> = []
    private var addedByUndo: Set<String> = []

    let ud = UserDefaults.standard
    /// Decides which layer a setting reads from and where an edit goes.
    let store = SettingsStore.standard

    // MARK: - Per-tool settings

    /// The tool settings currently active on this device.
    /// Starts as the last tool seen, or the device default before any;
    /// swapped by TabletManager on tool-enter.
    @Published var activeTool: ToolSettings = ToolSettings(prefix: "device-default.") {
        didSet {
            // Tool swaps can happen while any app is frontmost, so the layers
            // follow the effective override, not the chip-bar selection.
            configureToolLayers(activeTool)
            activeTool.reload()
        }
    }

    /// Cache of per-serial ToolSettings instances for this device.
    var toolCache: [String: ToolSettings] = [:]

    /// Returns (creating if needed) the ToolSettings for the given KnownTool.id.
    /// The device-default (id "stylus"/"eraser"/"mouse") shares the devicePrefix namespace so
    /// that existing stored values are read without migration.
    func toolSettings(forID id: String, isMouse: Bool = false) -> ToolSettings {
        if let cached = toolCache[id] { return cached }
        let ts: ToolSettings
        if id == "stylus" || id == "eraser" || id == "mouse" {
            // Device-default tool: reads/writes to the same devicePrefix as TabletSettings.
            ts = ToolSettings(prefix: devicePrefix, isMouse: isMouse, toolID: id)
        } else {
            // Per-serial tool: reads from its own namespace, falls back to device defaults.
            ts = ToolSettings(
                prefix: "\(devicePrefix)tool-\(id).",
                fallbackPrefix: devicePrefix,
                isMouse: isMouse,
                toolID: id)
        }
        configureToolLayers(ts)
        ts.reload()
        toolCache[id] = ts
        return ts
    }

    /// Whether any of `pens`, by tool ID, reads another movement mode than the
    /// pen in use, in the profile and app in effect.
    func pensDifferInMovement(_ pens: [String]) -> Bool {
        let key = SettingKey.relativeCursorMovement, current = activeTool.relativeCursorMovement
        let layers = arrangement(override: effectiveOverride, profile: activeProfile)
        return pens.contains { id in
            let pen = ["stylus", "eraser"].contains(id) ? nil : id
            let stored = store.rules.penLayers(for: key.name, in: layers, pen: pen).first { ud.object(forKey: $0 + key.name) != nil }
            return (stored.map { ud.bool(forKey: $0 + key.name) } ?? key.defaultBool) != current
        }
    }

    // The tool seen last on this tablet. The panes open on its own settings,
    // since editing the tablet-wide ones it overrides would change nothing.
    private var lastToolIDKey: String { devicePrefix + "_lastToolID" }
    private var lastToolCodeKey: String { devicePrefix + "_lastToolCode" }

    /// Tool code of the tool seen last, or 0.
    var lastToolCode: UInt16 { UInt16(truncatingIfNeeded: ud.integer(forKey: lastToolCodeKey)) }

    /// Records the tool whose settings a tool enter made active.
    func noteLastTool(id: String, toolCode: UInt16) {
        if ud.string(forKey: lastToolIDKey) != id { ud.set(id, forKey: lastToolIDKey) }
        if lastToolCode != toolCode { ud.set(Int(toolCode), forKey: lastToolCodeKey) }
    }

    /// Gives a pen this tablet hasn't seen the last pen's `oncePerTablet`
    /// settings, in every profile and app, so a setting made for the hand
    /// needn't be found again. A pen that holds any keeps its own. `known` is
    /// the tablet's tools without the new one.
    func startLikeLastPen(_ id: String, known: [(id: String, isMouse: Bool)]) {
        let last = ud.string(forKey: lastToolIDKey)
        let pens = known.filter { !$0.isMouse }.map(\.id)
        // The last tool, unless it's a mouse; then the pen added last.
        guard let donor = pens.contains(where: { $0 == last }) ? last : pens.last, donor != id else { return }
        let names = Set(SettingKey.oncePerTablet.map(\.name))
        let own = "tool-\(id).", from = "tool-\(donor)."
        var copies: [String: Any] = [:]
        for (key, value) in storedValues(withPrefix: devicePrefix) {
            guard let dot = key.lastIndex(of: "."), names.contains(String(key[key.index(after: dot)...])) else { continue }
            let layer = key[...dot]
            if layer.hasSuffix("." + own) { return }
            if layer.hasSuffix("." + from) { copies[layer.dropLast(from.count) + own + key[key.index(after: dot)...]] = value }
        }
        for (key, value) in copies { ud.set(value, forKey: key) }
        toolCache[id]?.reload()
    }

    /// The last tool's settings, or the tablet-wide set before any tool is seen.
    private func lastUsedTool() -> ToolSettings {
        guard let id = ud.string(forKey: lastToolIDKey), !id.isEmpty else {
            return ToolSettings(prefix: devicePrefix)
        }
        let isMouse = ToolCatalog.spec(forToolCode: lastToolCode)?.toolType == .mouse
        return toolSettings(forID: id, isMouse: isMouse)
    }

    // MARK: - Active area (fractions of the full digitizer surface, 0.0..1.0)

    @Published var activeAreaX: Double = 0.0 { didSet { persist("activeAreaX", activeAreaX) } }
    @Published var activeAreaY: Double = 0.0 { didSet { persist("activeAreaY", activeAreaY) } }
    @Published var activeAreaWidth: Double = 1.0 {
        didSet { persist("activeAreaWidth", activeAreaWidth) }
    }
    @Published var activeAreaHeight: Double = 1.0 {
        didSet { persist("activeAreaHeight", activeAreaHeight) }
    }

    /// When true, the active area is cropped to match the target display's aspect ratio
    /// so the pen moves without distortion.  Enabled by default.
    @Published var proportionalMapping: Bool = true {
        didSet { persist("proportionalMapping", proportionalMapping) }
    }

    // MARK: - Pen display parallax offset (points)

    /// Horizontal cursor offset to compensate for parallax on pen displays (Cintiq-class).
    /// Positive values shift the cursor rightward relative to the pen tip.
    @Published var parallaxOffsetX: Double = 0.0 {
        didSet { persist("parallaxOffsetX", parallaxOffsetX) }
    }
    /// Vertical cursor offset to compensate for parallax on pen displays (Cintiq-class).
    /// Positive values shift the cursor downward relative to the pen tip.
    @Published var parallaxOffsetY: Double = 0.0 {
        didSet { persist("parallaxOffsetY", parallaxOffsetY) }
    }

    /// JSON-encoded `[CalibrationEntry]` for multi-point parallax calibration.
    /// Keyed by (orientation, displayID); empty string = no calibration.
    @Published var calibrationJSON: String = "" {
        didSet { persist("calibrationJSON", calibrationJSON) }
    }

    /// Decoded calibration entries from `calibrationJSON`.
    var calibrationEntries: [CalibrationEntry] {
        get {
            guard !calibrationJSON.isEmpty,
                  let data = calibrationJSON.data(using: .utf8) else {
                calibrationLoadFailed = false
                return []
            }
            guard let entries = try? JSONDecoder().decode([CalibrationEntry].self, from: data)
            else {
                // Data exists but this build can't parse it — likely a newer
                // version's format. Don't let a later save clobber it.
                calibrationLoadFailed = true
                settingsLogger.error("calibrationJSON exists but failed to decode; blocking overwrite")
                return []
            }
            calibrationLoadFailed = false
            return entries
        }
        set {
            guard !calibrationLoadFailed else {
                settingsLogger.error("Refusing to save calibration entries: last load couldn't parse existing data")
                return
            }
            if newValue.isEmpty {
                calibrationJSON = ""
            } else if let data = try? JSONEncoder().encode(newValue),
                      let str = String(data: data, encoding: .utf8) {
                calibrationJSON = str
            }
        }
    }

    /// Look up the calibration entry for a specific orientation and display UUID.
    func calibration(for orientation: TabletOrientation, displayUUID: String) -> CalibrationEntry? {
        guard !displayUUID.isEmpty else { return nil }
        return calibrationEntries.first { $0.key.orientation == orientation.rawValue && $0.key.displayUUID == displayUUID }
    }

    /// Physical tablet orientation — clockwise rotation from the default landscape position.
    @Published var tabletOrientation: TabletOrientation = .landscape {
        didSet { persist("tabletOrientation", tabletOrientation.rawValue) }
    }

    // MARK: - Display mapping

    /// Sentinel value for targetDisplayIndex: tablet area spans all displays.
    nonisolated static let displayModeAll = -1
    /// Sentinel value for targetDisplayIndex: tablet cycles through selected displays.
    nonisolated static let displayModeToggle = -2
    /// Sentinel value for targetDisplayIndex: tablet spans the union of selected displays.
    nonisolated static let displayModeSpan = -3

    /// 0 = primary display, 1..N = specific display (1-indexed CGGetActiveDisplayList order).
    /// -1 = all displays (span union rect), -2 = toggle rotation, -3 = span selected displays
    /// (union rect over `toggleDisplayIDs`).
    @Published var targetDisplayIndex: Int = 0 {
        didSet {
            guard !applyingTemporarySpan else { return }
            // Any other change, from the Displays pane or a profile switch,
            // replaces the mode a temporary span would have restored.
            spanRestoreIndex = nil
            persist("targetDisplayIndex", targetDisplayIndex)
        }
    }

    /// The mode a Span Displays press restores, while its span is active.
    /// Never persisted, so a relaunch comes back in the normal mode.
    private(set) var spanRestoreIndex: Int?
    private var applyingTemporarySpan = false

    /// Spans the selected displays, or restores the mode in effect before.
    func toggleTemporarySpan() {
        applyingTemporarySpan = true
        defer { applyingTemporarySpan = false }
        if let saved = spanRestoreIndex {
            spanRestoreIndex = nil
            targetDisplayIndex = saved
        } else {
            spanRestoreIndex = targetDisplayIndex
            targetDisplayIndex = Self.displayModeSpan
        }
    }

    /// Which display a positive `targetDisplayIndex` means, by stable UUID.
    /// The index is a display-list position that shifts when the main display
    /// changes; the UUID doesn't. Empty means not yet recorded.
    @Published var targetDisplayUUID: String = "" {
        didSet { persist("targetDisplayUUID", targetDisplayUUID) }
    }

    // MARK: - Display region (fractions of the target display's bounds, 0.0..1.0)

    /// Where on the target display the tablet's active area is mapped. Defaults to
    /// (0, 0, 1, 1) — the whole display, matching every build before this existed.
    /// Lets the full tablet surface map onto part of a display (e.g. the left portion
    /// of an ultrawide) instead of losing tablet surface to `proportionalMapping`'s
    /// crop when the tablet and display aspect ratios don't match. Only applied when
    /// `targetDisplayIndex` selects a single specific display — ignored for the "All
    /// Displays" and "Toggle" modes (see `DisplayMapper.resolveDisplayBoundsAndID`).
    @Published var displayRegionX: Double = 0.0 { didSet { persist("displayRegionX", displayRegionX) } }
    @Published var displayRegionY: Double = 0.0 { didSet { persist("displayRegionY", displayRegionY) } }
    @Published var displayRegionWidth: Double = 1.0 {
        didSet { persist("displayRegionWidth", displayRegionWidth) }
    }
    @Published var displayRegionHeight: Double = 1.0 {
        didSet { persist("displayRegionHeight", displayRegionHeight) }
    }

    /// Panel backlight brightness (0–100) for pen displays with on-device
    /// control (Xencelabs). -1 = never set here; nothing is sent to the
    /// hardware so the panel keeps its own stored value. Persisted straight
    /// into the device namespace — this is hardware state shared with the
    /// panel's bezel buttons, not a per-profile preference.
    @Published var displayBrightness: Int = -1 {
        didSet {
            guard !isLoading else { return }
            ud.set(displayBrightness, forKey: devicePrefix + "displayBrightness")
        }
    }

    /// Panel contrast (0–100) for pen displays with host-controllable panel
    /// controls (Xencelabs). -1 = never set here; nothing is sent so the panel
    /// keeps its own stored value. Hardware state shared with the bezel buttons,
    /// like `displayBrightness`.
    @Published var displayContrast: Int = -1 {
        didSet {
            guard !isLoading else { return }
            ud.set(displayContrast, forKey: devicePrefix + "displayContrast")
        }
    }

    /// Panel gamma stored as gamma × 10 (e.g. 22 = 2.2). -1 = never set here.
    /// Same hardware-state semantics as `displayBrightness`.
    @Published var displayGamma: Int = -1 {
        didSet {
            guard !isLoading else { return }
            ud.set(displayGamma, forKey: devicePrefix + "displayGamma")
        }
    }

    /// Row index of the panel's "Custom"/User Mode color preset — the only
    /// mode where the vendor's own driver exposes contrast/gamma controls.
    /// Named presets (Adobe RGB, sRGB, etc.) own their contrast/gamma
    /// internally and don't accept independent writes to them.
    static let displayColorModeCustomIndex = 6

    /// Panel color-space preset row index (Adobe RGB, sRGB, REC 709, DCI-P3,
    /// REC 2020, Pantone, Custom). -1 = never set here. Same hardware-state
    /// semantics as `displayBrightness`.
    @Published var displayColorMode: Int = -1 {
        didSet {
            guard !isLoading else { return }
            ud.set(displayColorMode, forKey: devicePrefix + "displayColorMode")
        }
    }

    /// Color of the shared backlight LED behind the pen display's bezel
    /// buttons, stored as "R,G,B,A" sRGB bytes (alpha doubles as LED
    /// brightness, premultiplied into the RGB on the way to the hardware —
    /// same scheme as the Quick Keys dial LED). Empty = never set here; the
    /// panel keeps its own stored color. Same hardware-state semantics as
    /// `displayBrightness`.
    @Published var bezelLEDColor: String = "" {
        didSet {
            guard !isLoading else { return }
            ud.set(bezelLEDColor, forKey: devicePrefix + "bezelLEDColor")
        }
    }

    /// Parse a `bezelLEDColor` string. nil when unset or malformed. Static
    /// so subscribers can decode the value a `$bezelLEDColor` publisher
    /// emits (which arrives before the stored property updates).
    nonisolated static func bezelLEDColor(from string: String) -> ControlSlot.LEDColor? {
        let parts = string.split(separator: ",").compactMap { UInt8($0) }
        guard parts.count == 4 else { return nil }
        return ControlSlot.LEDColor(r: parts[0], g: parts[1], b: parts[2], a: parts[3])
    }

    /// Typed view of `bezelLEDColor`. nil when unset or malformed.
    var bezelLEDColorValue: ControlSlot.LEDColor? {
        get { Self.bezelLEDColor(from: bezelLEDColor) }
        set { bezelLEDColor = newValue.map { "\($0.r),\($0.g),\($0.b),\($0.a)" } ?? "" }
    }

    /// Quick Keys OLED text orientation, in 90° steps (0 = upright, 1–3 =
    /// 90°/180°/270°). -1 = never set here; nothing is sent, so the puck
    /// keeps its own stored orientation. Hardware state, not a per-profile
    /// preference — same semantics as `displayBrightness`.
    @Published var quickKeysOrientation: Int = -1 {
        didSet {
            guard !isLoading else { return }
            ud.set(quickKeysOrientation, forKey: devicePrefix + "quickKeysOrientation")
        }
    }

    /// Quick Keys auto-sleep timer, in minutes (0 = never sleep). -1 = never
    /// set here; nothing is sent, so the puck keeps its own stored timer.
    /// Hardware state persisted in puck firmware — same semantics as
    /// `displayBrightness`.
    @Published var quickKeysSleepMinutes: Int = -1 {
        didSet {
            guard !isLoading else { return }
            ud.set(quickKeysSleepMinutes, forKey: devicePrefix + "quickKeysSleepMinutes")
        }
    }

    /// Wireless kit sleep timer, in minutes (0 = the tablet's own timer). -1 =
    /// never set here; nothing is sent, so the receiver keeps what it holds.
    /// Hardware state, like `quickKeysSleepMinutes`.
    @Published var wirelessSleepMinutes: Int = -1 {
        didSet {
            guard !isLoading else { return }
            ud.set(wirelessSleepMinutes, forKey: devicePrefix + "wirelessSleepMinutes")
        }
    }

    /// Quick Keys OLED brightness, 0 (off) through 3 (bright). -1 = never set
    /// here; nothing is sent, so the puck keeps its own stored brightness.
    /// Hardware state — same semantics as `displayBrightness`.
    @Published var quickKeysOledBrightness: Int = -1 {
        didSet {
            guard !isLoading else { return }
            ud.set(quickKeysOledBrightness, forKey: devicePrefix + "quickKeysOledBrightness")
        }
    }

    /// Stable per-display UUIDs (comma-separated, `CalibrationKey.uuidString(for:)`
    /// format) included in the toggle rotation. Empty string means all connected
    /// displays are included.
    ///
    /// UUIDs, not raw `CGDirectDisplayID`, since macOS can reassign IDs across
    /// reboots/reconfiguration — same fix as `CalibrationKey` (`CalibrationData.swift`).
    @Published var toggleDisplayIDs: String = "" {
        didSet { persist("toggleDisplayIDs", toggleDisplayIDs) }
    }

    /// Typed get/set, translating between the persisted UUIDs and the live
    /// `CGDirectDisplayID`s every caller (`InjectionSnapshot`, `DisplayMapper`,
    /// the Displays pane) works with.
    var toggleDisplayIDSet: Set<CGDirectDisplayID> {
        get {
            DisplayMapper.chosenDisplays(
                stored: toggleDisplayIDs, in: DisplayMapper.activeDisplayIDs(), main: CGMainDisplayID(),
                identity: CalibrationKey.uuidString(for:))
        }
        set {
            let uuids = newValue.compactMap { id -> String? in
                let uuid = CalibrationKey.uuidString(for: id)
                return CalibrationKey.isReliable(uuid) ? uuid : nil
            }
            // Screens that aren't connected keep their place in the list.
            let live = Set(DisplayMapper.activeDisplayIDs().map(CalibrationKey.uuidString(for:)))
            let absent = uuids.isEmpty ? [] : toggleDisplayIDs.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains("-") && !live.contains($0) }
            toggleDisplayIDs = Set(uuids + absent).sorted().joined(separator: ",")
        }
    }

    /// Mode and recorded display together, for undo.
    struct DisplayTarget: Equatable {
        var index: Int
        var uuid: String
    }

    var displayTarget: DisplayTarget {
        get { DisplayTarget(index: targetDisplayIndex, uuid: targetDisplayUUID) }
        set {
            targetDisplayIndex = newValue.index
            targetDisplayUUID = newValue.uuid
        }
    }

    /// `targetDisplayIndex` with a recorded display read at its current
    /// list position, for comparing against `DisplayInfo.listIndex`.
    var displayIndex: Int {
        guard targetDisplayIndex > 0 else { return targetDisplayIndex }
        let ids = DisplayMapper.activeDisplayIDs()
        let id = DisplayMapper.specificDisplay(index: targetDisplayIndex, uuid: targetDisplayUUID, in: ids)
        return ids.firstIndex(of: id).map { $0 + 1 } ?? targetDisplayIndex
    }

    /// The target that maps to `display`, or nil when it isn't active.
    func displayTarget(for display: CGDirectDisplayID) -> DisplayTarget? {
        guard let i = DisplayMapper.activeDisplayIDs().firstIndex(of: display) else { return nil }
        let uuid = CalibrationKey.uuidString(for: display)
        return DisplayTarget(index: i + 1, uuid: CalibrationKey.isReliable(uuid) ? uuid : "")
    }

    /// Selects a mode, or a display by list position, recording a display's UUID.
    func selectDisplay(index: Int) {
        if index > 0 {
            let ids = DisplayMapper.activeDisplayIDs()
            let uuid = index <= ids.count ? CalibrationKey.uuidString(for: ids[index - 1]) : ""
            targetDisplayUUID = CalibrationKey.isReliable(uuid) ? uuid : ""
        }
        targetDisplayIndex = index
    }

    /// Finds this tablet's own screen when it's a pen display; set on connect.
    var penDisplayLocator: (() -> CGDirectDisplayID?)?

    // MARK: - Pressure curve

    @Published var pressureCurve: BezierCurve = .linear {
        didSet { savePressureCurve() }
    }

    // MARK: - Input smoothing

    @Published var smoothingStrength: Double = 0.0 {
        didSet { persist("smoothingStrength", smoothingStrength) }
    }
    /// Smooths pressure readings, scaled inversely to pressure level: heaviest
    /// damping near the noisy low-pressure/activation-threshold band, opening
    /// up toward passthrough as pressure rises toward a firm stroke. 0 = off.
    @Published var pressureSmoothingStrength: Double = 0.0 {
        didSet { persist("pressureSmoothingStrength", pressureSmoothingStrength) }
    }
    /// Tablet counts the pen may move without moving the cursor — see
    /// `PositionDeadBand`. No UI: −1 (the default) uses the tablet's own
    /// width from `InputInjector.defaultPenDeadBand`, 0 turns it off.
    /// Clamped −1…40 in `reloadAll()`.
    @Published var penDeadBand: Int = -1 {
        didSet { persist("penDeadBand", penDeadBand) }
    }
    /// The Toggle Relative Mode action, for the tool in use.
    func toggleRelativeMode() {
        objectWillChange.send()  // Pen Feel watches these settings, not the pen's
        changeWithoutUndo {
            if activeTool.isMouse {
                activeTool.mouseRelativeMovement.toggle()
            } else {
                activeTool.relativeCursorMovement.toggle()
            }
        }
    }

    // MARK: - Capacitive finger touch
    //
    // Only meaningful on devices whose TabletSpec has hasFingerTouch=true.
    // The UI (TouchView) hides these on devices without finger touch.  No
    // decoder produces touch reports yet — these settings exist so the path
    // is wired the moment a real touch capture allows the decoder to land.

    /// Master enable for finger-touch input.  When false, `InputInjector.injectTouch`
    /// becomes a no-op regardless of incoming reports.  Defaults to true so that
    /// Off by default: Wacom's touch behavior is widely disliked, and many
    /// users prefer to opt in deliberately rather than discover the cursor
    /// jumping the first time they rest a hand on the tablet.
    @Published var touchEnabled: Bool = false {
        didSet { persist("touchEnabled", touchEnabled) }
    }
    /// Scalar applied to cursor movement from finger drag in pointer mode, on
    /// top of `TouchStateTracker`'s speed-dependent gain curve. 0.25 (slow) –
    /// 4.0 (fast); 1.0 is "one tablet-unit per device-unit through the
    /// touch-area mapping" at a normal drag speed. Defaults to 1.25, not
    /// 1.0: hardware testing found 1.0 alone reaches only ~80-95% of a full
    /// screen crossing on a slow, deliberate sweep (the curve's low-speed
    /// damping band, there to keep fine placement steady, costs some slow-
    /// speed reach) — 1.25 recovers a comfortable full-screen reach at any
    /// speed without giving up that precision benefit.
    @Published var touchSensitivity: Double = 1.25 {
        didSet { persist("touchSensitivity", touchSensitivity) }
    }
    /// When true, a brief single-finger touch (down→up without significant motion)
    /// posts a left click.  Defaults to false because Wacom's tap-to-click is a
    /// frequent source of phantom clicks; users opt in explicitly.
    @Published var tapToClick: Bool = false {
        didSet { persist("tapToClick", tapToClick) }
    }
    /// When true, a brief two-finger touch posts a right click. Off by
    /// default for the same reason as `tapToClick`.
    @Published var twoFingerRightClick: Bool = false {
        didSet { persist("twoFingerRightClick", twoFingerRightClick) }
    }
    /// When true, a three-finger tap makes the next touch drag with the left
    /// button held. Off by default.
    @Published var threeFingerDrag: Bool = false {
        didSet { persist("threeFingerDrag", threeFingerDrag) }
    }
    /// Milliseconds a touch sequence emits nothing after landing — see
    /// `TouchStateTracker.onsetDelay`.  Default 40.  No UI: an advanced
    /// `defaults`-only knob for users who find the onset pause too long (set
    /// lower) or who see a palm move the cursor before their pen tips down (set
    /// higher).  Clamped 0…500 in `reloadAll()`.  0 does not make touch
    /// instant — a ~2-frame floor remains regardless (see `onsetDelay`).
    @Published var touchOnsetDelayMs: Double = 40.0 {
        didSet { persist("touchOnsetDelayMs", touchOnsetDelayMs) }
    }
    /// Screen points a single-finger touch may drift before it starts moving
    /// the cursor — see `TouchStateTracker.process`'s `tapStabilizationPt:`.
    /// The small nonzero default absorbs lift-off skitter on a tap without
    /// perceptible stiction: a "you shouldn't notice it" default, not a knob,
    /// so there's no UI.  The key exists only to retune or disable (`0`) per
    /// device.  Clamped 0…4 in `reloadAll()` — past ~2 it feels sticky.
    /// Relative touch mode only (absolute warps to the finger every frame).
    @Published var touchTapStabilizationPt: Double = 1.5 {
        didSet { persist("touchTapStabilizationPt", touchTapStabilizationPt) }
    }
    /// When true, two-finger motion is translated into a smooth scroll-wheel
    /// CGEvent stream (with phase Began/Changed/Ended), which apps interpret as
    /// trackpad scroll.  Disable to ignore second-finger contacts.
    @Published var twoFingerScroll: Bool = true {
        didSet { persist("twoFingerScroll", twoFingerScroll) }
    }
    /// When true, scroll direction is reversed relative to finger motion (classic
    /// mouse-wheel feel); when false, content follows finger movement.  Defaults to false.
    @Published var reverseScrollDirection: Bool = false {
        didSet { persist("naturalScrolling", reverseScrollDirection) }
    }
    /// When true, a two-finger scroll coasts with a momentum tail after the
    /// fingers lift. The scroll itself carries scroll phases either way. Same
    /// meaning as `ToolSettings.panScrollMomentum` for Pan View. Defaults to
    /// false; existing users' persisted `true` is unaffected.
    @Published var twoFingerScrollMomentum: Bool = false {
        didSet { persist("twoFingerScrollMomentum", twoFingerScrollMomentum) }
    }
    /// When true (and two-finger scroll is on), a pinch gesture posts
    /// ⌘+Keypad-Plus/Minus keystrokes as a zoom stand-in, one step per pinch
    /// increment. Off by default — pan scroll stays the primary two-finger
    /// behavior.
    @Published var pinchZoomEnabled: Bool = false {
        didSet { persist("pinchZoomEnabled", pinchZoomEnabled) }
    }
    /// When true (and two-finger scroll is on), two fingers swiveling about
    /// their centroid, wide enough apart to clear
    /// `TouchStateTracker.rotateMinSeparationFraction`, post a synthesized
    /// rotate gesture — same technique as `pinchZoomEnabled`. Two close-together fingers keep panning
    /// regardless; on any ambiguity, pan wins over rotate by design. Off by
    /// default. Requires `twoFingerScroll`.
    @Published var rotateEnabled: Bool = false {
        didSet { persist("rotateEnabled", rotateEnabled) }
    }
    /// Active-touch-area mapping — independent from the pen's active area because
    /// users typically want the full surface for touch but a cropped area for pen
    /// work.  Coordinates are normalized 0..1 over the device's full touch surface.
    /// Defaults to the full surface.
    @Published var touchAreaX: Double = 0.0 {
        didSet { persist("touchAreaX", touchAreaX) }
    }
    @Published var touchAreaY: Double = 0.0 {
        didSet { persist("touchAreaY", touchAreaY) }
    }
    @Published var touchAreaWidth: Double = 1.0 {
        didSet { persist("touchAreaWidth", touchAreaWidth) }
    }
    @Published var touchAreaHeight: Double = 1.0 {
        didSet { persist("touchAreaHeight", touchAreaHeight) }
    }

    // MARK: - Touch ring & strips

    @Published var touchRingSlots: [ControlSlot] = ControlSlot.defaults {
        didSet { saveTouchRingSlots() }
    }
    @Published var touchRingActiveSlotIndex: Int = 0 {
        didSet { persist("touchRingActiveSlotIndex", touchRingActiveSlotIndex) }
    }
    /// The second ring or dial's active slot. On independent hardware
    /// `rotaries` holds it and this follows, for the ring LED.
    @Published var touchRingActiveSlotIndex2: Int = 0 {
        didSet { persist("touchRingActiveSlotIndex2", touchRingActiveSlotIndex2) }
    }

    /// Per-control mode state on two-rotary hardware (PTK-670/870, Cintiq
    /// 24HD). Everything else reads `touchRingSlots`.
    @Published var rotaries: RotarySet = RotarySet() {
        didSet { saveRotaries() }
    }

    /// Set from the device spec. Applying it must not count
    /// as an edit: a save would claim `rotariesJSON` for whatever app
    /// override is active.
    var controlsAreIndependent: Bool {
        get { rotaries.controlsAreIndependent }
        set {
            guard rotaries.controlsAreIndependent != newValue else { return }
            isApplyingRotaryCapability = true
            rotaries.controlsAreIndependent = newValue
            isApplyingRotaryCapability = false
        }
    }

    /// True only while `controlsAreIndependent`'s setter runs — see its comment.
    var isApplyingRotaryCapability = false

    /// Set from the device spec like `controlsAreIndependent`; see
    /// `loadRotaries`.
    var rotariesSeedFromSharedModes = false
    /// The modes a fresh or reset rotary starts with on this tablet.
    var defaultRingSlots = ControlSlot.defaults

    /// One rotary control's mode state, from whichever storage this tablet
    /// uses. See `RotarySet.resolving`.
    func rotary(_ index: RotaryIndex) -> RotaryConfig {
        rotaries.resolving(
            index,
            legacySlots: touchRingSlots,
            legacyActiveIndex: touchRingActiveSlotIndex,
            legacyActiveIndex2: touchRingActiveSlotIndex2)
    }

    /// Moves one control to a mode, writing to whichever storage it uses.
    func setActiveSlotIndex(_ newIndex: Int, for index: RotaryIndex) {
        changeWithoutUndo { storeActiveSlotIndex(newIndex, for: index) }
    }

    private func storeActiveSlotIndex(_ newIndex: Int, for index: RotaryIndex) {
        guard rotaries.controlsAreIndependent else {
            if index == .second {
                touchRingActiveSlotIndex2 = newIndex
            } else {
                touchRingActiveSlotIndex = newIndex
            }
            return
        }
        rotaries[index].activeSlotIndex = newIndex
        // Kept in step for the ring LED observers.
        if index == .first { touchRingActiveSlotIndex = newIndex } else { touchRingActiveSlotIndex2 = newIndex }
    }

    /// What each rotary's modes do, one list per independent control.
    var rotaryModeNames: [[String]] {
        let controls: [RotaryIndex] = rotaries.controlsAreIndependent && rotaries.controls.count > 1
            ? [.first, .second] : [.first]
        return controls.map { rotary($0).slots.map(\.functionName) }
    }

    /// One control's mode definitions, written to whichever storage it uses.
    func setSlots(_ newSlots: [ControlSlot], for index: RotaryIndex) {
        guard rotaries.controlsAreIndependent else {
            touchRingSlots = newSlots
            return
        }
        rotaries[index].slots = newSlots
    }

    /// When true, the sign of every ring/dial/strip delta is flipped before the
    /// slot's action sees it, so clockwise does what counter-clockwise did.
    /// Applies to all four actions (scroll, zoom, rotate, key press) and to
    /// every mechanism — capacitive ring, mechanical dial, linear strip — since
    /// it lands at the single `dispatchRingDelta` chokepoint they all share.
    /// Distinct from `ringDeltaIsInverted`, which normalizes hardware families
    /// to one convention; this is the user's preference on top of that.
    /// Defaults to false.
    @Published var reverseRingDirection: Bool = false {
        didSet { persist("reverseRingDirection", reverseRingDirection) }
    }

    // MARK: - Button bindings (JSON-encoded ButtonBinding)

    @Published var pen1Raw: String = "" { didSet { persist("penButton1Binding", pen1Raw) } }
    @Published var pen2Raw: String = "" { didSet { persist("penButton2Binding", pen2Raw) } }
    @Published var expressKeyRaw: String = "" {
        didSet {
            persist("expressKeyBindings", expressKeyRaw)
            _expressKeyCache = nil
        }
    }
    private var _expressKeyCache: [ButtonBinding]?
    @Published var bezelButtonRaw: String = "" {
        didSet {
            persist("bezelButtonBindings", bezelButtonRaw)
            _bezelButtonCache = nil
        }
    }
    private var _bezelButtonCache: [ButtonBinding]?
    /// What the bezel slots do until set: the 21UX2's strip toggles cycle
    /// their own strip. `DeviceContext` sets it from the model.
    @Published var defaultBezelButtonBindings = TabletSettings.noBezelButtonBindings {
        didSet { _bezelButtonCache = nil }
    }
    static let noBezelButtonBindings = [ButtonBinding](repeating: .none, count: ControlTarget.bezelSlotCount)
    @Published var touchRingButtonRaw: String = "" {
        didSet { persist("touchRingButtonBinding", touchRingButtonRaw) }
    }
    /// Second dial's own toggle-key binding (PTK-670/870's right cluster
    /// center key). Unused on every other device. Defaults to `.ringCycle2`
    /// so the second dial cycles modes out of the box, same as the first
    /// dial's `touchRingButtonBinding` defaulting to `.ringCycle`.
    @Published var touchRingButtonRaw2: String = "" {
        didSet { persist("touchRingButtonBinding2", touchRingButtonRaw2) }
    }

    var penButton1Binding: ButtonBinding {
        get { ButtonBinding.decode(pen1Raw, orDefault: .rightClick) }
        set { pen1Raw = newValue.encoded }
    }

    var penButton2Binding: ButtonBinding {
        get { ButtonBinding.decode(pen2Raw, orDefault: .middleClick) }
        set { pen2Raw = newValue.encoded }
    }

    var touchRingButtonBinding: ButtonBinding {
        get { ButtonBinding.decode(touchRingButtonRaw) ?? ButtonBinding(kind: .ringCycle) }
        set { touchRingButtonRaw = newValue.encoded }
    }

    var touchRingButtonBinding2: ButtonBinding {
        get { ButtonBinding.decode(touchRingButtonRaw2) ?? ButtonBinding(kind: .ringCycle2) }
        set { touchRingButtonRaw2 = newValue.encoded }
    }

    var expressKeyBindings: [ButtonBinding] {
        get {
            if let cached = _expressKeyCache { return cached }
            let result: [ButtonBinding]
            if let arr = ButtonBinding.decodeList(expressKeyRaw) {
                var r = arr
                while r.count < 16 { r.append(.none) }
                result = Array(r.prefix(16))
            } else {
                result = Array(repeating: .none, count: 16)
            }
            _expressKeyCache = result
            return result
        }
        set {
            guard !ButtonBinding.isUnreadableList(expressKeyRaw) else {
                settingsLogger.error("Refusing to save expressKeyBindings: stored data couldn't be parsed")
                return
            }
            guard let data = try? JSONEncoder().encode(newValue),
                let s = String(data: data, encoding: .utf8)
            else { return }
            expressKeyRaw = s
        }
    }

    /// Bindings for a device's built-in bezel buttons (e.g. the Xencelabs
    /// Pen Display's 3 capacitive touch buttons, the Cintiq DTK-2400's OSD
    /// buttons) — kept separate from `expressKeyBindings` since some devices
    /// (DTK-2400) already use all 16 of those slots for toggle/express keys.
    var bezelButtonBindings: [ButtonBinding] {
        get {
            if let cached = _bezelButtonCache { return cached }
            let result: [ButtonBinding]
            if let arr = ButtonBinding.decodeList(bezelButtonRaw) {
                var r = arr
                while r.count < ControlTarget.bezelSlotCount { r.append(.none) }
                result = Array(r.prefix(ControlTarget.bezelSlotCount))
            } else {
                result = defaultBezelButtonBindings
            }
            _bezelButtonCache = result
            return result
        }
        set {
            guard !ButtonBinding.isUnreadableList(bezelButtonRaw) else {
                settingsLogger.error("Refusing to save bezelButtonBindings: stored data couldn't be parsed")
                return
            }
            guard let data = try? JSONEncoder().encode(newValue),
                let s = String(data: data, encoding: .utf8)
            else { return }
            bezelButtonRaw = s
        }
    }

    // MARK: - Profiles

    /// A named configuration snapshot.  `overriddenKeys` tracks which settings
    /// the profile stores; all other keys fall through to device defaults.
    struct Profile: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var name: String
        var overriddenKeys: Set<String> = []

        /// Fields a future app version added that this build doesn't know
        /// about. Preserved verbatim on re-encode so editing a profile on an
        /// old build doesn't erase settings a newer build already wrote.
        private var unknownFields: [String: JSONValue] = [:]

        init(id: UUID = UUID(), name: String, overriddenKeys: Set<String> = []) {
            self.id = id
            self.name = name
            self.overriddenKeys = overriddenKeys
        }

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case id, name, overriddenKeys
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(UUID.self, forKey: .id)
            name = try c.decode(String.self, forKey: .name)
            overriddenKeys = try c.decode(Set<String>.self, forKey: .overriddenKeys)
            unknownFields = try UnknownFieldsCodec.captureUnknown(
                from: decoder, knownKeys: Set(CodingKeys.allCases.map(\.rawValue)))
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(overriddenKeys, forKey: .overriddenKeys)
            try UnknownFieldsCodec.encodeUnknown(unknownFields, to: encoder)
        }

        static func == (lhs: Profile, rhs: Profile) -> Bool {
            lhs.id == rhs.id && lhs.name == rhs.name && lhs.overriddenKeys == rhs.overriddenKeys
        }
    }

    /// A per-app function override.  Stores only keys that differ from the device
    /// baseline (or any active named profile).  Applied automatically whenever the
    /// registered application is frontmost — no toggle required.
    struct AppOverride: Identifiable, Codable, Equatable {
        var bundleID: String
        var appName: String
        var overriddenKeys: Set<String> = []
        var id: String { bundleID }

        /// See Profile.unknownFields — same forward-compatibility purpose.
        private var unknownFields: [String: JSONValue] = [:]

        init(bundleID: String, appName: String, overriddenKeys: Set<String> = []) {
            self.bundleID = bundleID
            self.appName = appName
            self.overriddenKeys = overriddenKeys
        }

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case bundleID, appName, overriddenKeys
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            bundleID = try c.decode(String.self, forKey: .bundleID)
            appName = try c.decode(String.self, forKey: .appName)
            overriddenKeys = try c.decode(Set<String>.self, forKey: .overriddenKeys)
            unknownFields = try UnknownFieldsCodec.captureUnknown(
                from: decoder, knownKeys: Set(CodingKeys.allCases.map(\.rawValue)))
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(bundleID, forKey: .bundleID)
            try c.encode(appName, forKey: .appName)
            try c.encode(overriddenKeys, forKey: .overriddenKeys)
            try UnknownFieldsCodec.encodeUnknown(unknownFields, to: encoder)
        }

        static func == (lhs: AppOverride, rhs: AppOverride) -> Bool {
            lhs.bundleID == rhs.bundleID && lhs.appName == rhs.appName
                && lhs.overriddenKeys == rhs.overriddenKeys
        }
    }

    /// All profiles saved for the current device.
    @Published var profiles: [Profile] = []

    /// The currently active profile, or `nil` when using raw device settings.
    @Published var activeProfile: (Profile?) = nil

    /// All per-app overrides registered for this device.
    @Published var appOverrides: [AppOverride] = []

    /// Apps with an override in the tablet's own settings, and in the active
    /// profile. `appOverrides` shows both together.
    var baseOverrideIDs: Set<String> = []
    var profileOverrideIDs: Set<String> = []

    /// The frontmost app other than MockTab, so a profile switch can find its override.
    var frontmostBundleID: String?

    /// Every stored value whose key starts with `prefix`, by full key.
    func storedValues(withPrefix prefix: String) -> [String: Any] {
        ud.dictionaryRepresentation().filter { $0.key.hasPrefix(prefix) }
    }

    /// The settings stored in the layer at `prefix`, a pen's own included,
    /// leaving out item lists, the layers nested inside it, and retired
    /// values kept for older builds.
    func storedKeyNames(under prefix: String, in values: [String: Any]) -> Set<String> {
        var names = Set<String>()
        for key in values.keys where key.hasPrefix(prefix) {
            var name = key.dropFirst(prefix.count)
            if name.hasPrefix("tool-"), let dot = name.firstIndex(of: ".") { name = name[name.index(after: dot)...] }
            guard !name.hasPrefix("_"), !name.hasPrefix("appOverride-"), !name.hasPrefix("preset-"),
                  SettingKey.named(String(name))?.retired != true else { continue }
            names.insert(String(name))
        }
        return names
    }

    /// Counts recounts of what each profile and app holds. A change to an
    /// inactive profile's apps shows in neither `profiles` nor `appOverrides`.
    @Published private(set) var heldKeysRevision = 0

    /// Recomputes which settings each profile and app override holds from
    /// what's stored, for the counts and badges the panes show.
    func refreshHeldKeys() {
        let values = storedValues(withPrefix: devicePrefix)
        for i in profiles.indices {
            profiles[i].overriddenKeys = storedKeyNames(under: profileKeyPrefix(profiles[i]), in: values)
        }
        if let id = activeProfile?.id { activeProfile = profiles.first { $0.id == id } }
        for i in appOverrides.indices {
            let id = appOverrides[i].bundleID
            var held = storedKeyNames(under: Arrangement.overridePrefix(in: devicePrefix, app: id), in: values)
            if let profile = activeProfile {
                held.formUnion(storedKeyNames(under: Arrangement.overridePrefix(in: profileKeyPrefix(profile), app: id),
                                              in: values))
            }
            appOverrides[i].overriddenKeys = held
        }
        activeAppOverride = activeAppOverride.flatMap { a in appOverrides.first { $0.bundleID == a.bundleID } }
        driverOverride = driverOverride.flatMap { d in appOverrides.first { $0.bundleID == d.bundleID } }
        heldKeysRevision += 1
    }

    /// Overrides `followAppOverride` added that haven't been edited yet.
    var followedEmptyOverrideIDs: Set<String> = []

    /// The override the driver is currently applying, keyed by frontmost app.
    /// Set exclusively by handleAppOverrideActivation (AppWatcher).
    /// Used by reloadAll() / load helpers so the injector reads the right values.
    var driverOverride: AppOverride? = nil

    /// True while MockTab itself is the frontmost app.
    /// Set exclusively by handleAppOverrideActivation (AppWatcher).
    var isSelfFrontmost = true

    /// The override selected in the UI chip bar for editing.
    /// Set only by explicit user actions (chip tap, add/remove) — app-focus
    /// changes never move it, so the bar stays exactly as the user left it.
    /// Controls which prefix persist() writes to and which chip is highlighted.
    @Published var activeAppOverride: AppOverride? = nil

    /// The override whose values the published settings (and therefore the
    /// injector) should reflect right now: the chip-bar selection while the
    /// user is in MockTab editing, the frontmost app's override otherwise.
    /// All load-time override resolution must go through this.
    var effectiveOverride: AppOverride? {
        isSelfFrontmost ? activeAppOverride : driverOverride
    }

    // MARK: - Init

    /// Creates a settings instance.  If `productID` is provided, the backing
    /// store is immediately switched to that device's namespace — useful for
    /// constructing a pre-loaded settings object inside a `DeviceContext`.
    init(productID: Int? = nil) {
        if let pid = productID {
            devicePrefix = DeviceInstanceClaims.prefix(productID: pid)
            loadProfileList()
            loadAppOverrides()
        }
        activeTool = lastUsedTool()
        reloadAll()
    }

    /// Instance-aware variant of `init(productID:)`: resolves the namespace
    /// through the registry's claim rule (see `loadForDevice(_:)` below).
    convenience init(instanceKey: DeviceInstanceKey) {
        self.init()
        loadForDevice(instanceKey)
    }

    // MARK: - Per-device loading

    /// Switches the settings backing store to the given device's namespace
    /// and reloads all values.  Called by TabletManager when a device connects.
    func loadForDevice(_ productID: Int) {
        loadForDevice(prefix: DeviceInstanceClaims.prefix(productID: productID))
    }

    /// Instance-aware variant: resolves the namespace through the registry's
    /// claim-the-legacy-prefix rule, so the first physical unit of a model
    /// keeps the historical `device-0x{PID}.` prefix and later identical
    /// units get their own. The PID-only overload above stays for callers
    /// that predate instance identity (it always resolves to the legacy
    /// prefix, matching an empty instance token).
    func loadForDevice(_ instanceKey: DeviceInstanceKey) {
        loadForDevice(prefix: DeviceRegistry.shared.settingsPrefix(for: instanceKey))
    }

    private func loadForDevice(prefix: String) {
        devicePrefix = prefix
        toolCache.removeAll()
        activeTool = lastUsedTool()
        // Clear undo stack to prevent cross-device undo entries
        undoManager?.removeAllActions()
        changedWithoutUndo.removeAll()
        loadProfileList()
        loadAppOverrides()
        driverOverride = nil
        activeAppOverride = nil
        configureToolLayers(activeTool)
        reloadAll()
    }

    // MARK: - Undo/Redo support

    /// Snapshot of active area for undo/redo coalescing
    struct AreaSnapshot: Equatable {
        var x: Double
        var y: Double
        var w: Double
        var h: Double
    }

    /// Records a coalesced tablet area drag (one undo entry per completed gesture, not per frame).
    /// Call this once in DragGesture.onEnded with a snapshot captured at drag-start.
    func recordAreaDrag(before snap: AreaSnapshot) {
        record(String(localized: "Tablet Area")) { [weak self] in
            guard let self else { return }
            let after = AreaSnapshot(
                x: self.activeAreaX, y: self.activeAreaY,
                w: self.activeAreaWidth, h: self.activeAreaHeight)
            self.activeAreaX = snap.x
            self.activeAreaY = snap.y
            self.activeAreaWidth = snap.w
            self.activeAreaHeight = snap.h
            self.recordAreaDrag(before: after)  // re-registers as redo
        }
    }

    /// `recordAreaDrag` for the Touch pane's crop rect.  Separate settings,
    /// same contract: one undo entry per completed gesture, registered from
    /// the editor's drag-end callback.
    func recordTouchAreaDrag(before snap: AreaSnapshot) {
        record(String(localized: "Touch Area")) { [weak self] in
            guard let self else { return }
            let after = AreaSnapshot(
                x: self.touchAreaX, y: self.touchAreaY,
                w: self.touchAreaWidth, h: self.touchAreaHeight)
            self.touchAreaX = snap.x
            self.touchAreaY = snap.y
            self.touchAreaWidth = snap.w
            self.touchAreaHeight = snap.h
            self.recordTouchAreaDrag(before: after)  // re-registers as redo
        }
    }

    /// `recordAreaDrag` for the Display Mapping pane's target-region rect.
    /// Same contract: one undo entry per completed gesture, registered from
    /// the editor's drag-end callback.
    /// The largest region of `tabletAspect` (real width ÷ height) that fits a
    /// display of `displayAspect`, centered on the given point where it fits.
    static func fittedRegion(
        tabletAspect: Double, displayAspect: Double, centerX: Double, centerY: Double
    ) -> AreaSnapshot {
        let w = Swift.min(1, tabletAspect / displayAspect)
        let h = Swift.min(1, displayAspect / tabletAspect)
        return AreaSnapshot(
            x: Swift.min(Swift.max(centerX - w / 2, 0), 1 - w),
            y: Swift.min(Swift.max(centerY - h / 2, 0), 1 - h),
            w: w, h: h)
    }

    /// Sets the tablet and screen areas together, as one undo step — the
    /// mapping sheet's Done.
    func applyMapping(tablet: AreaSnapshot, screen: AreaSnapshot) {
        let oldTablet = AreaSnapshot(
            x: activeAreaX, y: activeAreaY, w: activeAreaWidth, h: activeAreaHeight)
        let oldScreen = AreaSnapshot(
            x: displayRegionX, y: displayRegionY, w: displayRegionWidth, h: displayRegionHeight)
        activeAreaX = tablet.x; activeAreaY = tablet.y
        activeAreaWidth = tablet.w; activeAreaHeight = tablet.h
        displayRegionX = screen.x; displayRegionY = screen.y
        displayRegionWidth = screen.w; displayRegionHeight = screen.h
        record(String(localized: "Edit Mapping", comment: "Undo action name: tablet and screen areas changed together")) {
            [weak self] in
            self?.applyMapping(tablet: oldTablet, screen: oldScreen)
        }
    }

    func recordDisplayRegionDrag(before snap: AreaSnapshot) {
        record(String(localized: "Display Region")) { [weak self] in
            guard let self else { return }
            let after = AreaSnapshot(
                x: self.displayRegionX, y: self.displayRegionY,
                w: self.displayRegionWidth, h: self.displayRegionHeight)
            self.displayRegionX = snap.x
            self.displayRegionY = snap.y
            self.displayRegionWidth = snap.w
            self.displayRegionHeight = snap.h
            self.recordDisplayRegionDrag(before: after)  // re-registers as redo
        }
    }

}

// MARK: - Undo registration

extension TabletSettings {
    /// Registers an undoable action with the device's undo manager.
    ///
    /// Undoing first goes back to the profile and app selected now, so a
    /// replayed edit lands where it was made. `returning: false` is for what
    /// every profile shares (the settings `SettingsRules.isTabletOnly` names)
    /// and for undos that restore stored values or profiles themselves.
    ///
    /// `NSUndoManager` files a registration made while it's undoing as the
    /// redo, so an `undo` closure that calls `record` again, usually through
    /// the same method with before and after swapped, also redoes. The
    /// closure restores the state; `persist()` runs as for any edit.
    func record(_ actionName: String, returning: Bool = true, undo: @escaping () -> Void) {
        record(actionName, at: returning ? placeOfEdit() : nil, undo: undo)
    }

    /// `record` for an edit registered after it was made, with the place it
    /// was made in.
    func record(_ actionName: String, at place: PlaceOfEdit?, undo: @escaping () -> Void) {
        guard let um = undoManager else { return }
        // A step recorded late, with no write since another step's, added
        // nothing of its own.
        let added = editIsRecorded ? [] : addedByEdit
        let edit = editNumber
        editIsRecorded = true
        um.setActionName(actionName)
        um.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                if let place, !target.goBack(to: place) { return }
                target.writtenByUndo = []
                target.addedByUndo = []
                undo()
                if target.undoManager?.isUndoing == true { target.removeValues(added, addedBy: edit) }
            }
        }
    }

    /// Notes a write for the next undo step. `isFirst` says a profile, app
    /// override, or pen now holds a value it didn't before.
    func noteForUndo(_ fullKey: String, isFirst: Bool) {
        if editIsRecorded {
            addedByEdit = []
            editNumber += 1
            editIsRecorded = false
        }
        writtenByUndo.insert(fullKey)
        if isChangeWithoutUndo {
            changedWithoutUndo[fullKey] = editNumber
        } else if isFirst {
            addedByEdit.insert(fullKey)
            addedByUndo.insert(fullKey)
        }
    }

    /// Makes a change that has no undo step, such as a mode picked with a
    /// tablet's button, or a pen display mapped to its own screen. Undoing an
    /// edit of the same setting keeps it stored.
    func changeWithoutUndo(_ change: () -> Void) {
        isChangeWithoutUndo = true
        defer { isChangeWithoutUndo = false }
        change()
    }

    /// After an undo wrote the old values back, removes those that `edit` or
    /// the undo itself added. They would otherwise stay as copies that stop
    /// following the tablet's own settings.
    private func removeValues(_ added: Set<String>, addedBy edit: Int) {
        var extra = added.intersection(writtenByUndo).filter { (changedWithoutUndo[$0] ?? -1) < edit }
        extra.formUnion(addedByUndo)
        // A display's index and UUID mean nothing apart: the UUID goes with
        // the index, and only then.
        extra = extra.filter { !$0.hasSuffix(".targetDisplayUUID") }
        for key in extra where key.hasSuffix(".targetDisplayIndex") {
            extra.insert(key.dropLast("Index".count) + "UUID")
        }
        guard !extra.isEmpty else { return }
        for key in extra { ud.removeObject(forKey: key) }
        refreshHeldKeys()
        saveProfileList()
        saveAppOverrides()
        let isSpanning = spanRestoreIndex != nil
        reloadAll()
        // Reloading ends a temporary span, which this undo didn't touch.
        if isSpanning { toggleTemporarySpan() }
    }

    /// Records an undoable and redoable change to one value, given a closure
    /// that applies either state. For a change to several values, use `record`
    /// (see `removeAppOverride`).
    func recordToggle<T>(
        _ actionName: String, from oldValue: T, to newValue: T, returning: Bool = true, apply: @escaping (T) -> Void
    ) {
        record(actionName, returning: returning) { [weak self] in
            apply(oldValue)
            self?.recordToggle(actionName, from: newValue, to: oldValue, returning: returning, apply: apply)
        }
    }

    /// `recordToggle` for an edit registered after it was made, with the place
    /// it was made in.
    func recordToggle<T>(
        _ actionName: String, at place: PlaceOfEdit?, from oldValue: T, to newValue: T, apply: @escaping (T) -> Void
    ) {
        record(actionName, at: place) { [weak self] in
            apply(oldValue)
            self?.recordToggle(actionName, at: place, from: newValue, to: oldValue, apply: apply)
        }
    }

    /// The profile and app an edit was made in.
    struct PlaceOfEdit {
        var profile: UUID?
        var app: AppOverride?
    }

    func placeOfEdit() -> PlaceOfEdit { PlaceOfEdit(profile: activeProfile?.id, app: activeAppOverride) }

    /// Selects the profile and app an edit was made in. False, changing
    /// nothing in that place, when either is gone.
    private func goBack(to place: PlaceOfEdit) -> Bool {
        if activeProfile?.id != place.profile {
            let profile = profiles.first { $0.id == place.profile }
            guard profile != nil || place.profile == nil else { return false }
            activate(profile)
        }
        if let owner = undoOwner {
            // The owner's window shows one app for both devices.
            owner.selectAppOverride(bundleID: place.app?.bundleID)
            followAppOverride(bundleID: place.app?.bundleID, appName: place.app?.appName)
        } else {
            selectAppOverride(bundleID: place.app?.bundleID)
        }
        guard activeAppOverride?.bundleID == place.app?.bundleID else { return false }
        // The edit may belong to a pen other than the one in use.
        toolCache.values.forEach(configureToolLayers)
        return true
    }
}
