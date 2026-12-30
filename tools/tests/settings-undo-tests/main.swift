// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

// Undo after switching profiles or apps. The real `TabletSettings` returns to
// where an edit was made before reverting it. Each check reads the stored
// layers, not the values shown. Also menu commands in a background window.

import AppKit
import Foundation
import TabletKit

typealias Profile = TabletSettings.Profile

let ud = UserDefaults.standard
let domain = ProcessInfo.processInfo.processName
let app = "com.example.paint"
let ownID = Bundle.main.bundleIdentifier ?? ""

/// The pen in use's Drag Threshold. With no pen seen, that's the tablet's own.
extension TabletSettings {
    var dragThreshold: Double {
        get { activeTool.dragThreshold }
        set { activeTool.dragThreshold = newValue }
    }
}

@MainActor func fresh(_ productID: Int = 0x0357, clearing: Bool = true) -> TabletSettings {
    if clearing { ud.removePersistentDomain(forName: domain) }
    let s = TabletSettings(productID: productID)
    s.handleAppOverrideActivation(bundleID: ownID)
    return s
}

/// Ends the undo group, as the end of an event does.
@MainActor func endEvent() { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }

/// Closes the setup as an edit of its own, as if saved in an earlier session.
@MainActor func startRecording(_ all: TabletSettings...) {
    for s in all { s.record("Setup") {} }
    endEvent(); all[0].undoManager!.removeAllActions()
}
@MainActor func undo(_ s: TabletSettings) { endEvent(); s.undoManager!.undo(); endEvent() }
@MainActor func redo(_ s: TabletSettings) { endEvent(); s.undoManager!.redo(); endEvent() }

@MainActor func stored(
    _ s: TabletSettings, _ profile: Profile?, app: String? = nil, pen: String? = nil, _ key: String = "dragThreshold"
) -> Double? {
    var layer = Arrangement(tablet: s.devicePrefix, profile: profile?.id, app: app).writeLayer
    if let pen { layer = Arrangement.penPrefix(in: layer, pen: pen) }
    return ud.object(forKey: layer + key) as? Double
}

@MainActor func twoProfiles(_ s: TabletSettings) -> (a: Profile, b: Profile) {
    s.saveAsProfile(name: "A"); let a = s.activeProfile!
    s.saveAsProfile(name: "B"); return (a, s.activeProfile!)
}

@MainActor func select(_ s: TabletSettings, _ profile: Profile?) { s.activate(s.profiles.first { $0.id == profile?.id }) }

@MainActor func edit(_ s: TabletSettings, to value: Double) {
    let old = s.dragThreshold
    s.dragThreshold = value
    s.recordToggle("Drag Threshold", from: old, to: value) { s.dragThreshold = $0 }
    endEvent()
}

MainActor.assumeIsolated {
    // 1. An edit in one profile, undone from another, then redone.
    do {
        let s = fresh(), (a, b) = twoProfiles(s)
        s.dragThreshold = 7; select(s, a); s.dragThreshold = 2; startRecording(s)
        edit(s, to: 9)
        select(s, b); undo(s)
        expectEqual(stored(s, a), 2, "undo reverts the profile that was edited")
        expectEqual(stored(s, b), 7, "undo leaves the other profile alone")
        expectEqual(s.activeProfile?.id, a.id, "undo shows the edited profile")
        select(s, b); redo(s)
        expectEqual(stored(s, a), 9, "redo returns to the edited profile")
        expectEqual(stored(s, b), 7, "redo leaves the other profile alone")
        select(s, nil); undo(s)
        expectEqual(stored(s, a), 2, "a second undo from no profile")
        expectEqual(stored(s, nil), nil, "the tablet's own settings stay out of it")
    }

    // 2. Without a switch, undo and redo as before, selecting nothing new.
    do {
        let s = fresh(), (a, _) = twoProfiles(s)
        select(s, a); s.dragThreshold = 2; startRecording(s)
        edit(s, to: 5); edit(s, to: 9)
        undo(s); expectEqual(stored(s, a), 5, "one undo, one edit")
        undo(s); expectEqual(stored(s, a), 2, "two undos")
        redo(s); redo(s); expectEqual(stored(s, a), 9, "two redos")
        expect(!s.undoManager!.canRedo && s.undoManager!.canUndo, "no extra steps appear")
    }

    // 3. An app's settings, undone from Global, and the reverse.
    do {
        let s = fresh()
        s.dragThreshold = 5; s.addAppOverride(bundleID: app, appName: "Paint"); s.dragThreshold = 2; startRecording(s)
        edit(s, to: 9)
        s.selectAppOverride(bundleID: nil); undo(s)
        expectEqual(stored(s, nil, app: app), 2, "undo reverts the app's setting")
        expectEqual(stored(s, nil), 5, "Global stays")
        expectEqual(s.activeAppOverride?.bundleID, app, "undo selects the app")
        s.selectAppOverride(bundleID: nil); startRecording(s)
        edit(s, to: 8); s.selectAppOverride(bundleID: app); undo(s)
        expectEqual(stored(s, nil), 5, "undo reverts Global")
        expectEqual(stored(s, nil, app: app), 2, "the app stays")
    }

    // 4. A pen's own setting, with and without another pen in between.
    for swapsPens in [false, true] {
        let s = fresh(), (a, b) = twoProfiles(s)
        let pen = s.toolSettings(forID: "0xA")
        s.activeTool = pen
        pen.smoothingStrength = 0.75; select(s, a); pen.smoothingStrength = 0.25; startRecording(s)
        pen.smoothingStrength = 1
        s.recordToggle("Steadiness", from: 0.25, to: 1) { pen.smoothingStrength = $0 }
        endEvent()
        select(s, b)
        if swapsPens { s.activeTool = s.toolSettings(forID: "0xB") }
        undo(s)
        let note = swapsPens ? " after a pen swap" : ""
        expectEqual(stored(s, a, pen: "0xA", "smoothingStrength"), 0.25, "the pen's setting reverts in its profile" + note)
        expectEqual(stored(s, b, pen: "0xA", "smoothingStrength"), 0.75, "the pen keeps its other profile's" + note)
    }

    // 5. Adding an app in one profile, undone from another that has it too.
    do {
        let s = fresh(), (a, b) = twoProfiles(s)
        s.addAppOverride(bundleID: app, appName: "Paint"); s.dragThreshold = 7
        select(s, a); s.selectAppOverride(bundleID: nil); startRecording(s)
        s.addAppOverride(bundleID: app, appName: "Paint"); endEvent()
        select(s, b); undo(s)
        expectEqual(stored(s, b, app: app), 7, "undoing Add keeps the other profile's settings for the app")
    }

    // 6. Removing an app, undone from another profile.
    do {
        let s = fresh(), (a, b) = twoProfiles(s)
        select(s, a); s.addAppOverride(bundleID: app, appName: "Paint"); s.dragThreshold = 3; startRecording(s)
        s.removeAppOverride(bundleID: app); endEvent()
        select(s, b); undo(s)
        expectEqual(stored(s, a, app: app), 3, "undoing Remove restores the settings")
        select(s, b); expect(!s.appOverrides.contains { $0.bundleID == app }, "the other profile doesn't gain the app")
        select(s, a); expect(s.appOverrides.contains { $0.bundleID == app }, "its own profile lists the app again")
    }

    // 6b. Removing an app the tablet's own settings hold, under a profile.
    do {
        let s = fresh()
        s.dragThreshold = 1
        s.addAppOverride(bundleID: app, appName: "Paint"); s.dragThreshold = 3; s.touchSensitivity = 1.5
        s.selectAppOverride(bundleID: nil)
        expect(s.appsInDeviceDefaults([app]).isEmpty, "with no profile, Remove needs no question")
        let (a, b) = twoProfiles(s)
        select(s, a); startRecording(s)
        expectEqual(s.appsInDeviceDefaults([app, "com.example.other"]), [app], "under a profile, the tablet's settings hold the app")
        expect(s.appsInDeviceDefaults([app], keyScope: ["smoothingStrength"]).isEmpty, "but not this pane's")
        expect(!s.profileHoldsSettings(forApps: [app]), "the profile has none of its own")
        s.removeAppOverride(bundleID: app); endEvent()
        expect(s.appOverrides.contains { $0.bundleID == app }, "removing it from the profile alone leaves the chip")

        s.removeAppOverride(bundleID: app, keyScope: ["dragThreshold"], fromDeviceDefaults: true); endEvent()
        expectEqual(stored(s, nil, app: app), nil, "a pane's reset reaches Device Defaults")
        expectEqual(stored(s, nil, app: app, "touchSensitivity"), 1.5, "other panes' settings stay")
        expect(s.appOverrides.contains { $0.bundleID == app }, "and so does the chip")
        undo(s); expectEqual(stored(s, nil, app: app), 3, "undo restores it")

        s.selectAppOverride(bundleID: app); s.dragThreshold = 7; startRecording(s)
        expect(s.profileHoldsSettings(forApps: [app]), "now the profile has its own")
        s.removeAppOverride(bundleID: app, fromDeviceDefaults: true); endEvent()
        expect(stored(s, nil, app: app) == nil && stored(s, a, app: app) == nil, "removing it everywhere clears both")
        expect(!s.appOverrides.contains { $0.bundleID == app } && s.activeAppOverride == nil, "the chip goes")
        expectEqual(stored(s, nil), 1, "Global stays")
        select(s, b); expect(!s.appOverrides.contains { $0.bundleID == app }, "the other profile no longer lists it")
        undo(s)
        expect(stored(s, nil, app: app) == 3 && stored(s, a, app: app) == 7, "one undo restores both")
        redo(s)
        expect(stored(s, nil, app: app) == nil && stored(s, a, app: app) == nil, "redo removes both again")
    }

    // 6b'. An app whose bundle ID continues another's keeps its settings.
    do {
        let s = fresh(), canary = app + ".canary"
        s.addAppOverride(bundleID: canary, appName: "Canary"); s.dragThreshold = 6; s.selectAppOverride(bundleID: nil)
        let (a, _) = twoProfiles(s)
        select(s, a); s.addAppOverride(bundleID: app, appName: "Paint"); s.dragThreshold = 3; startRecording(s)
        expect(s.appsInDeviceDefaults([app]).isEmpty, "the longer ID's settings aren't taken for the shorter one's")
        s.removeAppOverride(bundleID: app, fromDeviceDefaults: true); endEvent()
        expect(!s.appOverrides.contains { $0.bundleID == app }, "the app goes")
        expectEqual(stored(s, nil, app: canary), 6, "the other app's settings stay")
    }

    // 6c. Remove All, with a companion that has an app of its own besides.
    do {
        let s = fresh(), keys = fresh(0x5202, clearing: false)
        keys.addAppOverride(bundleID: "com.example.own", appName: "Own"); keys.dragThreshold = 6
        keys.shareUndo(with: s)
        for (id, value) in [(app, 3.0), ("com.example.draw", 4)] {
            s.addAppOverride(bundleID: id, appName: id); s.dragThreshold = value
            keys.followAppOverride(bundleID: id, appName: id); keys.dragThreshold = value + 10
        }
        s.selectAppOverride(bundleID: nil); keys.followAppOverride(bundleID: nil, appName: nil); startRecording(s, keys)
        let ids = s.appOverrides.map(\.bundleID)
        s.removeAllAppOverrides(ids, fromDeviceDefaults: true)
        s.removeFromCompanion(keys, ids, all: true) { $0 == 0x0357 }; endEvent()
        expect(s.appOverrides.isEmpty, "every chip goes")
        expectEqual(keys.appOverrides.map(\.bundleID), ["com.example.own"], "the companion keeps only the app the tablet doesn't list")
        expect(stored(keys, nil, app: app) == nil, "its settings for the others go")
        undo(s)
        expect(stored(s, nil, app: app) == 3 && stored(keys, nil, app: app) == 13, "one undo restores both devices")
        expectEqual(keys.appOverrides.count, 3, "with the companion's apps")
    }

    // 6d. The companion's settings for an app stay while another profile, or
    // another tablet used with it, lists the app.
    do {
        let s = fresh(), other = fresh(0x0358, clearing: false), keys = fresh(0x5202, clearing: false)
        let (a, b) = twoProfiles(s)
        let remove = {
            s.removeAppOverride(bundleID: app, fromDeviceDefaults: true)
            s.removeFromCompanion(keys, [app], all: false) { $0 != 0x5202 }; endEvent()
        }
        keys.shareUndo(with: s)
        keys.followAppOverride(bundleID: app, appName: "Paint"); keys.dragThreshold = 9
        for profile in [a, b] { select(s, profile); s.addAppOverride(bundleID: app, appName: "Paint"); s.dragThreshold = 3 }
        other.addAppOverride(bundleID: app, appName: "Paint"); startRecording(s, keys, other)
        remove(); expectEqual(stored(keys, nil, app: app), 9, "they stay while the other profile lists it")
        select(s, a); remove()
        expect(!s.appOverrides.contains { $0.bundleID == app }, "the tablet's last chip goes")
        expectEqual(stored(keys, nil, app: app), 9, "they stay while the other tablet lists it")
        other.removeAppOverride(bundleID: app); s.addAppOverride(bundleID: app, appName: "Paint"); s.dragThreshold = 4
        s.selectAppOverride(bundleID: nil); startRecording(s, keys, other)
        remove(); expectEqual(stored(keys, nil, app: app), nil, "and go once nothing does")
        undo(s); expect(stored(keys, nil, app: app) == 9 && stored(s, a, app: app) == 4, "one undo restores both")
    }

    // 6e. Undo and Redo of a removal keep the selection, and a companion that
    // only followed the app isn't left with an entry for it.
    do {
        let s = fresh(), keys = fresh(0x5202, clearing: false), draw = "com.example.draw"
        for id in [app, draw] { s.addAppOverride(bundleID: id, appName: id); s.dragThreshold = 3 }
        keys.shareUndo(with: s); keys.followAppOverride(bundleID: app, appName: app); keys.dragThreshold = 9
        keys.followAppOverride(bundleID: nil, appName: nil); startRecording(s, keys)
        s.removeAppOverride(bundleID: app, fromDeviceDefaults: true)
        s.removeFromCompanion(keys, [app], all: false) { $0 == 0x0357 }
        undo(s); expectEqual(s.activeAppOverride?.bundleID, draw, "undo keeps the selected app")
        redo(s); expectEqual(s.activeAppOverride?.bundleID, draw, "and so does redo")
        expect(stored(s, nil, app: app) == nil && stored(keys, nil, app: app) == nil, "which removes both again")
        keys.followAppOverride(bundleID: draw, appName: draw); startRecording(s, keys)
        s.removeAppOverride(bundleID: draw, fromDeviceDefaults: true)
        s.removeFromCompanion(keys, [draw], all: false) { $0 == 0x0357 }
        undo(s); keys.followAppOverride(bundleID: draw, appName: draw); keys.followAppOverride(bundleID: nil, appName: nil)
        expect(!keys.appOverrides.contains { $0.bundleID == draw }, "an entry added only to follow doesn't stay")
    }

    // 7. What every profile shares reverts without a switch.
    do {
        let s = fresh(), (a, b) = twoProfiles(s)
        select(s, a); s.parallaxOffsetX = 1; startRecording(s)
        s.parallaxOffsetX = 4
        s.recordToggle("Offset", from: 1, to: 4, returning: false) { s.parallaxOffsetX = $0 }
        endEvent(); select(s, b); undo(s)
        expectEqual(stored(s, nil, "parallaxOffsetX"), 1, "a shared setting reverts")
        expectEqual(s.activeProfile?.id, b.id, "the profile stays selected")
    }

    // 8. Quick Keys in the tablet's window: both devices show the same app.
    do {
        let s = fresh(), keys = fresh(0x5202, clearing: false)
        keys.shareUndo(with: s)
        keys.dragThreshold = 5
        s.addAppOverride(bundleID: app, appName: "Paint"); keys.followAppOverride(bundleID: app, appName: "Paint")
        keys.dragThreshold = 2; startRecording(s, keys)
        edit(keys, to: 9)
        s.selectAppOverride(bundleID: nil); keys.followAppOverride(bundleID: nil, appName: nil); undo(s)
        expectEqual(stored(keys, nil, app: app), 2, "the companion's app setting reverts")
        expectEqual(stored(keys, nil), 5, "the companion's Global stays")
        expectEqual(s.activeAppOverride?.bundleID, app, "the tablet selects the app")
        expectEqual(keys.activeAppOverride?.bundleID, app, "the companion does too")
    }

    // 8b. The Buttons pane has the companion follow its chip after each undo.
    // Undo alone can leave the companion elsewhere: reset of an app's buttons
    // on both devices, then an app whose chip only another profile has.
    do {
        let s = fresh(), keys = fresh(0x5202, clearing: false)
        keys.shareUndo(with: s)
        let follow = { keys.followAppOverride(bundleID: s.activeAppOverride?.bundleID, appName: s.activeAppOverride?.appName) }
        let watch = NotificationCenter.default.addObserver(
            forName: .NSUndoManagerDidUndoChange, object: s.undoManager, queue: nil
        ) { _ in MainActor.assumeIsolated { follow() } }
        defer { NotificationCenter.default.removeObserver(watch) }
        s.addAppOverride(bundleID: app, appName: "Paint"); s.dragThreshold = 3; s.touchSensitivity = 1.5
        follow(); keys.dragThreshold = 2; startRecording(s, keys)
        s.removeAppOverride(bundleID: app, keyScope: ["dragThreshold"])
        keys.removeAppOverride(bundleID: app, keyScope: ["dragThreshold"]); follow()
        undo(s)
        expect(stored(s, nil, app: app) == 3 && stored(keys, nil, app: app) == 2, "undoing a reset restores both devices")
        expectEqual(s.activeAppOverride?.bundleID, app, "the tablet stays on the app")
        expectEqual(keys.activeAppOverride?.bundleID, app, "and so does the companion")
        expectEqual(keys.dragThreshold, 2, "showing its own settings for it")
    }
    do {
        let s = fresh(), keys = fresh(0x5202, clearing: false), (a, b) = twoProfiles(s)
        keys.shareUndo(with: s)
        let follow = { keys.followAppOverride(bundleID: s.activeAppOverride?.bundleID, appName: s.activeAppOverride?.appName) }
        let watch = NotificationCenter.default.addObserver(
            forName: .NSUndoManagerDidUndoChange, object: s.undoManager, queue: nil
        ) { _ in MainActor.assumeIsolated { follow() } }
        defer { NotificationCenter.default.removeObserver(watch) }
        select(s, a); s.addAppOverride(bundleID: app, appName: "Paint"); s.dragThreshold = 3
        follow(); keys.dragThreshold = 2; startRecording(s, keys); edit(keys, to: 9)
        select(s, b); follow(); undo(s)
        expectEqual(stored(keys, nil, app: app), 2, "the companion's edit reverts from another profile")
        expect(s.activeAppOverride == nil && keys.activeAppOverride == nil, "both devices show Global")
    }

    // 8c. Adding an app that already has settings only selects it.
    do {
        let s = fresh()
        s.addAppOverride(bundleID: app, appName: "Paint"); s.dragThreshold = 3
        s.selectAppOverride(bundleID: nil); startRecording(s)
        s.addAppOverride(bundleID: app, appName: "Paint"); endEvent()
        expectEqual(s.activeAppOverride?.bundleID, app, "adding it again selects it")
        expect(!s.undoManager!.canUndo, "with nothing to undo")
        expectEqual(stored(s, nil, app: app), 3, "and its settings stay")
    }

    // 9. A profile gone without an undo step: nothing else changes.
    do {
        let s = fresh(), (a, b) = twoProfiles(s)
        s.dragThreshold = 7; select(s, a); s.dragThreshold = 2; startRecording(s)
        edit(s, to: 9)
        select(s, b); s.deleteProfile(s.profiles.first { $0.id == a.id }!); undo(s)
        expectEqual(stored(s, b), 7, "undo for a deleted profile leaves the current one alone")
        expectEqual(s.activeProfile?.id, b.id, "and selects nothing")
    }

    // 10. A menu command in a background window edits what the window selects.
    do {
        let s = fresh()
        s.dragThreshold = 5; s.addAppOverride(bundleID: app, appName: "Paint"); s.dragThreshold = 2
        s.selectAppOverride(bundleID: nil)
        s.handleAppOverrideActivation(bundleID: app)
        s.editingSelection { s.dragThreshold = 0 }
        expectEqual(stored(s, nil), 0, "the selected layer takes the edit")
        expectEqual(stored(s, nil, app: app), 2, "the frontmost app's stays")
        expectEqual(s.dragThreshold, 2, "the frontmost app's value applies again")
        s.handleAppOverrideActivation(bundleID: ownID)
        s.editingSelection { s.dragThreshold = 6 }
        expectEqual(stored(s, nil), 6, "with MockTab in front, an ordinary edit")
    }

    // 11. Several edits in one step, as a pane's reset makes them.
    do {
        let s = fresh(), (a, b) = twoProfiles(s)
        s.dragThreshold = 7; s.touchSensitivity = 1.5; select(s, a); s.dragThreshold = 2; s.touchSensitivity = 1; startRecording(s)
        s.undoManager!.beginUndoGrouping()
        s.dragThreshold = 0; s.recordToggle("Reset", from: 2, to: 0) { s.dragThreshold = $0 }
        s.touchSensitivity = 1.25; s.recordToggle("Reset", from: 1, to: 1.25) { s.touchSensitivity = $0 }
        s.undoManager!.endUndoGrouping(); endEvent()
        select(s, b); undo(s)
        expect(stored(s, a) == 2 && stored(s, a, "touchSensitivity") == 1, "a grouped undo reverts every part")
        expect(stored(s, b) == 7 && stored(s, b, "touchSensitivity") == 1.5, "and none of the other profile's")
        select(s, b); redo(s)
        expect(stored(s, a) == 0 && stored(s, a, "touchSensitivity") == 1.25, "a grouped redo")
    }

    // 12. A setting's first edit in a profile, app, or pen: undo leaves no
    // copy behind, so the setting follows the tablet again.
    do {
        let s = fresh(); s.dragThreshold = 5
        let (a, _) = twoProfiles(s); select(s, a); startRecording(s)
        edit(s, to: 9); edit(s, to: 5); edit(s, to: 7)
        undo(s); expectEqual(stored(s, a), 5, "a later edit reverts to the profile's own value")
        undo(s); undo(s)
        expectEqual(stored(s, a), nil, "undoing the first edit leaves nothing in the profile")
        expectEqual(s.activeProfile?.overriddenKeys, [], "nor in the list of what it holds")
        expectEqual(s.dragThreshold, 5, "the tablet's value shows")
        select(s, nil); s.dragThreshold = 6; select(s, a)
        expectEqual(s.dragThreshold, 6, "and the profile follows the tablet")
        redo(s); expectEqual(stored(s, a), 9, "redo stores the edit again")
        undo(s); expectEqual(stored(s, a), nil, "and undo removes it again")
    }
    do {
        let s = fresh(); s.dragThreshold = 5
        startRecording(s); edit(s, to: 9); undo(s)
        expectEqual(stored(s, nil), 5, "the tablet's own settings revert as before")
        s.addAppOverride(bundleID: app, appName: "Paint"); startRecording(s)
        edit(s, to: 9); undo(s)
        expectEqual(stored(s, nil, app: app), nil, "nothing stays in the app's settings")
        expectEqual(s.activeAppOverride?.bundleID, app, "the app stays listed and selected")
        expectEqual(s.dragThreshold, 5, "showing Global's value")
        let pen = s.toolSettings(forID: "0xA")
        s.selectAppOverride(bundleID: nil); s.activeTool = pen; startRecording(s)
        pen.smoothingStrength = 1
        s.recordToggle("Steadiness", from: 0, to: 1) { pen.smoothingStrength = $0 }
        undo(s)
        expectEqual(stored(s, nil, pen: "0xA", "smoothingStrength"), nil, "nor in the pen's")
        expectEqual(pen.smoothingStrength, 0, "the pen shows the shared value")
    }

    // 12b. A drag saves many values before its one undo step.
    do {
        let s = fresh(), (a, _) = twoProfiles(s); select(s, a); startRecording(s)
        let before = TabletSettings.AreaSnapshot(x: 0, y: 0, w: 1, h: 1)
        for x in [0, 0.1, 0.2] { s.activeAreaX = x; endEvent() }
        s.recordAreaDrag(before: before); undo(s)
        for key in ["activeAreaX", "activeAreaY", "activeAreaWidth", "activeAreaHeight"] {
            expectEqual(stored(s, a, key), nil, "a drag's undo leaves no \(key)")
        }
        redo(s); expectEqual(stored(s, a, "activeAreaX"), 0.2, "a drag redoes")
    }

    // 12c. Undo writes the display's UUID too, though the edit stored only the mode.
    do {
        let s = fresh(); s.displayTarget = .init(index: 2, uuid: "D2")
        let (a, _) = twoProfiles(s); select(s, a); startRecording(s)
        let old = s.displayTarget
        s.targetDisplayIndex = -1
        s.recordToggle("Display Mapping", from: old, to: s.displayTarget) { s.displayTarget = $0 }
        undo(s)
        let layer = s.profileKeyPrefix(a)
        expect(ud.object(forKey: layer + "targetDisplayIndex") == nil && ud.object(forKey: layer + "targetDisplayUUID") == nil,
               "neither half of the display stays")
        expect(s.targetDisplayIndex == 2 && s.targetDisplayUUID == "D2", "the tablet's display shows")
    }

    // 12d. Changes with no undo step stay: another setting's, and the
    // tablet's own buttons' to the same setting, before or after the edit.
    do {
        let s = fresh(), (a, _) = twoProfiles(s); select(s, a); startRecording(s)
        s.touchSensitivity = 2; edit(s, to: 9); undo(s)
        expectEqual(stored(s, a, "touchSensitivity"), 2, "an unrecorded change to another setting stays")
        expectEqual(stored(s, a), nil, "the edit itself doesn't")
    }
    for pressesFirst in [true, false] {
        let s = fresh(), (a, _) = twoProfiles(s); select(s, a); startRecording(s)
        s.controlsAreIndependent = true
        if pressesFirst { s.setActiveSlotIndex(2, for: .first) }
        let old = s.rotary(.first).slots
        var new = old; new[0].speed = old[0].speed + 1
        s.setSlots(new, for: .first)
        s.recordToggle("Speed", from: old, to: new) { s.setSlots($0, for: .first) }
        endEvent()
        if !pressesFirst { s.setActiveSlotIndex(2, for: .first) }
        undo(s)
        expect(s.rotary(.first).slots == old, "the mode's speed reverts")
        expectEqual(s.rotary(.first).activeSlotIndex, 2, "the mode picked on the tablet stays")
    }

    // Two rings: each names its own modes, and what's set for one is read
    // back when the tablet connects and its rings are applied again.
    do {
        let s = fresh()
        s.applyRotaryHardware(controlCount: 2, independent: true, seedFromSharedModes: true)
        var right = s.rotary(.second).slots
        right[0].action = .zoom
        s.setSlots(right, for: .second)
        s.applyRotaryHardware(controlCount: 2, independent: true, seedFromSharedModes: true)
        expect(s.rotary(.second).slots == right, "a ring's modes survive the connection")
        expectEqual(s.rotaryModeNames.count, 2, "each ring has its own names")
        let key = ButtonBinding(kind: .ringSelectSlot2, keyCode: 0)
        expectEqual(key.modeFunctionLabel(modeNames: s.rotaryModeNames, isMechanicalDial: false),
                    "Right Ring: \(right[0].functionName)", "the right ring's key names its mode")
    }

    // Pens differ in movement once one has its own mode, in whatever profile
    // is in effect; a pen without one reads the tablet's.
    do {
        let s = fresh(), pens = ["0xA1", "0xB2", "stylus"]
        s.activeTool = s.toolSettings(forID: "0xA1")
        expect(!s.pensDifferInMovement(pens), "pens with no mode of their own agree")
        s.toolSettings(forID: "0xB2").relativeCursorMovement = true
        expect(s.pensDifferInMovement(pens), "a relative pen differs from the absolute one in use")
        expect(!s.pensDifferInMovement(["0xA1", "stylus"]), "the others still agree")
        s.activeTool = s.toolSettings(forID: "0xB2")
        expect(s.pensDifferInMovement(pens), "and the absolute ones from it")
    }

    // 12e. A display picked, then Toggle Display pressed: undo keeps the
    // display's index and UUID together.
    do {
        let s = fresh(); s.displayTarget = .init(index: 1, uuid: "D1")
        let (a, _) = twoProfiles(s); select(s, a); startRecording(s)
        let old = s.displayTarget
        s.displayTarget = .init(index: 2, uuid: "D2")
        s.recordToggle("Display Mapping", from: old, to: s.displayTarget) { s.displayTarget = $0 }
        endEvent()
        s.changeWithoutUndo { s.targetDisplayIndex = TabletSettings.displayModeToggle }
        undo(s); s.reloadAll()
        expect(s.targetDisplayIndex == 1 && s.targetDisplayUUID == "D1", "the display reverts whole")
    }

    // 12f. A light color records its step late, after another edit of the
    // same dial modes: each undo reverts its own part.
    do {
        let s = fresh(), (a, _) = twoProfiles(s); select(s, a); startRecording(s)
        let oldSpeed = s.touchRingSlots[0].speed
        let red = ControlSlot.LEDColor(r: 255, g: 0, b: 0)
        s.touchRingSlots[0].ledColor = red; endEvent()
        s.touchRingSlots[0].speed = oldSpeed + 1
        s.recordToggle("Speed", from: oldSpeed, to: oldSpeed + 1) { s.touchRingSlots[0].speed = $0 }
        endEvent()
        s.record("Dial Color") { s.touchRingSlots[0].ledColor = nil }
        undo(s)
        expectEqual(s.touchRingSlots[0].ledColor, nil, "undoing the color reverts it")
        expectEqual(s.touchRingSlots[0].speed, oldSpeed + 1, "the speed edited meanwhile stays")
        undo(s)
        expectEqual(s.touchRingSlots[0].speed, oldSpeed, "its own undo reverts it")
        expect(ud.object(forKey: s.profileKeyPrefix(a) + "touchRingSlotsJSON") == nil, "and nothing stays behind")
    }

    // 12g. A temporary span outlasts an unrelated undo.
    do {
        let s = fresh(); s.targetDisplayIndex = 1
        let (a, _) = twoProfiles(s); select(s, a); startRecording(s)
        edit(s, to: 9); s.toggleTemporarySpan(); undo(s)
        expectEqual(stored(s, a), nil, "the edit reverts during a span")
        expectEqual(s.targetDisplayIndex, TabletSettings.displayModeSpan, "the span stays")
        s.toggleTemporarySpan()
        expectEqual(s.targetDisplayIndex, 1, "and still ends where it began")
    }

    // 12h. A reset between two edits: undoing all three leaves nothing.
    do {
        let s = fresh(); s.dragThreshold = 5
        s.addAppOverride(bundleID: app, appName: "Paint"); s.touchSensitivity = 2; startRecording(s)
        edit(s, to: 9)
        s.removeAppOverride(bundleID: app, keyScope: ["dragThreshold"]); endEvent()
        edit(s, to: 7)
        undo(s); expectEqual(stored(s, nil, app: app), nil, "the second edit reverts to the reset")
        undo(s); expectEqual(stored(s, nil, app: app), 9, "the reset reverts to the first edit")
        undo(s); expectEqual(stored(s, nil, app: app), nil, "the first edit leaves nothing")
        expectEqual(stored(s, nil, app: app, "touchSensitivity"), 2, "the app's other setting stays")
    }

    // 12i. Toggle displays chosen, then one display: undoing both leaves
    // neither half of the display in the profile.
    do {
        let s = fresh(); s.displayTarget = .init(index: 2, uuid: "D2")
        let (a, _) = twoProfiles(s); select(s, a); startRecording(s)
        s.targetDisplayIndex = -2
        s.recordToggle("Toggle Display Set", from: 2, to: -2) { s.targetDisplayIndex = $0 }
        endEvent()
        let old = s.displayTarget
        s.displayTarget = .init(index: 3, uuid: "D3")
        s.recordToggle("Display Mapping", from: old, to: s.displayTarget) { s.displayTarget = $0 }
        undo(s); expectEqual(s.targetDisplayIndex, -2, "the toggle set shows again")
        undo(s)
        let layer = s.profileKeyPrefix(a)
        expect(ud.object(forKey: layer + "targetDisplayIndex") == nil && ud.object(forKey: layer + "targetDisplayUUID") == nil,
               "no half of the display stays")
        expect(s.targetDisplayIndex == 2 && s.targetDisplayUUID == "D2", "the tablet's display shows")
        expectEqual(ud.string(forKey: s.devicePrefix + "targetDisplayUUID"), "D2", "and is still stored")
    }

    // 12j. Keys edited, reset, and turned around: undoing all three brings
    // back what the app held before.
    do {
        let s = fresh()
        s.expressKeyBindings = TabletSettings.defaultExpressKeyBindings()
        s.addAppOverride(bundleID: app, appName: "Paint"); s.touchSensitivity = 2
        var own = [ButtonBinding](repeating: .none, count: 16)
        own[0] = ButtonBinding(modifierOnly: .shift)
        s.expressKeyBindings = own; startRecording(s)
        var edited = own; edited[1] = ButtonBinding(modifierOnly: .option)
        s.expressKeyBindings = edited
        s.recordToggle("Key 2", from: own, to: edited) { s.expressKeyBindings = $0 }
        endEvent()
        s.removeAppOverride(bundleID: app, keyScope: ["expressKeyBindings"]); endEvent()
        s.turnAssignmentsAround(TurnCarry(keys: [0: 1, 1: 0])); endEvent()
        undo(s); undo(s); undo(s)
        expect(s.expressKeyBindings == own, "the app's own keys are back")
        expect(ud.object(forKey: Arrangement(tablet: s.devicePrefix, app: app).writeLayer + "expressKeyBindings") != nil,
               "stored in the app's settings")
    }

    // 12k. A pen display found while a profile is active: undoing the next
    // edit keeps the mapping MockTab chose.
    do {
        let s = fresh(), (a, _) = twoProfiles(s); select(s, a); startRecording(s)
        s.applyPenDisplayDefaults(display: CGMainDisplayID())
        s.proportionalMapping = true
        s.recordToggle("Proportional Mapping", from: false, to: true) { s.proportionalMapping = $0 }
        endEvent()
        let old = s.displayTarget
        s.displayTarget = .init(index: 2, uuid: "D2")
        s.recordToggle("Display Mapping", from: old, to: s.displayTarget) { s.displayTarget = $0 }
        undo(s); undo(s); s.reloadAll()
        expect(s.displayTarget == old, "the pen display's own mapping stays")
        expectEqual(s.proportionalMapping, false, "with proportional mapping off")
    }

    // 12l. Undo past a new profile's first edit removes the profile, and
    // redo brings both back.
    do {
        let s = fresh(); s.dragThreshold = 5; startRecording(s)
        s.saveAsProfile(name: "A"); let a = s.activeProfile!
        s.recordSaveProfile(a, previous: nil); endEvent()
        edit(s, to: 9)
        undo(s); expect(s.activeProfile?.id == a.id && s.dragThreshold == 5, "the first undo keeps the profile")
        undo(s); expect(s.profiles.isEmpty && s.activeProfile == nil, "the second removes it")
        expect(!s.undoManager!.canUndo, "and nothing is left to undo")
        redo(s); expectEqual(s.activeProfile?.id, a.id, "redo brings the profile back")
        redo(s); expectEqual(stored(s, a), 9, "and then its edit")
        undo(s); expectEqual(stored(s, a), nil, "which still undoes without a copy")
    }

    // 13. A profile's row names the apps it has settings for: not the
    // tablet's, another profile's, or one added and never edited.
    do {
        let s = fresh()
        s.addAppOverride(bundleID: "com.example.base", appName: "Base"); s.dragThreshold = 3
        let (a, b) = twoProfiles(s)
        select(s, a); s.addAppOverride(bundleID: app, appName: "Paint"); s.dragThreshold = 4
        s.addAppOverride(bundleID: "com.example.unused", appName: "Unused")
        select(s, b)
        expectEqual(s.appNamesByProfile(), [a.id: ["Paint"]], "only the app edited in A")
        select(s, nil); s.addAppOverride(bundleID: app, appName: "Paint"); s.dragThreshold = 5
        s.renameAppOverride(bundleID: app, to: "Paint 2")
        expectEqual(s.appNamesByProfile(), [a.id: ["Paint 2"]], "under the name the app bar shows")

        // An import that changes only an inactive profile's apps.
        let before = s.heldKeysRevision, lists = (s.profiles, s.appOverrides)
        ud.removeObject(forKey: Arrangement(tablet: s.devicePrefix, profile: a.id, app: app).writeLayer + "dragThreshold")
        s.loadProfileList(); s.loadAppOverrides()
        expect(s.profiles == lists.0 && s.appOverrides == lists.1, "neither list shows it")
        expect(s.heldKeysRevision != before, "but the rows are told to refresh")
        expectEqual(s.appNamesByProfile(), [a.id: []], "and name no app")
    }

    // 13b. Each pen keeps its own clicks and movement, and undo reaches the
    // pen an edit was made with.
    do {
        let s = fresh(), layer = s.devicePrefix
        ud.set(9.0, forKey: layer + "dragThreshold"); ud.set(true, forKey: layer + "relativeCursorMovement")
        let first = s.toolSettings(forID: "0x1"), second = s.toolSettings(forID: "0x2")
        expect(first.dragThreshold == 9 && second.relativeCursorMovement, "pens start from the tablet's values")
        s.activeTool = first; startRecording(s)
        first.dragThreshold = 3
        s.recordToggle("Drag Threshold", from: 9, to: 3) { first.dragThreshold = $0 }
        endEvent()
        s.activeTool = second
        expect(first.dragThreshold == 3 && second.dragThreshold == 9, "an edit stays with its pen")
        expect(ud.double(forKey: layer + "dragThreshold") == 9 && stored(s, nil, pen: "0x1") == 3, "and out of the tablet's layer")
        undo(s); expect(first.dragThreshold == 9 && stored(s, nil, pen: "0x1") == nil, "undo finds the pen, and leaves no copy")
        redo(s); expect(first.dragThreshold == 3 && second.dragThreshold == 9, "so does redo")
        s.toggleRelativeMode()
        expect(!second.relativeCursorMovement && first.relativeCursorMovement, "the relative mode button is for the pen in use")
    }

    // 13c. A new pen starts with the last one's settings for the hand, in
    // every profile and app.
    do {
        let s = fresh(), layer = s.devicePrefix
        typealias Known = [(id: String, isMouse: Bool)]
        let one: Known = [("0x1", false)], both: Known = [("0x1", false), ("0x2", false)]
        ud.set(9.0, forKey: layer + "dragThreshold")
        s.activeTool = s.toolSettings(forID: "0x1"); s.noteLastTool(id: "0x1", toolCode: 0x0802)
        s.dragThreshold = 3; s.activeTool.smoothingStrength = 0.4; s.activeTool.requireContact = .rightClick
        s.addAppOverride(bundleID: app, appName: "Paint"); s.dragThreshold = 6; s.selectAppOverride(bundleID: nil)
        s.saveAsProfile(name: "A"); let a = s.activeProfile!
        s.dragThreshold = 2; s.addAppOverride(bundleID: app, appName: "Paint"); s.dragThreshold = 1; s.selectAppOverride(bundleID: nil); select(s, nil)

        s.startLikeLastPen("0x2", known: one)
        let new = s.toolSettings(forID: "0x2")
        expect(new.dragThreshold == 3 && new.requireContact == .rightClick, "the tablet's own settings")
        expectEqual(new.smoothingStrength, 0, "but not what belongs to the pen itself")
        expect(stored(s, nil, app: app, pen: "0x2") == 6 && stored(s, a, pen: "0x2") == 2 && stored(s, a, app: app, pen: "0x2") == 1,
               "and every profile's and app's")
        expect(stored(s, nil, pen: "0x2", "doubleClickTravel") == nil, "what the last pen never set stays the tablet's")
        s.activeTool.dragThreshold = 4
        expect(new.dragThreshold == 3, "after that, each keeps its own")

        s.startLikeLastPen("0x2", known: one)
        expectEqual(stored(s, nil, pen: "0x2"), 3, "a pen with settings of its own keeps them")
        s.noteLastTool(id: "0xF", toolCode: 0x0806)
        s.startLikeLastPen("0x3", known: both + [("0xF", true)])
        expectEqual(stored(s, nil, pen: "0x3"), 3, "after a mouse, the pen added last")
        s.startLikeLastPen("0x4", known: [("0xF", true)])
        expect(stored(s, nil, pen: "0x4") == nil && s.toolSettings(forID: "0x4").dragThreshold == 9,
               "with no pen before it, the tablet's")
    }

    // 14. A pen display's first mapping belongs to the tablet.
    do {
        let s = fresh(), (a, _) = twoProfiles(s); select(s, a)
        s.applyPenDisplayDefaults(display: CGMainDisplayID())
        expectEqual(ud.object(forKey: s.devicePrefix + "proportionalMapping") as? Bool, false, "set on the tablet")
        expect(ud.object(forKey: s.profileKeyPrefix(a) + "proportionalMapping") == nil, "not in the profile")
        expect(ud.object(forKey: s.devicePrefix + "targetDisplayIndex") != nil, "with its screen")
        expect(!s.hasNoDisplayMapping, "so the next connection leaves it alone")
        select(s, nil); expectEqual(s.proportionalMapping, false, "and it holds without the profile")
    }

    // 15. Two pen displays of one model each get a screen of their own.
    do {
        let s = fresh(0x034F)
        func own(_ recorded: String, _ taken: Set<String>, _ screens: [String] = ["U1", "U2"]) -> Int? {
            DisplayMapper.ownScreen(among: screens, recorded: recorded, taken: taken)
        }
        expectEqual(own("", ["U1"]), 1, "a new unit gets the free screen")
        expectEqual(own("U1", ["U1"]), 1, "so does one mapped to its twin's by mistake")
        expectEqual(own("U2", ["U1"]), 1, "each keeps its own")
        expectEqual(own("U1", ["U2"]), 0, "each keeps its own")
        expectEqual(own("U2", []), 0, "alone, the closest match, whatever it maps to")
        expectEqual(own("", ["U1"], ["U1"]), nil, "nothing while only the twin's is on")
        expectEqual(own("U2", ["U1"], ["U1"]), nil, "nothing while only the twin's is on")
        expectEqual(own("U1", ["U1"], ["U1"]), 0, "one saved under two serials keeps its screen")
        ud.set(-2, forKey: "device-0x34F#B2.targetDisplayIndex"); ud.set("U1", forKey: "device-0x34F#B2.targetDisplayUUID")
        expectEqual(s.recordedScreen(of: "device-0x34F#B2."), "U1", "a twin on Toggle still has its screen")
        expectEqual(s.recordedScreen(of: s.devicePrefix), "", "and this one has none yet")
        expect(s.hasNoDisplayMapping, "a new unit has no mapping")
        s.targetDisplayIndex = 0
        expect(!s.hasNoDisplayMapping, "but a choice of its own is kept")
    }

    // 15b. A new pen display's picture can come up after its USB.
    do {
        let s = fresh(0x034F)
        var screen: CGDirectDisplayID?
        s.penDisplayLocator = { screen }
        s.mapNewPenDisplay()
        expect(s.hasNoDisplayMapping && s.proportionalMapping, "nothing changes while its screen is missing")
        screen = CGMainDisplayID()
        s.mapNewPenDisplay()
        expect(!s.hasNoDisplayMapping && !s.proportionalMapping, "it's mapped once the screen is there")
        s.targetDisplayIndex = 0; s.proportionalMapping = true
        s.mapNewPenDisplay()
        expect(s.targetDisplayIndex == 0 && s.proportionalMapping, "and a later choice stays")
    }

    // 16. Default keys on a turned tablet sit where a turn would carry them.
    do {
        let s = fresh(0x0358)
        var figure = TabletFigure(layoutProductID: 0x0358, surfaceMM: nil, aspect: 1.5, isPenDisplay: false)
        figure.controls = TabletControlMap.figureControls(productID: 0x0358)!
        s.expressKeyBindings = TabletSettings.defaultExpressKeyBindings()
        s.turn(to: .landscapeFlipped) { figure.turnCarry(from: $0, to: $1, ringLampsTurn: true) }
        let carried = s.expressKeyBindings
        expect(carried != TabletSettings.defaultExpressKeyBindings(), "a turn moves them")
        let reset = s.defaultAssignments(
            expressKeys: TabletSettings.defaultExpressKeyBindings(),
            carry: figure.turnCarry(from: .landscape, to: s.tabletOrientation, ringLampsTurn: true))
        expect(reset.expressKeys == carried, "and a reset puts them in the same places")
        var unreadable: Set<String> = []
        let turned = s.turnAssignments(in: Arrangement(tablet: s.devicePrefix), unreadable: &unreadable)
        expect(reset.sharedSlots == turned.sharedSlots && reset.activeSlot == turned.activeSlot,
               "with the ring's modes and active mode")
        let upright = s.defaultAssignments(expressKeys: TabletSettings.defaultExpressKeyBindings(), carry: TurnCarry())
        expect(upright.expressKeys == TabletSettings.defaultExpressKeyBindings() && upright.sharedSlots == ControlSlot.defaults
                && upright.activeSlot == 0 && !upright.reverseDirection, "an unturned tablet gets them as shipped")
    }

    // 17. An app added while another is selected shows its own values, and
    // every pen's edits go to it.
    do {
        let s = fresh(), other = s.toolSettings(forID: "0xB")
        s.activeTool = s.toolSettings(forID: "0xA")
        s.addAppOverride(bundleID: app, appName: "Paint")
        s.dragThreshold = 9
        s.addAppOverride(bundleID: "com.example.draw", appName: "Draw")
        expectEqual(s.dragThreshold, SettingKey.dragThreshold.defaultDouble, "the added app doesn't show the last one's value")
        other.dragThreshold = 3
        expectEqual(stored(s, nil, app: "com.example.draw", pen: "0xB"), 3, "a pen not in use edits the added app")
        expectEqual(stored(s, nil, app: app, pen: "0xB"), nil, "and not the one selected before")
    }
}

ud.removePersistentDomain(forName: domain)
finish()
