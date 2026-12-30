// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

// Several pens' settings shown and edited at once, as in tool windows. Pen A
// is in use throughout; the edits are to others. Checks read the stored layers
// and what each pen shows.

import AppKit
import Foundation
import TabletKit

let ud = UserDefaults.standard
let domain = ProcessInfo.processInfo.processName
let ownID = Bundle.main.bundleIdentifier ?? ""
let paint = "com.example.paint", draw = "com.example.draw"

@MainActor func fresh() -> TabletSettings {
    ud.removePersistentDomain(forName: domain)
    let s = TabletSettings(productID: 0x0357)
    s.handleAppOverrideActivation(bundleID: ownID)
    s.activeTool = s.toolSettings(forID: "0xA")
    return s
}
@MainActor func endEvent() { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
@MainActor func startRecording(_ s: TabletSettings) {
    s.record("Setup") {}; endEvent(); s.undoManager!.removeAllActions()
}
@MainActor func undo(_ s: TabletSettings) { endEvent(); s.undoManager!.undo(); endEvent() }
@MainActor func redo(_ s: TabletSettings) { endEvent(); s.undoManager!.redo(); endEvent() }
@MainActor func edit(_ s: TabletSettings, _ tool: ToolSettings, to value: Double) {
    let old = tool.dragThreshold
    tool.dragThreshold = value
    s.recordToggle("Drag Threshold", from: old, to: value) { tool.dragThreshold = $0 }
    endEvent()
}
@MainActor func stored(_ s: TabletSettings, pen: String? = nil, app: String? = nil) -> Double? {
    var layer = Arrangement(tablet: s.devicePrefix, profile: s.activeProfile?.id, app: app).writeLayer
    if let pen { layer = Arrangement.penPrefix(in: layer, pen: pen) }
    return ud.object(forKey: layer + "dragThreshold") as? Double
}

MainActor.assumeIsolated {
    // 1. An edit to a pen that isn't in use saves to that pen, and undoes there.
    do {
        let s = fresh(), a = s.activeTool, b = s.toolSettings(forID: "0xB")
        edit(s, a, to: 3); startRecording(s)
        edit(s, b, to: 9)
        expectEqual(stored(s, pen: "0xB"), 9, "the edit saves to pen B")
        expectEqual(stored(s, pen: "0xA"), 3, "and leaves pen A alone")
        expectEqual(a.dragThreshold, 3, "pen A shows its own value")
        undo(s)
        expectEqual(stored(s, pen: "0xB"), nil, "undo removes pen B's value")
        expectEqual(a.dragThreshold, 3, "undo leaves pen A alone")
        redo(s)
        expectEqual(b.dragThreshold, 9, "redo edits pen B again")
        expect(s.activeTool === a, "pen A stays the one in use")
    }

    // 2. After an app is added, every pen's edits go to that app.
    do {
        let s = fresh(), b = s.toolSettings(forID: "0xB")
        s.addAppOverride(bundleID: paint, appName: "Paint")
        edit(s, b, to: 9)
        expectEqual(stored(s, pen: "0xB", app: paint), 9, "pen B's edit saves to the added app")
        expectEqual(stored(s, pen: "0xB"), nil, "and not to its settings for every app")
    }

    // 3. Adding an app while another is selected shows the added app's values.
    do {
        let s = fresh(), a = s.activeTool
        s.addAppOverride(bundleID: paint, appName: "Paint")
        edit(s, a, to: 9)
        s.addAppOverride(bundleID: draw, appName: "Draw")
        expectEqual(a.dragThreshold, SettingKey.dragThreshold.defaultDouble, "a new app doesn't show the last one's value")
    }

    // 4. A pen without a serial writes values every pen reads. One that
    //    follows them shows the change; one with its own value keeps it.
    do {
        let s = fresh(), a = s.activeTool, b = s.toolSettings(forID: "0xB"), generic = s.toolSettings(forID: "stylus")
        edit(s, b, to: 4)
        edit(s, generic, to: 11)
        expectEqual(a.dragThreshold, 11, "a pen in use follows the shared value")
        expectEqual(b.dragThreshold, 4, "a pen with its own value keeps it")
        startRecording(s)
        edit(s, generic, to: 6); undo(s)
        expectEqual(a.dragThreshold, 11, "and follows it back on undo")
    }

    // 5. Before any pen is recorded, the pane in the tablet's window edits the
    //    values every pen reads.
    do {
        ud.removePersistentDomain(forName: domain)
        let s = TabletSettings(productID: 0x0357)
        s.handleAppOverrideActivation(bundleID: ownID)
        let generic = s.toolSettings(forID: "stylus")
        edit(s, s.activeTool, to: 8)
        expectEqual(generic.dragThreshold, 8, "a pen's window follows the tablet's")
        edit(s, generic, to: 2)
        expectEqual(s.activeTool.dragThreshold, 2, "and the tablet's follows the pen's")
    }

    // 6. Resetting an app in a pen's window clears that pen's settings for it,
    //    and leaves other pens' and the tablet's keys.
    do {
        let s = fresh(), a = s.activeTool, b = s.toolSettings(forID: "0xB"), keys: Set = ["dragThreshold", "expressKeyBindings"]
        s.addAppOverride(bundleID: paint, appName: "Paint")
        edit(s, a, to: 3); edit(s, b, to: 9)
        s.expressKeyBindings = [ButtonBinding](repeating: .rightClick, count: 16)
        let express = s.devicePrefix + "appOverride-\(paint).expressKeyBindings"
        expect(ud.object(forKey: express) != nil, "the app has express keys of its own")
        startRecording(s)
        expect(s.holdsSettings(forApp: paint, ["dragThreshold"], of: b), "pen B holds settings for the app")
        s.removeAppOverride(bundleID: paint, keyScope: keys.intersection(["dragThreshold"]), of: b, fromDeviceDefaults: true)
        expectEqual(stored(s, pen: "0xB", app: paint), nil, "the reset clears pen B's")
        expectEqual(stored(s, pen: "0xA", app: paint), 3, "and leaves pen A's")
        expect(ud.object(forKey: express) != nil, "and the express keys")
        expect(!s.holdsSettings(forApp: paint, ["dragThreshold"], of: b), "pen B holds none now")
        expect(s.appOverrides.contains { $0.bundleID == paint }, "the app stays listed")
        undo(s)
        expectEqual(stored(s, pen: "0xB", app: paint), 9, "undo puts pen B's back")
        redo(s)
        expectEqual(stored(s, pen: "0xB", app: paint), nil, "redo clears pen B's again")
        expectEqual(stored(s, pen: "0xA", app: paint), 3, "and only pen B's")
    }

    // 7. A profile's reset asks about pen B only when pen B has settings in
    //    Device Defaults.
    do {
        let s = fresh(), a = s.activeTool, b = s.toolSettings(forID: "0xB")
        s.addAppOverride(bundleID: paint, appName: "Paint")
        edit(s, a, to: 3)
        s.saveAsProfile(name: "P"); s.selectAppOverride(bundleID: paint)
        edit(s, b, to: 9)
        expectEqual(s.appsInDeviceDefaults([paint], keyScope: ["dragThreshold"], of: b), [], "pen B has none there")
        expectEqual(s.appsInDeviceDefaults([paint], keyScope: ["dragThreshold"], of: a), [paint], "pen A does")
        expect(s.profileHoldsSettings(forApps: [paint], keyScope: ["dragThreshold"], of: b), "pen B has some in the profile")
        expect(!s.profileHoldsSettings(forApps: [paint], keyScope: ["dragThreshold"], of: a), "pen A has none in it")
    }

    // 8. A mouse without a serial keeps its buttons apart and shares the rest.
    //    Resetting its buttons leaves the pens' tip and eraser alone.
    do {
        let s = fresh(), pen = s.toolSettings(forID: "stylus"), mouse = s.toolSettings(forID: "mouse", isMouse: true)
        pen.eraserBinding = .middleClick; pen.penButton1Binding = .middleClick
        mouse.penButton1Binding = .rightClick
        expectEqual(pen.penButton1Binding, .middleClick, "the pen keeps its side button")
        mouse.storedBindings = .init()
        expectEqual(mouse.penButton1Binding, .leftClick, "the mouse's button goes back to its default")
        expectEqual(pen.eraserBinding, .middleClick, "the pen's eraser action stays")
        s.addAppOverride(bundleID: paint, appName: "Paint")
        mouse.penButton1Binding = .rightClick; pen.penButton1Binding = .leftClick
        s.removeAppOverride(bundleID: paint, keyScope: ["penButton1Binding"], of: mouse, fromDeviceDefaults: true)
        expectEqual(mouse.penButton1Binding, .leftClick, "an app's reset clears the mouse's button")
        expectEqual(pen.penButton1Binding, .leftClick, "and leaves the pen's")
    }
}
ud.removePersistentDomain(forName: domain)
finish()
