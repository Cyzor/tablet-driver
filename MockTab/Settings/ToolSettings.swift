// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SwiftUI
import TabletKit

/// Everything about how one pen or mouse behaves: pressure, steadiness,
/// clicks, movement, and its buttons.
///
/// Each physical pen body gets its own instance, keyed by serial number.
/// Reads follow the arrangement's chain: the profile's app override, the
/// tablet's app override, the profile, then the tablet. Within each layer a
/// serial pen's own value comes first. The generic pen shares the device
/// prefix and reads only the values for every pen.
///
/// Storage namespaces:
///   Default tool (serial = 0): "device-0x357."           (same as devicePrefix)
///   Per-serial tool:           "device-0x357.tool-0x21802222."
@MainActor
final class ToolSettings: ObservableObject {

    // MARK: - Identity

    /// Primary UserDefaults prefix for this tool's own overrides.
    let prefix: String

    /// Device-level prefix used as the fallback when no tool-specific value exists.
    /// Nil for the device-default ToolSettings (it IS the fallback).
    let fallbackPrefix: String?

    /// True when this tool is a cordless mouse rather than a stylus.
    /// Changes penButton2's factory default from middleClick to rightClick.
    let isMouse: Bool

    // MARK: - Settings

    @Published var pressureCurve: BezierCurve = .linear {
        didSet {
            savePressureCurve()
            rebuildPressureLUT()
        }
    }

    /// Normalized pressure (0...1) below which raw sensor readings are
    /// clamped to zero before the pressure curve is applied — Wacom's
    /// "click threshold" (Advanced pen settings), requested after a
    /// GD-0608-U field report where hover-only sensor noise (raw counts
    /// 3-4, spiking to ~7 on a 1023-max channel) sat close enough to
    /// `InputInjector.tipPressureThreshold` to register as intermittent
    /// tip contact. That constant is a fixed hardware-noise safety floor
    /// shared by every device; this is the user-facing, per-tool dial on
    /// top of it — raising it moves the dead zone further out for pens
    /// or tablets with a noisier baseline than the shared floor covers.
    /// 0 (default) reproduces the pre-existing behavior exactly.
    @Published var pressureThreshold: Double = 0.0 {
        didSet {
            persist("pressureThreshold", pressureThreshold)
            rebuildPressureLUT()
        }
    }

    /// 256-entry precomputed lookup table combining `pressureThreshold` (dead
    /// zone) and `pressureCurve` (response shape). Rebuilt whenever either
    /// changes (including on load from UserDefaults).
    /// Consumed by `InputInjector.inject()` — replaces per-report bisection with one array index.
    private(set) var pressureLUT: [Double] = ToolSettings.buildLUT(curve: .linear, threshold: 0.0)

    /// Below `threshold`, output is 0 (no contact). Above it, the remaining
    /// range `(threshold, 1]` is rescaled to `[0, 1]` and passed through
    /// `curve` — same two-control model as Wacom's sensitivity + click
    /// threshold pair.
    private static func buildLUT(curve: BezierCurve, threshold: Double) -> [Double] {
        let t = Swift.min(Swift.max(threshold, 0), 0.95)  // leave room above the deadzone for a curve
        return (0..<256).map { i in
            let r = Double(i) / 255.0
            guard r > t else { return 0 }
            return curve.evaluate((r - t) / (1 - t))
        }
    }

    private func rebuildPressureLUT() {
        pressureLUT = Self.buildLUT(curve: pressureCurve, threshold: pressureThreshold)
    }

    @Published var smoothingStrength: Double = 0.0 {
        didSet { persist("smoothingStrength", smoothingStrength) }
    }

    @Published var pressureSmoothingStrength: Double = 0.0 {
        didSet { persist("pressureSmoothingStrength", pressureSmoothingStrength) }
    }

    /// Multiplier applied to Scroll Drag pan deltas (0.25 = slow, 1.0 = 1:1,
    /// 3.0 = fast). Per-tool so a heavy inking pen and a light sketching pen
    /// can pan at different rates.
    @Published var panScrollSpeed: Double = 1.0 {
        didSet { persist("panScrollSpeed", panScrollSpeed) }
    }

    /// When true, a Pan View release coasts with a momentum tail, as a
    /// trackpad flick does. The pan itself carries scroll phases either way.
    /// Per-tool, and per app through overrides, since the coast doesn't suit
    /// every app. Same meaning as `TabletSettings.twoFingerScrollMomentum` for
    /// touch. Defaults to false; existing users' persisted `true` is
    /// unaffected.
    @Published var panScrollMomentum: Bool = false {
        didSet { persist("panScrollMomentum", panScrollMomentum) }
    }

    /// When true, Pan View moves content opposite the pen, as a scroll wheel
    /// does; when false, content follows the pen. Per-tool and per app, like
    /// the speed. Seeded once from the touch setting; see
    /// `TabletSettings.seedPanScrollReverse`.
    @Published var panScrollReverse: Bool = false {
        didSet { persist("panScrollReverse", panScrollReverse) }
    }

    /// Whether a mouse moves the cursor by its own travel. Off, it maps to the
    /// screen as a pen does, which suits tracing with a lens cursor. Pens use
    /// `relativeCursorMovement` instead.
    @Published var mouseRelativeMovement: Bool = true {
        didSet { persist("mouseRelativeMovement", mouseRelativeMovement) }
    }

    /// Multiplier on a mouse's cursor speed in relative mode.
    @Published var mouseSpeed: Double = 1.0 {
        didSet { persist("mouseSpeed", mouseSpeed) }
    }

    /// Double-Click Distance in points of pen travel, 1/72 inch on the
    /// tablet. See `DoubleClickJudge`.
    @Published var doubleClickTravel: Double = SettingKey.doubleClickTravel.defaultDouble {
        didSet { persist("doubleClickTravel", doubleClickTravel) }
    }
    @Published var invertRotation: Bool = false {
        didSet { persist("invertRotation", invertRotation) }
    }
    @Published var relativeCursorMovement: Bool = false {
        didSet { persist("relativeCursorMovement", relativeCursorMovement) }
    }

    /// Milliseconds to hold the mouseUp open after tip-lift when the pen is
    /// still moving quickly. 0 = off.
    @Published var tipUpAssistDelay: Double = 0.0 {
        didSet { persist("tipUpAssistDelay", tipUpAssistDelay) }
    }
    /// Points the pen may wobble after tip-down before a tap becomes a drag,
    /// held for 150 ms at most — see `TouchdownGuard`. 0 = off.
    @Published var dragThreshold: Double = SettingKey.dragThreshold.defaultDouble {
        didSet { persist("dragThreshold", dragThreshold) }
    }
    /// Side-button actions that wait for tip contact. Empty: all act while
    /// hovering.
    @Published var requireContact: RequireContactActions = [] {
        didSet { persist("requireContact", requireContact.rawValue) }
    }

    @Published private var tipRaw: String = "" {
        didSet {
            persist("tipBinding", tipRaw)
            _tipBinding = ButtonBinding.decode(tipRaw, orDefault: Self.builtInBinding(.tip, isMouse: isMouse))
        }
    }

    @Published private var eraserRaw: String = "" {
        didSet {
            persist("eraserBinding", eraserRaw)
            _eraserBinding = ButtonBinding.decode(eraserRaw, orDefault: Self.builtInBinding(.eraser, isMouse: isMouse))
        }
    }

    enum ButtonSlot: Equatable {
        case tip, eraser
        /// A side or mouse button, counting from 1.
        case button(Int)
    }

    /// The action a slot has until someone changes it. A mouse's buttons
    /// click left, right, and middle; a pen's lower side button right-clicks.
    static func builtInBinding(_ slot: ButtonSlot, isMouse: Bool) -> ButtonBinding {
        switch slot {
        case .tip: return .leftClick
        case .eraser: return .eraser
        case .button(1): return isMouse ? .leftClick : .rightClick
        case .button(2): return isMouse ? .rightClick : .middleClick
        case .button(3): return isMouse ? .middleClick : .none
        case .button: return .none
        }
    }

    /// The actions as stored. An empty one reads as the tool's built-in
    /// action, so clearing them suits a pen and a mouse sharing one layer.
    struct StoredBindings {
        var tip = "", eraser = "", pen1 = "", pen2 = "", pen3 = "", pen4 = "", pen5 = ""
    }

    var storedBindings: StoredBindings {
        get {
            StoredBindings(tip: tipRaw, eraser: eraserRaw, pen1: pen1Raw, pen2: pen2Raw,
                           pen3: pen3Raw, pen4: pen4Raw, pen5: pen5Raw)
        }
        set {
            // A mouse has neither, and one without a serial would change the pens'.
            if !isMouse { (tipRaw, eraserRaw) = (newValue.tip, newValue.eraser) }
            (pen1Raw, pen2Raw, pen3Raw) = (newValue.pen1, newValue.pen2, newValue.pen3)
            (pen4Raw, pen5Raw) = (newValue.pen4, newValue.pen5)
        }
    }

    private var _tipBinding: ButtonBinding = .leftClick
    private var _eraserBinding: ButtonBinding = .eraser

    var tipBinding: ButtonBinding {
        get { _tipBinding }
        set { tipRaw = newValue.encoded }
    }

    var eraserBinding: ButtonBinding {
        get { _eraserBinding }
        set { eraserRaw = newValue.encoded }
    }

    @Published private var pen1Raw: String = "" {
        didSet {
            persist("penButton1Binding", pen1Raw)
            _pen1Binding = ButtonBinding.decode(pen1Raw, orDefault: Self.builtInBinding(.button(1), isMouse: isMouse))
        }
    }

    @Published private var pen2Raw: String = "" {
        didSet {
            persist("penButton2Binding", pen2Raw)
            _pen2Binding = ButtonBinding.decode(pen2Raw, orDefault: Self.builtInBinding(.button(2), isMouse: isMouse))
        }
    }

    private var _pen1Binding: ButtonBinding = .rightClick
    private var _pen2Binding: ButtonBinding = .middleClick

    var penButton1Binding: ButtonBinding {
        get { _pen1Binding }
        set { pen1Raw = newValue.encoded }
    }

    var penButton2Binding: ButtonBinding {
        get { _pen2Binding }
        set { pen2Raw = newValue.encoded }
    }

    @Published private var pen3Raw: String = "" {
        didSet {
            persist("penButton3Binding", pen3Raw)
            _pen3Binding = ButtonBinding.decode(pen3Raw, orDefault: Self.builtInBinding(.button(3), isMouse: isMouse))
        }
    }

    @Published private var pen4Raw: String = "" {
        didSet {
            persist("penButton4Binding", pen4Raw)
            _pen4Binding = ButtonBinding.decode(pen4Raw, orDefault: Self.builtInBinding(.button(4), isMouse: isMouse))
        }
    }

    @Published private var pen5Raw: String = "" {
        didSet {
            persist("penButton5Binding", pen5Raw)
            _pen5Binding = ButtonBinding.decode(pen5Raw, orDefault: Self.builtInBinding(.button(5), isMouse: isMouse))
        }
    }

    private var _pen3Binding: ButtonBinding = .none
    private var _pen4Binding: ButtonBinding = .none
    private var _pen5Binding: ButtonBinding = .none

    var penButton3Binding: ButtonBinding {
        get { _pen3Binding }
        set { pen3Raw = newValue.encoded }
    }

    var penButton4Binding: ButtonBinding {
        get { _pen4Binding }
        set { pen4Raw = newValue.encoded }
    }

    var penButton5Binding: ButtonBinding {
        get { _pen5Binding }
        set { pen5Raw = newValue.encoded }
    }

    // MARK: - Layer routing

    /// The arrangement this pen reads and writes in. `TabletSettings`
    /// points it at the active profile and the effective app override.
    lazy var arrangement = Arrangement(tablet: fallbackPrefix ?? prefix)

    /// Called after `key` is written to a layer, to keep item lists and Undo
    /// in step. `isFirst` says the layer held no value before.
    var onWritten: ((_ key: String, _ layer: String, _ isFirst: Bool) -> Void)? = nil

    /// A serial pen's ID; the generic pen has none and reads only the layers
    /// shared by every pen.
    private var penID: String? { fallbackPrefix != nil ? toolID : nil }

    private static let buttonKeys: Set<String> = Set([
        SettingKey.penButton1Binding, .penButton2Binding, .penButton3Binding, .penButton4Binding, .penButton5Binding,
    ].map(\.name))

    /// A mouse's button actions are its own. What pens share may hold a side
    /// button's Right Click, which would take over the mouse's left button.
    private func ownsKey(_ key: String) -> Bool { isMouse && toolID != nil && Self.buttonKeys.contains(key) }

    /// Whether `layer` holds this tool's values alone, not ones others read.
    func owns(_ layer: String) -> Bool { toolID.map { layer.hasSuffix(".tool-\($0).") } ?? false }

    /// Where this tool stores its own value for `key` in `layer`, one of the
    /// arrangement's. A pen without a serial shares its layer with every pen.
    func storedKey(_ key: String, in layer: String) -> String {
        let id = ownsKey(key) ? toolID : penID
        return (id.map { Arrangement.penPrefix(in: layer, pen: $0) } ?? layer) + key
    }

    /// Where `key` reads from, highest first.
    private func readPrefixes(_ key: String) -> [String] {
        guard !ownsKey(key) else { return arrangement.chain.map { Arrangement.penPrefix(in: $0, pen: toolID!) } }
        return store.rules.penLayers(for: key, in: arrangement, pen: penID)
    }

    /// Writes `value` where an edit of `key` belongs.
    private func write(_ value: Any, forKey key: String) {
        let layer = store.rules.writeLayer(for: key, in: arrangement, pen: ownsKey(key) ? toolID : penID)
        let isFirst = ud.object(forKey: layer + key) == nil
        store.set(value, forKey: key, at: layer)
        onWritten?(key, layer, isFirst)
    }

    // MARK: - Init

    private let ud = UserDefaults.standard
    private let store = SettingsStore.standard
    var isLoading = false

    /// Set when the last load of `pressureCurve` found data but couldn't parse
    /// it — e.g. this is an older build than whatever wrote it. Blocks
    /// `savePressureCurve()` from clobbering that data. See TabletSettings'
    /// equivalent `*LoadFailed` flags.
    var pressureCurveLoadFailed = false

    /// The tool these settings belong to; nil for the tablet-wide set.
    let toolID: String?

    init(prefix: String, fallbackPrefix: String? = nil, isMouse: Bool = false, toolID: String? = nil) {
        self.toolID = toolID
        self.prefix = prefix
        self.fallbackPrefix = fallbackPrefix
        self.isMouse = isMouse
        reload()
    }

    /// Re-reads all values from UserDefaults (called after storage prefix changes).
    func reload() {
        isLoading = true
        smoothingStrength = loadDouble(.smoothingStrength)
        pressureSmoothingStrength = loadDouble(.pressureSmoothingStrength)
        pressureThreshold = loadDouble(
            SettingKey.pressureThreshold.name, default: Self.deviceDefaultPressureThreshold(prefix: prefix))
        panScrollSpeed = loadDouble(.panScrollSpeed)
        panScrollMomentum = loadBool(.panScrollMomentum)
        panScrollReverse = loadBool(.panScrollReverse)
        mouseRelativeMovement = loadBool(.mouseRelativeMovement)
        mouseSpeed = loadDouble(.mouseSpeed)
        doubleClickTravel = loadDouble(.doubleClickTravel)
        invertRotation = loadBool(.invertRotation)
        relativeCursorMovement = loadBool(.relativeCursorMovement)
        tipUpAssistDelay = loadDouble(.tipUpAssistDelay)
        dragThreshold = loadDouble(.dragThreshold)
        requireContact = RequireContactActions(rawValue: loadInt(.requireContact))
        tipRaw = loadString(.tipBinding)
        eraserRaw = loadString(.eraserBinding)
        pen1Raw = loadString(.penButton1Binding)
        pen2Raw = loadString(.penButton2Binding)
        pen3Raw = loadString(.penButton3Binding)
        pen4Raw = loadString(.penButton4Binding)
        pen5Raw = loadString(.penButton5Binding)
        loadPressureCurve()
        isLoading = false
    }

    // MARK: - Persistence

    /// Where a stored value comes from, in `readPrefixes`' order.
    enum ValueSource: String {
        case appOverride, pen, profile, tablet, builtIn
    }

    /// Which store `key` reads from, for diagnostics.
    func valueSource(_ key: String) -> ValueSource {
        guard let layer = readPrefixes(key).first(where: { ud.string(forKey: $0 + key) != nil })
        else { return .builtIn }
        if layer.contains(".appOverride-") { return .appOverride }
        if layer.contains(".preset-") { return .profile }
        if let toolID, layer.hasSuffix("tool-\(toolID).") { return .pen }
        return .tablet
    }

    /// `key`'s stored action when this build can't read it, so diagnostics
    /// show what the factory default stands in for: its kind, or
    /// "unreadable" when it doesn't decode at all. Nil when nothing's stored.
    func unreadableKind(_ key: String) -> String? {
        guard let raw = freshString(key), !raw.isEmpty else { return nil }
        guard let binding = ButtonBinding.decode(raw) else { return "unreadable" }
        return binding.unrecognizedKindName
    }

    private func freshString(_ key: String) -> String? {
        for layer in readPrefixes(key) {
            if let v = ud.string(forKey: layer + key) { return v }
        }
        return nil
    }

    private func persist(_ key: String, _ value: Any) {
        guard !isLoading else { return }
        write(value, forKey: key)
    }

    /// Factory `pressureThreshold` for whichever device owns `prefix`, read
    /// from the registry (see `TabletSpec.defaultPressureThreshold`).
    ///
    /// Takes the PID back out of the storage prefix rather than threading a
    /// spec through `init`: every prefix is `device-0x{PIDHEX}.` with an
    /// optional instance suffix, and all four construction sites already have
    /// only that string. Returns 0 for the pre-device `"device-default."`
    /// placeholder and for any prefix that doesn't parse, which keeps the
    /// previous behavior for anything unrecognized.
    ///
    /// This is a *default*, not a clamp: it only applies when neither the
    /// tool, the device fallback, nor an app override has stored a value, so
    /// a user who has already set this dial — to zero or anything else —
    /// keeps what they chose.
    static func deviceDefaultPressureThreshold(prefix: String) -> Double {
        guard prefix.hasPrefix("device-0x") else { return 0.0 }
        let afterPrefix = prefix.dropFirst("device-0x".count)
        // Stop at the first "." (legacy) or "#" (instance-suffixed form).
        let hex = afterPrefix.prefix { $0 != "." && $0 != "#" }
        guard let pid = Int(hex, radix: 16) else { return 0.0 }
        return WacomDeviceRegistry.spec(for: pid)?.defaultPressureThreshold ?? 0.0
    }

    private func loadDouble(_ key: String, default d: Double) -> Double {
        guard let layer = readPrefixes(key).first(where: { ud.object(forKey: $0 + key) != nil })
        else { return d }
        return ud.double(forKey: layer + key)
    }

    private func loadBool(_ key: String, default d: Bool) -> Bool {
        guard let layer = readPrefixes(key).first(where: { ud.object(forKey: $0 + key) != nil })
        else { return d }
        return ud.bool(forKey: layer + key)
    }

    private func loadInt(_ key: SettingKey) -> Int {
        guard let layer = readPrefixes(key.name).first(where: { ud.object(forKey: $0 + key.name) != nil })
        else { return key.defaultInt }
        return key.clamped(ud.integer(forKey: layer + key.name))
    }

    private func loadString(_ key: String, default d: String) -> String {
        return freshString(key) ?? d
    }

    private func loadDouble(_ key: SettingKey) -> Double { key.clamped(loadDouble(key.name, default: key.defaultDouble)) }
    private func loadBool(_ key: SettingKey) -> Bool { loadBool(key.name, default: key.defaultBool) }
    private func loadString(_ key: SettingKey) -> String { loadString(key.name, default: key.defaultString) }

    private func savePressureCurve() {
        guard !isLoading else { return }
        guard !pressureCurveLoadFailed else {
            settingsLogger.error("Refusing to save pressureCurve: last load couldn't parse existing data")
            return
        }
        guard let data = try? JSONEncoder().encode(pressureCurve) else { return }
        write(data, forKey: "pressureCurve")
    }

    private func loadPressureCurve() {
        guard let data = store.rules.data(for: "pressureCurve", in: readPrefixes("pressureCurve")) else {
            pressureCurveLoadFailed = false
            pressureCurve = .linear
            return
        }
        guard let curve = try? JSONDecoder().decode(BezierCurve.self, from: data) else {
            // Data exists but this build can't parse it — likely a newer
            // version's format. Don't let a later save clobber it.
            pressureCurveLoadFailed = true
            settingsLogger.error("Tool pressureCurve data exists but failed to decode; blocking overwrite")
            return
        }
        pressureCurveLoadFailed = false
        pressureCurve = curve
    }
}
