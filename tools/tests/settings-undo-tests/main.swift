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

@MainActor func fresh(_ productID: Int = 0x0357, clearing: Bool = true) -> TabletSettings {
    if clearing { ud.removePersistentDomain(forName: domain) }
    let s = TabletSettings(productID: productID)
    s.handleAppOverrideActivation(bundleID: ownID)
    return s
}

/// Ends the undo group, as the end of an event does.
@MainActor func endEvent() { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }

@MainActor func startRecording(_ s: TabletSettings) { endEvent(); s.undoManager!.removeAllActions() }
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
        keys.dragThreshold = 2; startRecording(s)
        edit(keys, to: 9)
        s.selectAppOverride(bundleID: nil); keys.followAppOverride(bundleID: nil, appName: nil); undo(s)
        expectEqual(stored(keys, nil, app: app), 2, "the companion's app setting reverts")
        expectEqual(stored(keys, nil), 5, "the companion's Global stays")
        expectEqual(s.activeAppOverride?.bundleID, app, "the tablet selects the app")
        expectEqual(keys.activeAppOverride?.bundleID, app, "the companion does too")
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
}

ud.removePersistentDomain(forName: domain)
finish()
