// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

// main.swift — Checks on each tablet's own list of pens and mice.
//
// The registry once held one list, for the tablet loaded last, so two Devices
// windows on different tablets showed the same pens.
// Run via tools/tests/tool-list-tests/run.sh.

import Foundation
import TabletKit

private let grip = ToolIdentity(serial: 0x1111, toolCode: 0x0802, isEraser: false, isMouse: false)
private let art = ToolIdentity(serial: 0x2222, toolCode: 0x0804, isEraser: false, isMouse: false)
private let large = DeviceInstanceKey(productID: 0x0358, instance: "")
private let medium = DeviceInstanceKey(productID: 0x0357, instance: "")

@MainActor
private func run() {
    let registry = DeviceRegistry.shared
    func ids(_ key: DeviceInstanceKey) -> [String] { registry.listedTools(for: key).map(\.id) }

    registry.recordTablet(instanceKey: large, usbSerial: nil)
    registry.recordTablet(instanceKey: medium, usbSerial: nil)
    let gripID = registry.recordTool(identity: grip, forDevice: large)
    _ = registry.recordTool(identity: grip, forDevice: medium)
    let artID = registry.recordTool(identity: art, forDevice: medium)
    expectEqual(ids(large), [gripID], "a tablet lists only the pens it has seen")
    expectEqual(ids(medium), [gripID, artID], "another tablet lists its own at the same time")
    expectEqual(registry.allKnownTools.map(\.id), [gripID, artID], "a pen on two tablets is listed once among all")

    registry.renameTool(id: gripID, to: "Sketching", forDevice: medium.stringValue)
    expectEqual(registry.listedTool(gripID, for: medium)?.nickname, "Sketching", "a tablet's own name for a pen shows there")
    expect(registry.listedTool(gripID, for: large)?.nickname != "Sketching", "and not on another tablet")
    expectEqual(registry.listedTool(artID, for: large)?.id, artID, "a pen another tablet has seen is still found")
    registry.renameToolEverywhere(id: gripID, to: "Inking")
    expect([large, medium].allSatisfy { registry.listedTool(gripID, for: $0)?.nickname == "Inking" }, "a name for every tablet shows on each")

    let forgotten = registry.forgetToolEverywhere(id: gripID)
    expect(ids(large).isEmpty && ids(medium) == [artID], "a forgotten pen leaves every list")
    forgotten.map(registry.restoreTool)
    expectEqual(ids(large), [gripID], "undo lists it again")

    // Both ends of a pen, removed together as its one row is.
    let gripEraser = ToolIdentity(serial: grip.serial, toolCode: 0x080A, isEraser: true, isMouse: false)
    let eraserID = registry.recordTool(identity: gripEraser, forDevice: large)
    let ends = [gripID, eraserID].compactMap { registry.forgetTool(id: $0, forDevice: large.stringValue) }
    expect(ends.count == 2 && ids(large).isEmpty, "removing a pen removes both ends")
    registry.restoreTools(ends)
    expectEqual(ids(large), [gripID, eraserID], "undo brings back both ends")
    _ = registry.forgetTool(id: eraserID, forDevice: large.stringValue)

    let removed = registry.removeTablet(id: medium.stringValue)
    expect(ids(medium).isEmpty && ids(large) == [gripID], "removing a tablet leaves the other's list alone")
    removed.map(registry.restoreTablet)
    expectEqual(ids(medium), [gripID, artID], "undo brings back a removed tablet's pens")

    // As after an update that knows the pen by a better name.
    let listKey = registry.settingsPrefix(for: medium) + "_knownTools"
    guard UserDefaults.standard.data(forKey: listKey) != nil, var saved = registry.listedTool(artID, for: medium) else {
        return expect(false, "the saved list must be found")
    }
    let current = saved.kind
    (saved.kind, saved.nickname) = ("Old Name", "Old Name")
    UserDefaults.standard.set(try! JSONEncoder().encode([saved]), forKey: listKey)
    registry.reloadKnownTablets()
    expectEqual(registry.listedTool(artID, for: medium)?.nickname, current, "an outdated default name is brought up to date")

    // As after undoing the import that brought the first tablets.
    UserDefaults.standard.removeObject(forKey: "_knownTablets")
    UserDefaults.standard.removeObject(forKey: listKey)
    registry.reloadKnownTablets()
    expect(registry.knownTablets.isEmpty && ids(medium).isEmpty, "with no tablets saved, none stay listed")
}

// The test program's own defaults, not the app's. A run starts and ends with none.
private let domain = ProcessInfo.processInfo.processName
UserDefaults.standard.removePersistentDomain(forName: domain)
MainActor.assumeIsolated { run() }
UserDefaults.standard.removePersistentDomain(forName: domain)
finish()
