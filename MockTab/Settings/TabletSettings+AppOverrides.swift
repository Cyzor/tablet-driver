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
    func handleAppOverrideActivation(bundleID: String) {
        let isSelf = bundleID == (Bundle.main.bundleIdentifier ?? "")
        let previousEffective = effectiveOverride?.bundleID
        isSelfFrontmost = isSelf
        frontmostBundleID = isSelf ? nil : bundleID
        driverOverride = isSelf ? nil : appOverrides.first { $0.bundleID == bundleID }
        guard effectiveOverride?.bundleID != previousEffective else { return }
        configureToolLayers(activeTool)
        reloadAll()
    }

    /// Runs `edit` on the profile and app selected in the window, though
    /// another app may be in front: a menu command can come from a window in
    /// the background, where writes otherwise go to the frontmost app.
    func editingSelection(_ edit: () -> Void) {
        guard !isSelfFrontmost else { return edit() }
        let front = frontmostBundleID ?? ""
        handleAppOverrideActivation(bundleID: Bundle.main.bundleIdentifier ?? "")
        edit()
        handleAppOverrideActivation(bundleID: front)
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
    /// Only selects an app that already has one here: undoing an add removes
    /// the app's settings, which must not reach settings made before it.
    func addAppOverride(bundleID: String, appName: String) {
        if (activeProfile != nil ? profileOverrideIDs : baseOverrideIDs).contains(bundleID) {
            return selectAppOverride(bundleID: bundleID)
        }
        if activeProfile != nil { profileOverrideIDs.insert(bundleID) } else { baseOverrideIDs.insert(bundleID) }
        if !appOverrides.contains(where: { $0.bundleID == bundleID }) {
            appOverrides.append(AppOverride(bundleID: bundleID, appName: appName))
        }
        saveAppOverrides()
        activeAppOverride = appOverrides.first { $0.bundleID == bundleID }
        // Every pen writes to the new app from here on, and values shown for
        // an app selected until now aren't its own.
        reloadAll()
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

    /// The apps among `ids` whose own settings the tablet holds outside the
    /// profile in use, limited to `keyScope` when given. Removing the
    /// profile's settings for them leaves these in effect. With `tool`, only
    /// that pen's or mouse's own settings count, here and below.
    func appsInDeviceDefaults(_ ids: [String], keyScope: Set<String>? = nil, of tool: ToolSettings? = nil) -> [String] {
        guard activeProfile != nil else { return [] }
        return ids.filter { holdsSettings(for: $0, in: devicePrefix, keyScope, of: tool) }
    }

    /// Whether the profile in use has its own settings for any app in `ids`.
    func profileHoldsSettings(forApps ids: [String], keyScope: Set<String>? = nil, of tool: ToolSettings? = nil) -> Bool {
        guard let profile = activeProfile else { return false }
        return ids.contains { holdsSettings(for: $0, in: profileKeyPrefix(profile), keyScope, of: tool) }
    }

    /// Whether `tool` has settings of its own among `keys` for `app`, in the
    /// profile in use or the tablet's own.
    func holdsSettings(forApp app: String, _ keys: Set<String>, of tool: ToolSettings) -> Bool {
        holdsSettings(for: app, in: devicePrefix, keys, of: tool)
            || profileHoldsSettings(forApps: [app], keyScope: keys, of: tool)
    }

    private func holdsSettings(
        for app: String, in layer: String, _ keyScope: Set<String>?, of tool: ToolSettings? = nil
    ) -> Bool {
        if let tool, let keyScope {
            let prefix = Arrangement.overridePrefix(in: layer, app: app)
            return keyScope.contains { ud.object(forKey: tool.storedKey($0, in: prefix)) != nil }
        }
        let held = storedKeyNames(
            under: Arrangement.overridePrefix(in: layer, app: app), in: overrideValues(for: app, in: layer))
        return keyScope.map { !held.isDisjoint(with: $0) } ?? !held.isEmpty
    }

    /// Every value stored for `app` in `layer`, leaving out those of a listed
    /// app whose bundle ID continues this one's, as Chrome Canary's does.
    private func overrideValues(for app: String, in layer: String) -> [String: Any] {
        let longer = appOverrides.map(\.bundleID).filter { $0.hasPrefix(app + ".") }
            .map { Arrangement.overridePrefix(in: layer, app: $0) }
        return storedValues(withPrefix: Arrangement.overridePrefix(in: layer, app: app))
            .filter { value in !longer.contains { value.key.hasPrefix($0) } }
    }

    /// Removes the current arrangement's settings for `bundleID`, limited to
    /// `keyScope` when given, and within it to `tool`'s own. Under a profile
    /// the chip stays while the tablet's own settings hold the app, unless
    /// `fromDeviceDefaults` removes those too. One Undo.
    func removeAppOverride(
        bundleID: String, keyScope: Set<String>? = nil, of tool: ToolSettings? = nil, fromDeviceDefaults: Bool = false
    ) {
        removeAppOverrides(
            [bundleID], keyScope: keyScope, of: tool, fromDeviceDefaults: fromDeviceDefaults,
            actionName: String(localized: "Remove App Override", comment: "Undo action name for an app-override list change on the Devices/pane app-override bar"))
    }

    /// Removes the current arrangement's settings for every app in `ids`,
    /// under one Undo.
    func removeAllAppOverrides(_ ids: [String], fromDeviceDefaults: Bool = false) {
        removeAppOverrides(
            ids, keyScope: nil, fromDeviceDefaults: fromDeviceDefaults,
            actionName: String(localized: "Remove All App Overrides", comment: "Undo action name for an app-override list change on the Devices/pane app-override bar"))
    }

    /// Clears `companion`'s settings for the apps in `ids` just removed here,
    /// in the same Undo. A companion keeps one set for every profile of every
    /// tablet it's used with, so an app any of them still lists keeps its own.
    /// `usesCompanion` tells which tablets those are, by product ID.
    func removeFromCompanion(_ companion: TabletSettings, _ ids: [String], all: Bool, usesCompanion: (Int) -> Bool) {
        let listed = appsListedByTablets(matching: usesCompanion)
        let gone = ids.filter { !listed.contains($0) }
        companion.shareUndo(with: self)
        // Undo and Redo go back to the app each device shows.
        companion.followAppOverride(bundleID: activeAppOverride?.bundleID, appName: activeAppOverride?.appName)
        if all {
            companion.removeAllAppOverrides(gone, fromDeviceDefaults: true)
        } else {
            for id in gone { companion.removeAppOverride(bundleID: id, fromDeviceDefaults: true) }
        }
    }

    /// The apps in the bar of any saved tablet `matching` its product ID, in
    /// any of its profiles.
    private func appsListedByTablets(matching: (Int) -> Bool) -> Set<String> {
        var apps = Set<String>()
        for (key, value) in storedValues(withPrefix: "device-0x") where key.hasSuffix("._appOverrides") {
            let digits = key.dropFirst("device-0x".count).prefix(while: \.isHexDigit)
            guard let productID = Int(digits, radix: 16), matching(productID), let data = value as? Data,
                  let list = try? JSONDecoder().decode([AppOverride].self, from: data) else { continue }
            apps.formUnion(list.map(\.bundleID))
        }
        return apps
    }

    private func removeAppOverrides(
        _ requested: [String], keyScope: Set<String>?, of tool: ToolSettings? = nil, fromDeviceDefaults: Bool,
        actionName: String
    ) {
        let ids = requested.filter { id in appOverrides.contains { $0.bundleID == id } }
        guard !ids.isEmpty else { return }
        let before = (appOverrides, baseOverrideIDs, profileOverrideIDs, followedEmptyOverrideIDs)
        var removed: [String: Any] = [:]
        /// True when the layer holds nothing more for the app.
        func clear(_ app: String, in layer: String) -> Bool {
            let prefix = Arrangement.overridePrefix(in: layer, app: app)
            let stored = overrideValues(for: app, in: layer)
            let own = tool.map { tool in Set((keyScope ?? []).map { tool.storedKey($0, in: prefix) }) }
            let matching = stored.filter { full in
                if let own { return own.contains(full.key) }
                return keyScope.map { scope in storedKeyNames(under: prefix, in: [full.key: full.value]).isSubset(of: scope) } ?? true
            }
            for key in matching.keys { ud.removeObject(forKey: key) }
            removed.merge(matching) { a, _ in a }
            return matching.count == stored.count
        }
        for id in ids {
            if let profile = activeProfile, clear(id, in: profileKeyPrefix(profile)) { profileOverrideIDs.remove(id) }
            if activeProfile == nil || fromDeviceDefaults, clear(id, in: devicePrefix) { baseOverrideIDs.remove(id) }
        }
        appOverrides.removeAll { !baseOverrideIDs.contains($0.bundleID) && !profileOverrideIDs.contains($0.bundleID) }
        if let a = activeAppOverride, !appOverrides.contains(where: { $0.bundleID == a.bundleID }) { activeAppOverride = nil }
        refreshHeldKeys()
        saveAppOverrides()
        configureToolLayers(activeTool)
        reloadAll()

        record(actionName) { [weak self] in
            guard let self else { return }
            for (key, value) in removed { self.ud.set(value, forKey: key) }
            (self.appOverrides, self.baseOverrideIDs, self.profileOverrideIDs, self.followedEmptyOverrideIDs) = before
            self.saveAppOverrides()
            self.reloadAll()
            self.record(actionName) { [weak self] in
                self?.removeAppOverrides(
                    ids, keyScope: keyScope, of: tool, fromDeviceDefaults: fromDeviceDefaults, actionName: actionName)
            }
        }
    }

    // MARK: - App override persistence

    private var appOverridesKey: String { devicePrefix + "_appOverrides" }

    func appOverrideKeyPrefix(_ override: AppOverride) -> String {
        Arrangement.overridePrefix(in: devicePrefix, app: override.bundleID)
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
