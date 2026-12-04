// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab Authors
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import SwiftUI

// The UserDefaults layer: reload, the
// layered-read and write helpers, the pressure-curve and touch-ring-slot
// codecs, reset, and first-run express-key defaults. The backing-store
// stored state lives on the main class body (Swift class extensions can't
// hold stored properties).
extension TabletSettings {

    // MARK: - Reload

    /// Reloads every setting from UserDefaults in the arrangement in effect,
    /// falling back to the defaults in `SettingKey`.
    func reloadAll() {
        isLoading = true
        activeAreaX = loadDouble(.activeAreaX)
        activeAreaY = loadDouble(.activeAreaY)
        activeAreaWidth = loadDouble(.activeAreaWidth)
        activeAreaHeight = loadDouble(.activeAreaHeight)
        proportionalMapping = loadBool(.proportionalMapping)
        parallaxOffsetX = loadDouble(.parallaxOffsetX)
        parallaxOffsetY = loadDouble(.parallaxOffsetY)
        calibrationJSON = loadString(.calibrationJSON)
        tabletOrientation =
            TabletOrientation(rawValue: loadInt(.tabletOrientation)) ?? .landscape
        targetDisplayIndex = loadInt(.targetDisplayIndex)
        // A UUID from a lower layer names some other setting's display, so
        // an index without its own UUID falls back to list position.
        targetDisplayUUID = resolveLayer(for: "targetDisplayUUID") == resolveLayer(for: "targetDisplayIndex")
            ? loadString(.targetDisplayUUID) : ""
        displayRegionX = loadDouble(.displayRegionX)
        displayRegionY = loadDouble(.displayRegionY)
        displayRegionWidth = loadDouble(.displayRegionWidth)
        displayRegionHeight = loadDouble(.displayRegionHeight)
        displayBrightness = loadInt(.displayBrightness)
        displayContrast = loadInt(.displayContrast)
        displayGamma = loadInt(.displayGamma)
        displayColorMode = loadInt(.displayColorMode)
        quickKeysOrientation = loadInt(.quickKeysOrientation)
        quickKeysSleepMinutes = loadInt(.quickKeysSleepMinutes)
        quickKeysOledBrightness = loadInt(.quickKeysOledBrightness)
        wirelessSleepMinutes = loadInt(.wirelessSleepMinutes)
        bezelLEDColor = loadString(.bezelLEDColor)
        toggleDisplayIDs = loadString(.toggleDisplayIDs)
        smoothingStrength = loadDouble(.smoothingStrength)
        doubleClickTravel = loadDouble(.doubleClickTravel)
        pen1Raw = loadString(.penButton1Binding)
        pen2Raw = loadString(.penButton2Binding)
        expressKeyRaw = loadString(.expressKeyBindings)
        bezelButtonRaw = loadString(.bezelButtonBindings)
        touchRingButtonRaw = loadString(.touchRingButtonBinding)
        touchRingButtonRaw2 = loadString(.touchRingButtonBinding2)
        loadTouchRingSlots()
        touchRingActiveSlotIndex = loadInt(.touchRingActiveSlotIndex)
        touchRingActiveSlotIndex2 = loadInt(.touchRingActiveSlotIndex2)
        loadRotaries(controlCount: rotaries.controls.count)
        reverseRingDirection = loadBool(.reverseRingDirection)
        invertRotation = loadBool(.invertRotation)
        penDeadBand = loadInt(.penDeadBand)
        relativeCursorMovement = loadBool(.relativeCursorMovement)
        tipUpAssistDelay = loadDouble(.tipUpAssistDelay)
        dragThreshold = loadDouble(.dragThreshold)
        requireContact = RequireContactActions(rawValue: loadInt(.requireContact))
        pressureSmoothingStrength = loadDouble(.pressureSmoothingStrength)
        touchEnabled = loadBool(.touchEnabled)
        touchSensitivity = loadDouble(.touchSensitivity)
        tapToClick = loadBool(.tapToClick)
        twoFingerRightClick = loadBool(.twoFingerRightClick)
        threeFingerDrag = loadBool(.threeFingerDrag)
        touchOnsetDelayMs = loadDouble(.touchOnsetDelayMs)
        touchTapStabilizationPt = loadDouble(.touchTapStabilizationPt)
        twoFingerScroll = loadBool(.twoFingerScroll)
        reverseScrollDirection = loadBool(.naturalScrolling)
        twoFingerScrollMomentum = loadBool(.twoFingerScrollMomentum)
        pinchZoomEnabled = loadBool(.pinchZoomEnabled)
        rotateEnabled = loadBool(.rotateEnabled)
        touchAreaX = loadDouble(.touchAreaX)
        touchAreaY = loadDouble(.touchAreaY)
        touchAreaWidth = loadDouble(.touchAreaWidth)
        touchAreaHeight = loadDouble(.touchAreaHeight)
        loadPressureCurve()
        seedPanScrollReverse()

        // Every pen reads the current override and profile through its own
        // layers; the injector uses cached tools, not just `activeTool`.
        configureToolLayers(activeTool)
        activeTool.reload()
        for tool in toolCache.values where tool !== activeTool {
            configureToolLayers(tool)
            tool.reload()
        }
        isLoading = false
        migrateTargetDisplayUUID()
    }

    /// Pan View once took its direction from the touch Reverse Direction
    /// setting, so a tablet's first load copies that value into Pan View's
    /// own setting. Writing it either way keeps the two apart from then on.
    func seedPanScrollReverse() {
        guard devicePrefix.hasPrefix("device-0x"),
            ud.object(forKey: devicePrefix + "panScrollReverse") == nil
        else { return }
        ud.set(ud.bool(forKey: devicePrefix + "naturalScrolling"), forKey: devicePrefix + "panScrollReverse")
    }

    /// Records the UUID for a specific-display mapping saved before UUIDs
    /// were. A pen display maps to its own screen when found; anything else
    /// keeps the display at its saved position, which is where it maps today.
    func migrateTargetDisplayUUID() {
        guard targetDisplayIndex > 0, targetDisplayUUID.isEmpty else { return }
        let penDisplay = penDisplayLocator?()
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return }
        let id = penDisplay ?? (targetDisplayIndex <= ids.count ? ids[targetDisplayIndex - 1] : nil)
        guard let id else { return }
        let uuid = CalibrationKey.uuidString(for: id)
        guard CalibrationKey.isReliable(uuid) else { return }
        let index = ids.firstIndex(of: id).map { $0 + 1 } ?? targetDisplayIndex
        // Saved only where the index itself lives on the device; a profile's
        // or override's index is matched afresh on each load instead.
        if resolveLayer(for: "targetDisplayIndex") == devicePrefix {
            ud.set(uuid, forKey: devicePrefix + "targetDisplayUUID")
            ud.set(index, forKey: devicePrefix + "targetDisplayIndex")
        }
        isLoading = true
        (targetDisplayUUID, targetDisplayIndex) = (uuid, index)
        isLoading = false
    }

    // MARK: - Persistence helpers

    /// Saves an edit where the rules put it: facts and app-wide keys on the
    /// tablet itself, everything else in the most specific layer of the
    /// arrangement in effect, so an edit never escapes a profile. Uses
    /// `effectiveOverride` (not the chip-bar selection) because some writes
    /// originate from hardware while another app is frontmost — the
    /// display-toggle express key, the touch-ring mode cycle — and must land
    /// in the frontmost app's override. No-ops while `isLoading` to avoid
    /// echoing values back during reload.
    func persist(_ key: String, _ value: Any) {
        guard !isLoading else { return }
        let layer = store.rules.writeLayer(for: key, in: liveArrangement)
        store.set(value, forKey: key, at: layer)
        noteWritten(key, at: layer)
    }

    /// Keeps the item lists in step with a write: a key written in a profile
    /// or app override joins its list, and an override first written under a
    /// profile joins that profile's list.
    func noteWritten(_ key: String, at layer: String) {
        guard layer != devicePrefix, !layer.hasPrefix(devicePrefix + "tool-") else { return }
        if layer.contains(".appOverride-") { markOverrideKey(key) } else { markProfileKey(key) }
    }

    /// The arrangement in effect: the active profile and the effective app override.
    var liveArrangement: Arrangement { arrangement(override: effectiveOverride, profile: activeProfile) }

    /// The arrangement of `profile` with `override`'s app on this tablet.
    func arrangement(override: AppOverride?, profile: Profile?) -> Arrangement {
        Arrangement(tablet: devicePrefix, profile: profile?.id, app: override?.bundleID)
    }

    /// Records `key` as held by the effective app override, and the override
    /// as belonging to the arrangement in effect.
    func markOverrideKey(_ key: String) {
        guard var override = effectiveOverride else { return }
        let joined = activeProfile != nil
            ? profileOverrideIDs.insert(override.bundleID).inserted
            : baseOverrideIDs.insert(override.bundleID).inserted
        guard joined || !override.overriddenKeys.contains(key) else { return }
        override.overriddenKeys.insert(key)
        if activeAppOverride?.bundleID == override.bundleID { activeAppOverride = override }
        if driverOverride?.bundleID == override.bundleID { driverOverride = override }
        if let idx = appOverrides.firstIndex(where: { $0.bundleID == override.bundleID }) {
            appOverrides[idx] = override
        }
        saveAppOverrides()
    }

    /// Records `key` as held by the active profile.
    func markProfileKey(_ key: String) {
        guard var preset = activeProfile, !preset.overriddenKeys.contains(key) else { return }
        preset.overriddenKeys.insert(key)
        activeProfile = preset
        if let idx = profiles.firstIndex(where: { $0.id == preset.id }) {
            profiles[idx] = preset
        }
        saveProfileList()
    }

    /// Points a pen at the arrangement in effect, with a callback that keeps
    /// the item lists in step with what it writes.
    func configureToolLayers(_ tool: ToolSettings) {
        tool.arrangement = liveArrangement
        tool.onWritten = { [weak self] key, layer in self?.noteWritten(key, at: layer) }
    }

    // MARK: - Load helpers

    /// Returns the UserDefaults key prefix of the layer `key` reads from in
    /// the arrangement in effect, or `nil` if no layer stores it (the caller
    /// substitutes the catalog's default). "" signals the bare key, which
    /// only the app-wide keys read. All `load*` helpers below go through
    /// this function; the rules live in `SettingsRules`.
    private func resolveLayer(for key: String) -> String? {
        resolveLayer(for: key, override: effectiveOverride, profile: activeProfile)
    }

    /// `resolveLayer(for:)` for any app override and profile, not only the
    /// live ones: where `key` reads from in that arrangement.
    func resolveLayer(for key: String, override: AppOverride?, profile: Profile?) -> String? {
        store.rules.layer(for: key, in: arrangement(override: override, profile: profile))
    }

    private func loadDouble(_ key: String, default d: Double) -> Double {
        guard let prefix = resolveLayer(for: key) else { return d }
        return ud.double(forKey: prefix + key)
    }

    private func loadBool(_ key: String, default d: Bool) -> Bool {
        guard let prefix = resolveLayer(for: key) else { return d }
        return ud.bool(forKey: prefix + key)
    }

    private func loadInt(_ key: String, default d: Int) -> Int {
        guard let prefix = resolveLayer(for: key) else { return d }
        return ud.integer(forKey: prefix + key)
    }

    private func loadString(_ key: String, default d: String) -> String {
        guard let prefix = resolveLayer(for: key) else { return d }
        return ud.string(forKey: prefix + key) ?? d
    }

    // The catalog's default and range for `key`; see `SettingKey`.
    private func loadDouble(_ key: SettingKey) -> Double { key.clamped(loadDouble(key.name, default: key.defaultDouble)) }
    private func loadInt(_ key: SettingKey) -> Int { key.clamped(loadInt(key.name, default: key.defaultInt)) }
    private func loadBool(_ key: SettingKey) -> Bool { loadBool(key.name, default: key.defaultBool) }
    private func loadString(_ key: SettingKey) -> String { loadString(key.name, default: key.defaultString) }

    // MARK: - Pressure curve persistence

    func savePressureCurve() {
        guard !isLoading else { return }
        guard !pressureCurveLoadFailed else {
            settingsLogger.error("Refusing to save pressureCurve: last load couldn't parse existing data")
            return
        }
        guard let data = try? JSONEncoder().encode(pressureCurve) else { return }
        persist("pressureCurve", data)
    }

    private func loadPressureCurve() {
        guard let data = store.rules.data(for: "pressureCurve", in: liveArrangement.chain) else {
            pressureCurveLoadFailed = false
            // No layer has one: the default, not whatever the last context held.
            pressureCurve = .linear
            return
        }
        guard let curve = try? JSONDecoder().decode(BezierCurve.self, from: data) else {
            // Data exists but this build can't parse it — likely a newer
            // version's format. Don't let a later save clobber it.
            pressureCurveLoadFailed = true
            settingsLogger.error("pressureCurve data exists but failed to decode; blocking overwrite")
            return
        }
        pressureCurveLoadFailed = false
        pressureCurve = curve
    }

    // MARK: - Touch Ring Slot persistence

    /// Saves touchRingSlots using the same override/profile/device prefix logic as other fields.
    func saveTouchRingSlots() {
        guard !isLoading else { return }
        guard !touchRingSlotsLoadFailed else {
            settingsLogger.error("Refusing to save touchRingSlots: last load couldn't parse existing data")
            return
        }
        guard let data = try? JSONEncoder().encode(touchRingSlots) else { return }
        persist("touchRingSlotsJSON", data)
    }

    // MARK: - Per-dial persistence

    /// Saves `rotaries` using the same override/profile/device prefix logic as
    /// `saveTouchRingSlots`.
    func saveRotaries() {
        guard !isLoading, !isApplyingRotaryCapability else { return }
        guard !rotariesLoadFailed else {
            settingsLogger.error("Refusing to save rotaries: last load couldn't parse existing data")
            return
        }
        guard let data = try? JSONEncoder().encode(rotaries) else { return }
        persist("rotariesJSON", data)
    }

    /// Loads `rotaries` from the most specific level that stores ring modes,
    /// or defaults. Where that level has only the shared `touchRingSlots`
    /// (a touch-ring tablet set up before its rings went independent), every
    /// control starts as a copy of it. Nothing is written until an edit.
    func loadRotaries(controlCount: Int) {
        let (prefix, seedFromShared) = rotariesLayer(override: effectiveOverride, profile: activeProfile)
        let data = ud.data(forKey: prefix + "rotariesJSON")

        let wasIndependent = rotaries.controlsAreIndependent
        var loaded: RotarySet
        if let data {
            guard let stored = try? JSONDecoder().decode(RotarySet.self, from: data) else {
                rotariesLoadFailed = true
                settingsLogger.error("rotariesJSON data exists but failed to decode; blocking overwrite")
                isApplyingRotaryCapability = true
                rotaries = RotarySet(controls: [RotaryConfig()], controlsAreIndependent: wasIndependent)
                isApplyingRotaryCapability = false
                return
            }
            loaded = stored
        } else if seedFromShared {
            loaded = RotarySet(controls: [
                RotaryConfig(slots: touchRingSlots, activeSlotIndex: touchRingActiveSlotIndex),
            ])
        } else {
            loaded = RotarySet(controls: [RotaryConfig(slots: defaultRingSlots)])
        }
        rotariesLoadFailed = false
        loaded.controlsAreIndependent = wasIndependent
        loaded.resize(to: controlCount)
        isApplyingRotaryCapability = true
        rotaries = loaded
        isApplyingRotaryCapability = false
    }

    /// The level `loadRotaries` reads in a context, and whether that level has
    /// only the shared ring modes to start both controls from.
    func rotariesLayer(override: AppOverride?, profile: Profile?) -> (prefix: String, seedsFromShared: Bool) {
        let layer = store.rules.rotariesLayer(in: arrangement(override: override, profile: profile),
                                              seedsFromShared: rotariesSeedFromSharedModes)
        return (layer.prefix, layer.seeds)
    }

    /// Applies the tablet's rotary layout at connect time and reloads under
    /// it; the stored blob's device prefix isn't known any earlier.
    /// `seedFromSharedModes` is for touch-ring tablets, whose modes used to
    /// live in `touchRingSlots`.
    func applyRotaryHardware(
        controlCount: Int, independent: Bool, seedFromSharedModes: Bool,
        defaultSlots: [ControlSlot] = ControlSlot.defaults
    ) {
        controlsAreIndependent = independent
        rotariesSeedFromSharedModes = seedFromSharedModes
        defaultRingSlots = defaultSlots
        loadRotaries(controlCount: max(1, controlCount))
    }

    /// The level `loadTouchRingSlots` reads in a context.
    func touchRingSlotsLayer(override: AppOverride?, profile: Profile?) -> String {
        store.rules.ringSlotsLayer(in: arrangement(override: override, profile: profile))
    }

    /// Loads touchRingSlots from the override, profile, or device layer.
    private func loadTouchRingSlots() {
        let data = ud.data(forKey: touchRingSlotsLayer(override: effectiveOverride, profile: activeProfile)
                                   + "touchRingSlotsJSON")

        if let data {
            guard let slots = try? JSONDecoder().decode([ControlSlot].self, from: data) else {
                // Data exists but this build can't parse it — likely a newer
                // version's format. Don't let a later save clobber it.
                touchRingSlotsLoadFailed = true
                settingsLogger.error("touchRingSlotsJSON data exists but failed to decode; blocking overwrite")
                touchRingSlots = ControlSlot.defaults
                return
            }
            touchRingSlotsLoadFailed = false
            touchRingSlots = slots
            return
        }
        touchRingSlotsLoadFailed = false
        touchRingSlots = ControlSlot.defaults
    }

    // MARK: - Reset

    func resetToDefaults() {
        activeAreaX = 0
        activeAreaY = 0
        activeAreaWidth = 1
        activeAreaHeight = 1
        proportionalMapping = true
        parallaxOffsetX = 0
        parallaxOffsetY = 0
        calibrationJSON = ""
        tabletOrientation = .landscape
        targetDisplayIndex = 0
        targetDisplayUUID = ""
        displayRegionX = 0
        displayRegionY = 0
        displayRegionWidth = 1
        displayRegionHeight = 1
        toggleDisplayIDs = ""
        pressureCurve = .linear
        smoothingStrength = 0.0
        doubleClickTravel = SettingKey.doubleClickTravel.defaultDouble
        pen1Raw = ""
        pen2Raw = ""
        expressKeyRaw = ""
        bezelButtonRaw = ""
        touchRingButtonRaw = ""
        touchRingButtonRaw2 = ""
        touchRingSlots = ControlSlot.defaults
        touchRingActiveSlotIndex = 0
        touchRingActiveSlotIndex2 = 0
        rotaries = rotaries.resetToDefaults(slots: defaultRingSlots)
    }

    // MARK: - First-run defaults

    /// Writes the default ExpressKey bindings to the device layer if it holds none. Never through `persist()`, which
    /// would put them in an active profile or app override; those keep their
    /// own bindings, and the live value changes only when no layer has one.
    func applyExpressKeyDefaults(vendorID: Int = 0x056A, splitPad: Bool = false, modeKeys: [Int: ButtonBinding] = [:]) {
        let key = "expressKeyBindings"
        guard ud.string(forKey: devicePrefix + key) == nil else { return }
        let showsDefaults = resolveLayer(for: key) == nil
        let wasLoading = isLoading
        isLoading = true
        let live = expressKeyRaw
        expressKeyBindings = Self.defaultExpressKeyBindings(vendorID: vendorID, splitPad: splitPad, modeKeys: modeKeys)
        ud.set(expressKeyRaw, forKey: devicePrefix + key)
        if !showsDefaults { expressKeyRaw = live }
        isLoading = wasLoading
    }

    /// Default ExpressKey bindings, 16 entries; 8-key tablets use the first
    /// eight. Keys 1–4 hold ⌘ ⌥ ⌃ ⇧, and 9–12 repeat them for the right
    /// side of a two-sided pad. On the Cintiq 24HD (`splitPad`), each side's
    /// first three keys pick that ring's modes instead. A Quick Keys' index 8
    /// is its mode button, so it stays unbound there. `modeKeys` replaces
    /// keys that pick a ring mode, from `TabletControlMap.modeKeyDefaults`.
    ///
    /// Shared by first-run defaults and the Buttons pane's reset.
    static func defaultExpressKeyBindings(
        vendorID: Int = 0x056A, splitPad: Bool = false, modeKeys: [Int: ButtonBinding] = [:]
    ) -> [ButtonBinding] {
        if splitPad {
            // Cintiq 24HD: each side's first three keys pick that ring's modes.
            let left = (0..<3).map { ButtonBinding(kind: .ringSelectSlot, keyCode: UInt16($0)) }
            let right = (0..<3).map { ButtonBinding(kind: .ringSelectSlot2, keyCode: UInt16($0)) }
            let rest = [ButtonBinding](repeating: .none, count: 5)
            return left + rest + right + rest
        }
        var bindings = [
            ButtonBinding(modifierOnly: .command),  // 0  left key 1 → ⌘
            ButtonBinding(modifierOnly: .option),  // 1  left key 2 → ⌥
            ButtonBinding(modifierOnly: .control),  // 2  left key 3 → ⌃
            ButtonBinding(modifierOnly: .shift),  // 3  left key 4 → ⇧
            .none, .none, .none, .none,  // 4–7 left keys 5–8
            vendorID == 0x28BD ? .none : ButtonBinding(modifierOnly: .command),  // 8
            ButtonBinding(modifierOnly: .option),  // 9  right key 2 (mirror) → ⌥
            ButtonBinding(modifierOnly: .control),  // 10 right key 3 (mirror) → ⌃
            ButtonBinding(modifierOnly: .shift),  // 11 right key 4 (mirror) → ⇧
            .none, .none, .none, .none,  // 12–15 right keys 5–8
        ]
        for (index, binding) in modeKeys where bindings.indices.contains(index) { bindings[index] = binding }
        return bindings
    }
}
