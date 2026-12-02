// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import SwiftUI

// Per-app override management and persistence. The override stored state
// lives on the main class body (Swift class extensions can't hold stored
// properties).
extension TabletSettings {

    // MARK: - App override management

    /// Called by AppWatcher on every app-focus change.
    /// Updates the driver override so the injector applies the right settings.
    ///
    /// The UI editing context (`activeAppOverride`, the chip-bar highlight) is
    /// never touched here — it belongs to the user and must stay exactly as
    /// they left it across app switches. Only `driverOverride` tracks the
    /// frontmost app, and `effectiveOverride` picks between the two: the
    /// chip-bar selection while MockTab is frontmost (so edits preview live),
    /// the frontmost app's override otherwise (so the injector applies the
    /// right values). Values are reloaded only when that effective source
    /// actually changes — including on return to MockTab, which swaps the
    /// published values back to the user's selection.
    func handleAppOverrideActivation(bundleID: String, appName: String) {
        let isSelf = bundleID == (Bundle.main.bundleIdentifier ?? "")
        let previousEffective = effectiveOverride?.bundleID
        isSelfFrontmost = isSelf
        frontmostBundleID = isSelf ? nil : bundleID
        driverOverride = isSelf ? nil : appOverrides.first { $0.bundleID == bundleID }
        guard effectiveOverride?.bundleID != previousEffective else { return }
        configureToolLayers(activeTool)
        reloadAll()
    }

    /// Selects an override by bundle ID for viewing/editing in the UI without
    /// requiring the app to be frontmost.  Pass nil to return to device defaults.
    /// Changes the editing context (chip highlight, persist routing, UI panel values)
    /// but does not affect what the driver applies (driverOverride).
    func selectAppOverride(bundleID: String?) {
        let newOverride = bundleID.flatMap { bid in appOverrides.first { $0.bundleID == bid } }
        guard newOverride?.bundleID != activeAppOverride?.bundleID else { return }
        activeAppOverride = newOverride
        configureToolLayers(activeTool)
        reloadAll()
    }

    /// Selects this device's override for an app chosen in another device's
    /// window, as when a tablet's Buttons pane shows a companion's controls.
    /// Adds an empty override if the app has none, and drops the one it
    /// added last time if that was never edited.
    func followAppOverride(bundleID: String?, appName: String?) {
        guard !appOverridesLoadFailed else { return }
        for id in followedEmptyOverrideIDs where id != bundleID {
            followedEmptyOverrideIDs.remove(id)
            guard appOverrides.first(where: { $0.bundleID == id })?.overriddenKeys.isEmpty == true
            else { continue }
            appOverrides.removeAll { $0.bundleID == id }
            baseOverrideIDs.remove(id)
            profileOverrideIDs.remove(id)
            saveAppOverrides()
        }
        if let bundleID, let appName, !appOverrides.contains(where: { $0.bundleID == bundleID }) {
            appOverrides.append(AppOverride(bundleID: bundleID, appName: appName))
            if activeProfile != nil { profileOverrideIDs.insert(bundleID) } else { baseOverrideIDs.insert(bundleID) }
            saveAppOverrides()
            followedEmptyOverrideIDs.insert(bundleID)
        }
        selectAppOverride(bundleID: bundleID)
    }

    /// Registers the given application as having a per-app override for this device.
    /// Creates an empty override entry; settings modified afterwards are routed to it.
    /// No-ops if the app already has a registered override.
    func addAppOverride(bundleID: String, appName: String) {
        if activeProfile != nil { profileOverrideIDs.insert(bundleID) } else { baseOverrideIDs.insert(bundleID) }
        if !appOverrides.contains(where: { $0.bundleID == bundleID }) {
            appOverrides.append(AppOverride(bundleID: bundleID, appName: appName))
        }
        saveAppOverrides()
        activeAppOverride = appOverrides.first { $0.bundleID == bundleID }
        configureToolLayers(activeTool)
        // No reloadAll needed — the override is empty; values are unchanged.
        record(String(localized: "Add App Override", comment: "Undo action name for an app-override list change on the Devices/pane app-override bar")) { [weak self] in
            self?.removeAppOverride(bundleID: bundleID)
        }
    }

    /// Moves an app override from `source` index to `destination` index.  Registers undo.
    func reorderAppOverrides(from source: Int, to destination: Int) {
        guard source != destination,
            appOverrides.indices.contains(source),
            appOverrides.indices.contains(destination)
        else { return }
        var reordered = appOverrides
        let item = reordered.remove(at: source)
        reordered.insert(item, at: destination)
        appOverrides = reordered
        saveAppOverrides()
        record(String(localized: "Reorder App Override", comment: "Undo action name for an app-override list change on the Devices/pane app-override bar")) { [weak self] in
            self?.reorderAppOverrides(from: destination, to: source)
        }
    }

    /// Renames the override entry for `bundleID`.  Registers undo.
    func renameAppOverride(bundleID: String, to newName: String) {
        guard let idx = appOverrides.firstIndex(where: { $0.bundleID == bundleID }) else { return }
        let oldName = appOverrides[idx].appName
        appOverrides[idx].appName = newName
        if activeAppOverride?.bundleID == bundleID { activeAppOverride?.appName = newName }
        saveAppOverrides()
        record(String(localized: "Rename App Override", comment: "Undo action name for an app-override list change on the Devices/pane app-override bar")) { [weak self] in
            self?.renameAppOverride(bundleID: bundleID, to: oldName)
        }
    }

    /// The current arrangement's layer for `bundleID`'s override.
    func arrangementOverridePrefix(_ bundleID: String) -> String {
        activeProfile.map { profileKeyPrefix($0) + "appOverride-\(bundleID)." }
            ?? "\(devicePrefix)appOverride-\(bundleID)."
    }

    /// Removes the current arrangement's settings for `bundleID`, limited to
    /// `keyScope` when given. The chip stays while the other arrangement (the
    /// base, under a profile) still has an override for the app. One Undo.
    func removeAppOverride(bundleID: String, keyScope: Set<String>? = nil) {
        guard appOverrides.contains(where: { $0.bundleID == bundleID }) else { return }
        let prefix = arrangementOverridePrefix(bundleID)
        let stored = storedValues(withPrefix: prefix)
        let removed = stored.filter { full in
            keyScope.map { scope in storedKeyNames(under: prefix, in: [full.key: full.value]).isSubset(of: scope) } ?? true
        }
        let before = (appOverrides, baseOverrideIDs, profileOverrideIDs)
        for key in removed.keys { ud.removeObject(forKey: key) }
        if removed.count == stored.count {
            if activeProfile != nil { profileOverrideIDs.remove(bundleID) } else { baseOverrideIDs.remove(bundleID) }
        }
        if !baseOverrideIDs.contains(bundleID) && !profileOverrideIDs.contains(bundleID) {
            appOverrides.removeAll { $0.bundleID == bundleID }
            if activeAppOverride?.bundleID == bundleID { activeAppOverride = nil }
        }
        refreshHeldKeys()
        saveAppOverrides()
        configureToolLayers(activeTool)
        reloadAll()

        record(String(localized: "Remove App Override", comment: "Undo action name for an app-override list change on the Devices/pane app-override bar")) { [weak self] in
            guard let self else { return }
            for (key, value) in removed { self.ud.set(value, forKey: key) }
            (self.appOverrides, self.baseOverrideIDs, self.profileOverrideIDs) = before
            self.saveAppOverrides()
            self.reloadAll()
            self.record(String(localized: "Remove App Override", comment: "Undo action name for an app-override list change on the Devices/pane app-override bar")) { [weak self] in
                self?.removeAppOverride(bundleID: bundleID, keyScope: keyScope)
            }
        }
    }

    /// Removes every app override of the current arrangement, under one Undo.
    func removeAllAppOverrides() {
        let ids = activeProfile != nil ? profileOverrideIDs : baseOverrideIDs
        guard !ids.isEmpty else { return }
        let before = (appOverrides, baseOverrideIDs, profileOverrideIDs)
        var removed: [String: Any] = [:]
        for id in ids { removed.merge(storedValues(withPrefix: arrangementOverridePrefix(id))) { a, _ in a } }
        for key in removed.keys { ud.removeObject(forKey: key) }
        if activeProfile != nil { profileOverrideIDs = [] } else { baseOverrideIDs = [] }
        appOverrides.removeAll { !baseOverrideIDs.contains($0.bundleID) && !profileOverrideIDs.contains($0.bundleID) }
        if let a = activeAppOverride, !appOverrides.contains(where: { $0.bundleID == a.bundleID }) { activeAppOverride = nil }
        refreshHeldKeys()
        saveAppOverrides()
        configureToolLayers(activeTool)
        reloadAll()
        let name = String(localized: "Remove All App Overrides", comment: "Undo action name for an app-override list change on the Devices/pane app-override bar")
        record(name) { [weak self] in
            guard let self else { return }
            for (key, value) in removed { self.ud.set(value, forKey: key) }
            (self.appOverrides, self.baseOverrideIDs, self.profileOverrideIDs) = before
            self.saveAppOverrides()
            self.reloadAll()
            self.record(name) { [weak self] in self?.removeAllAppOverrides() }
        }
    }

    /// Imports a per-app override's settings from a backup.
    ///
    /// Unlike profiles (always a fresh UUID, so they can't collide with
    /// existing data), overrides are identified by `bundleID` — importing one
    /// for an app that already has a local override is a genuine identity
    /// collision. Defaults to skipping (keeping the local override
    /// untouched) unless `overwrite` is true. When overwriting, any
    /// previously-overridden keys not present in the imported `values` are
    /// cleared first, so the result matches the imported override exactly
    /// rather than merging stale leftovers. Applies immediately — app
    /// overrides are live, device-wide settings, not profile-scoped — and
    /// respects the `appOverridesLoadFailed` fail-closed guard like every
    /// other override mutation.
    ///
    /// Returns whether the import was applied.
    @discardableResult
    func importAppOverride(
        bundleID: String, appName: String, from values: [String: Any], overwrite: Bool = false
    ) -> Bool {
        guard !appOverridesLoadFailed else { return false }
        let existing = appOverrides.first(where: { $0.bundleID == bundleID })
        guard existing == nil || overwrite else { return false }

        let override = existing ?? AppOverride(bundleID: bundleID, appName: appName)
        let prefix = appOverrideKeyPrefix(override)
        let wasListed = baseOverrideIDs.contains(bundleID)

        // Snapshot the prior state (if any) before mutating, so the import can
        // be undone like every other override mutation in this file.
        var previousValues: [String: Any] = [:]
        let held = storedKeyNames(under: prefix, in: storedValues(withPrefix: prefix))
        for key in held {
            if let v = ud.object(forKey: prefix + key) { previousValues[key] = v }
        }
        let previousOverride = existing

        for key in held.subtracting(values.keys) { ud.removeObject(forKey: prefix + key) }
        for (key, value) in values {
            ud.set(value, forKey: prefix + key)
        }

        var updated = override
        updated.appName = appName
        updated.overriddenKeys = Set(values.keys)
        if let idx = appOverrides.firstIndex(where: { $0.bundleID == bundleID }) {
            appOverrides[idx] = updated
        } else {
            appOverrides.append(updated)
        }
        baseOverrideIDs.insert(bundleID)
        refreshHeldKeys()
        saveAppOverrides()

        if activeAppOverride?.bundleID == bundleID || driverOverride?.bundleID == bundleID {
            reloadAll()
        }

        // Self-recursive so this also redoes: the undo closure ends by
        // re-registering a fresh "Import App Override" that just re-invokes
        // this same function with its original arguments, mirroring
        // `removeAppOverride`'s pattern.
        record(String(localized: "Import App Override", comment: "Undo action name for an app-override list change on the Devices/pane app-override bar")) { [weak self] in
            guard let self else { return }
            if let previousOverride {
                // Restore the prior values, removing any keys the import added
                // that weren't part of the previous override.
                let addedKeys = Set(values.keys).subtracting(previousValues.keys)
                for key in addedKeys { self.ud.removeObject(forKey: prefix + key) }
                for (key, value) in previousValues { self.ud.set(value, forKey: prefix + key) }
                if let idx = self.appOverrides.firstIndex(where: { $0.bundleID == bundleID }) {
                    self.appOverrides[idx] = previousOverride
                }
                if !wasListed { self.baseOverrideIDs.remove(bundleID) }
                self.refreshHeldKeys()
                self.saveAppOverrides()
                if self.activeAppOverride?.bundleID == bundleID || self.driverOverride?.bundleID == bundleID {
                    self.reloadAll()
                }
                self.record(String(localized: "Import App Override", comment: "Undo action name for an app-override list change on the Devices/pane app-override bar")) { [weak self] in
                    self?.importAppOverride(bundleID: bundleID, appName: appName, from: values, overwrite: true)
                }
            } else {
                // Nothing existed before this import — fully remove it.
                // `removeAppOverride` is itself self-recursive, so this
                // delegation already gets real redo for free.
                self.removeAppOverride(bundleID: bundleID)
            }
        }
        return true
    }

    // MARK: - App override persistence

    private var appOverridesKey: String { devicePrefix + "_appOverrides" }

    func appOverrideKeyPrefix(_ override: AppOverride) -> String {
        "\(devicePrefix)appOverride-\(override.bundleID)."
    }

    func saveAppOverrides() {
        guard !appOverridesLoadFailed else {
            settingsLogger.error("Refusing to save app overrides: last load couldn't parse existing data")
            return
        }
        let base = appOverrides.filter { baseOverrideIDs.contains($0.bundleID) }
        if let data = try? JSONEncoder().encode(base) { ud.set(data, forKey: appOverridesKey) }
        if let profile = activeProfile {
            let own = appOverrides.filter { profileOverrideIDs.contains($0.bundleID) }
            if let data = try? JSONEncoder().encode(own) { ud.set(data, forKey: profileKeyPrefix(profile) + "_appOverrides") }
        }
    }

    /// Loads the base's overrides and the active profile's, shown together.
    func loadAppOverrides() {
        func list(_ key: String) -> [AppOverride]? {
            guard let data = ud.data(forKey: key) else { return [] }
            return try? JSONDecoder().decode([AppOverride].self, from: data)
        }
        guard var base = list(appOverridesKey),
              let own = activeProfile.map({ list(profileKeyPrefix($0) + "_appOverrides") }) ?? []
        else {
            appOverridesLoadFailed = true
            settingsLogger.error("App override data exists but failed to decode; blocking overwrite")
            appOverrides = []
            return
        }
        appOverridesLoadFailed = false
        for i in base.indices { base[i].overriddenKeys.remove("autoSwitchEnabled") }
        baseOverrideIDs = Set(base.map(\.bundleID))
        profileOverrideIDs = Set(own.map(\.bundleID))
        appOverrides = base + own.filter { !baseOverrideIDs.contains($0.bundleID) }
        // Keep selections pointing at entries that still exist.
        activeAppOverride = activeAppOverride.flatMap { a in appOverrides.first { $0.bundleID == a.bundleID } }
        driverOverride = frontmostBundleID.flatMap { id in appOverrides.first { $0.bundleID == id } }
        refreshHeldKeys()
    }
}
