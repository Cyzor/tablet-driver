// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import SwiftUI

// Profiles: management and persistence. Their stored state lives on the main
// class body, since extensions can't hold stored properties.
extension TabletSettings {

    // MARK: - Profile management

    /// UserDefaults key prefix for a specific profile's overridden values.
    func profileKeyPrefix(_ profile: Profile) -> String {
        Arrangement.profilePrefix(tablet: devicePrefix, id: profile.id)
    }

    /// Activates `profile` (or pass `nil` to revert to raw device settings)
    /// and republishes all settings values, with the profile's app overrides
    /// shown beside the tablet's own.
    func activate(_ profile: Profile?) {
        activeProfile = profile
        saveActiveProfileID()
        loadAppOverrides()
        configureToolLayers(activeTool)
        reloadAll()
    }

    /// Adds an empty profile and makes it active. It holds nothing yet, so
    /// everything reads from the tablet's own settings until an edit.
    func saveAsProfile(name: String) {
        // The saved list couldn't be read, so it can't be saved either: a
        // profile made now would vanish at relaunch, with every edit made in it.
        guard !profileListLoadFailed else { return }
        let profile = Profile(name: name)
        profiles.append(profile)
        saveProfileList()
        activate(profile)
    }

    /// Adds a copy of `profile`, with everything it holds, below it.
    @discardableResult
    func duplicateProfile(_ profile: Profile) -> Profile? {
        guard !profileListLoadFailed else { return nil }
        let name = String(format: String(localized: "%@ copy", comment: "Name of a duplicated profile"), profile.name)
        let copy = Profile(name: uniqueProfileName(name), overriddenKeys: profile.overriddenKeys)
        let from = profileKeyPrefix(profile), to = profileKeyPrefix(copy)
        for (key, value) in storedValues(withPrefix: from) {
            ud.set(value, forKey: to + key.dropFirst(from.count))
        }
        let index = profiles.firstIndex(where: { $0.id == profile.id }).map { $0 + 1 } ?? profiles.count
        profiles.insert(copy, at: index)
        saveProfileList()
        record(String(localized: "Duplicate Profile", comment: "Undo action name for a preset/profile change"), returning: false) { [weak self] in
            guard let self, let current = self.profiles.first(where: { $0.id == copy.id }) else { return }
            self.deleteProfileRecordingUndo(current)
        }
        return copy
    }

    /// Returns a profile name that doesn't collide with any other profile's
    /// name. If `name` is already taken, appends " (2)", " (3)", etc.
    func uniqueProfileName(_ name: String, excluding id: UUID? = nil) -> String {
        let existing = Set(profiles.filter { $0.id != id }.map(\.name))
        guard existing.contains(name) else { return name }
        var n = 2
        while existing.contains("\(name) (\(n))") { n += 1 }
        return "\(name) (\(n))"
    }

    /// The apps each profile has its own settings for, by profile ID, in the
    /// order of the app bar. Only `activeProfile`'s apps are in `appOverrides`.
    /// As in the bar, the name the tablet's own settings give an app wins.
    func appNamesByProfile() -> [UUID: [String]] {
        guard !profiles.isEmpty else { return [:] }
        let values = storedValues(withPrefix: devicePrefix + "preset-")
        func name(_ app: AppOverride) -> String {
            guard baseOverrideIDs.contains(app.bundleID) else { return app.appName }
            return appOverrides.first { $0.bundleID == app.bundleID }?.appName ?? app.appName
        }
        return profiles.reduce(into: [:]) { names, profile in
            let prefix = profileKeyPrefix(profile)
            guard let data = values[prefix + "_appOverrides"] as? Data,
                  let apps = try? JSONDecoder().decode([AppOverride].self, from: data) else { return }
            names[profile.id] = apps.filter {
                !storedKeyNames(under: Arrangement.overridePrefix(in: prefix, app: $0.bundleID), in: values).isEmpty
            }.map(name)
        }
    }

    /// Renames `profile` to `newName`.
    func renameProfile(_ profile: Profile, to newName: String) {
        guard let idx = profiles.firstIndex(of: profile) else { return }
        profiles[idx].name = newName
        if activeProfile?.id == profile.id { activeProfile?.name = newName }
        saveProfileList()
    }

    /// Deletes `profile` and all its stored values. If it was active, reverts
    /// to device defaults.
    func deleteProfile(_ profile: Profile) {
        for key in storedValues(withPrefix: profileKeyPrefix(profile)).keys { ud.removeObject(forKey: key) }
        profiles.removeAll { $0.id == profile.id }
        saveProfileList()
        if activeProfile?.id == profile.id { activate(nil) }
    }

    /// Deletes `profile` with full undo/redo support. `deleteProfile` itself
    /// registers no undo — it's a low-level primitive reused by import/
    /// save-profile flows that already handle their own undo. This is the
    /// entry point for a user-initiated delete (e.g. the trash button):
    /// snapshots the profile's stored values and its position in the list,
    /// so undo restores it exactly and a subsequent redo deletes it again —
    /// self-recursive, same idiom as everywhere else in this file.
    func deleteProfileRecordingUndo(_ profile: Profile) {
        let snapshot = storedValues(withPrefix: profileKeyPrefix(profile))
        let index = profiles.firstIndex(where: { $0.id == profile.id })
        let wasActive = activeProfile?.id == profile.id

        deleteProfile(profile)

        record(String(localized: "Delete Profile", comment: "Undo action name for a preset/profile change"), returning: false) { [weak self] in
            guard let self else { return }
            let restored = profile
            if let index, index <= self.profiles.count {
                self.profiles.insert(restored, at: index)
            } else {
                self.profiles.append(restored)
            }
            for (key, value) in snapshot { self.ud.set(value, forKey: key) }
            self.saveProfileList()
            if wasActive { self.activate(restored) }
            self.record(String(localized: "Delete Profile", comment: "Undo action name for a preset/profile change"), returning: false) { [weak self] in
                self?.deleteProfileRecordingUndo(restored)
            }
        }
    }

    /// Registers undo for a profile `saveAsProfile` just made active: undo
    /// removes the profile and reactivates `previous`; redo puts the same
    /// profile back, with anything edited in it, and activates it again.
    func recordSaveProfile(_ profile: Profile, previous previousID: UUID?) {
        let name = String(localized: "Save Profile", comment: "Undo action name: creating a new named preset in the Profiles pane")
        record(name, returning: false) { [weak self] in
            guard let self else { return }
            let stored = self.storedValues(withPrefix: self.profileKeyPrefix(profile))
            let current = self.profiles.first(where: { $0.id == profile.id }) ?? profile
            let index = self.profiles.firstIndex(where: { $0.id == profile.id })
            self.deleteProfile(current)
            self.activate(previousID.flatMap { id in self.profiles.first(where: { $0.id == id }) })
            self.record(name, returning: false) { [weak self] in
                guard let self else { return }
                if let index, index <= self.profiles.count {
                    self.profiles.insert(current, at: index)
                } else {
                    self.profiles.append(current)
                }
                for (key, value) in stored { self.ud.set(value, forKey: key) }
                self.saveProfileList()
                self.activate(current)
                self.recordSaveProfile(current, previous: previousID)
            }
        }
    }

    /// Deletes every profile for this tablet under one undo action
    /// (Option-click "Delete All" in the Profiles pane).
    func deleteAllProfilesRecordingUndo() {
        guard !profiles.isEmpty else { return }
        let captured = profiles
        let activeID = activeProfile?.id
        var snapshot: [String: Any] = [:]
        for profile in captured {
            for (key, value) in storedValues(withPrefix: profileKeyPrefix(profile)) {
                snapshot[key] = value
                ud.removeObject(forKey: key)
            }
        }
        profiles = []
        saveProfileList()
        if activeID != nil { activate(nil) }

        let name = String(localized: "Delete All Profiles", comment: "Undo action name: Option-click Delete All in the Profiles pane")
        record(name, returning: false) { [weak self] in
            guard let self else { return }
            for (key, value) in snapshot { self.ud.set(value, forKey: key) }
            self.profiles = captured
            self.saveProfileList()
            if let activeID, let restored = captured.first(where: { $0.id == activeID }) {
                self.activate(restored)
            }
            self.record(name, returning: false) { [weak self] in self?.deleteAllProfilesRecordingUndo() }
        }
    }

    // MARK: - Profile persistence

    private var profileListKey: String { devicePrefix + "_presets" }
    private var activeProfileIDKey: String { devicePrefix + "_activeProfile" }

    func loadProfileList() {
        guard let data = ud.data(forKey: profileListKey) else {
            profileListLoadFailed = false
            profiles = []
            activeProfile = nil
            return
        }
        guard var list = try? JSONDecoder().decode([Profile].self, from: data) else {
            // Data exists but this build can't parse it — likely a newer
            // version's format. Don't let a later save clobber it.
            profileListLoadFailed = true
            settingsLogger.error("Profile list data exists but failed to decode; blocking overwrite")
            profiles = []
            activeProfile = nil
            return
        }
        profileListLoadFailed = false
        // The retired Auto-Switch toggle saved into the selected profile.
        for i in list.indices { list[i].overriddenKeys.remove("autoSwitchEnabled") }
        profiles = list
        if let uuidStr = ud.string(forKey: activeProfileIDKey),
            let uuid = UUID(uuidString: uuidStr),
            let match = list.first(where: { $0.id == uuid })
        {
            activeProfile = match
        } else {
            activeProfile = nil
        }
    }

    func saveProfileList() {
        guard !profileListLoadFailed else {
            settingsLogger.error("Refusing to save profile list: last load couldn't parse existing data")
            return
        }
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        ud.set(data, forKey: profileListKey)
    }

    func saveActiveProfileID() {
        if let id = activeProfile?.id.uuidString {
            ud.set(id, forKey: activeProfileIDKey)
        } else {
            ud.removeObject(forKey: activeProfileIDKey)
        }
    }

    // MARK: - First connection

    /// Whether this tablet has never been given a screen: a pen display that
    /// hasn't connected before, or whose own screen wasn't found.
    var hasNoDisplayMapping: Bool {
        ["proportionalMapping", "targetDisplayIndex"].allSatisfy { ud.object(forKey: devicePrefix + $0) == nil }
    }

    /// Maps a pen display that has no screen yet to its own, once that screen
    /// is there. Its USB often comes up seconds before its picture.
    func mapNewPenDisplay() {
        guard hasNoDisplayMapping, let screen = penDisplayLocator?() else { return }
        applyPenDisplayDefaults(display: screen)
    }

    /// Applies pen-display defaults for the first connection of a pen display:
    /// map to its own screen, with proportional mapping off because the
    /// digitizer covers the screen exactly and correction would add dead zones.
    /// Written to the tablet's own settings, whatever profile or app is active.
    func applyPenDisplayDefaults(display: CGDirectDisplayID) {
        ud.set(false, forKey: devicePrefix + "proportionalMapping")
        if let target = displayTarget(for: display) {
            ud.set(target.index, forKey: devicePrefix + "targetDisplayIndex")
            ud.set(target.uuid, forKey: devicePrefix + "targetDisplayUUID")
        }
        reloadAll()
    }

    /// The UUID of the screen last chosen for the tablet at `prefix`, or "".
    /// It outlasts a switch to Toggle or All Displays.
    func recordedScreen(of prefix: String) -> String {
        ud.string(forKey: prefix + "targetDisplayUUID") ?? ""
    }

    /// Reads everything again after the stored settings changed underneath,
    /// as when importing a configuration or removing the tablet.
    func reloadFromStore() {
        loadProfileList()
        loadAppOverrides()
        configureToolLayers(activeTool)
        reloadAll()
    }
}
