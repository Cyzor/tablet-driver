// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

// main.swift — Checks that the Scratchpad's undo entries never outlive the
// canvas. The device's undo manager lives for the whole session and doesn't
// retain targets, so an entry pointing at a freed canvas would crash Undo.
// Run via tools/tests/scratchpad-undo-tests/run.sh.

import AppKit

/// Stands in for the settings changes that share the device's undo manager.
private final class SettingsTarget: NSObject {
    var value = 0
}

private func stroke(on view: ScratchpadNSView, _ um: UndoManager, from x: CGFloat) {
    func event(_ type: NSEvent.EventType, _ px: CGFloat) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: NSPoint(x: px, y: 50), modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 0.5)!
    }
    um.beginUndoGrouping()
    view.mouseDown(with: event(.leftMouseDown, x))
    view.mouseDragged(with: event(.leftMouseDragged, x + 10))
    view.mouseDragged(with: event(.leftMouseDragged, x + 20))
    view.mouseUp(with: event(.leftMouseUp, x + 20))
    um.endUndoGrouping()
}

private func clear(_ view: ScratchpadNSView, _ um: UndoManager) {
    um.beginUndoGrouping()
    view.clear()
    um.endUndoGrouping()
}

private func makeManager() -> UndoManager {
    let um = UndoManager()
    um.groupsByEvent = false
    return um
}

private func makeCanvas(_ um: UndoManager) -> ScratchpadNSView {
    let view = ScratchpadNSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
    view.injectedUndoManager = um
    return view
}

// Undo and redo work as before while the canvas lives.
do {
    let um = makeManager()
    let view = makeCanvas(um)
    stroke(on: view, um, from: 10)
    expectEqual(um.undoActionName, "Draw", "stroke registers Draw")
    clear(view, um)
    expectEqual(um.undoActionName, "Clear Canvas", "clear registers Clear Canvas")
    um.undo()
    expectEqual(um.redoActionName, "Clear Canvas", "undoing clear offers its redo")
    expectEqual(um.undoActionName, "Draw", "the stroke is next to undo")
    um.undo()
    expect(!um.canUndo, "nothing left to undo")
    um.redo()
    expectEqual(um.undoActionName, "Draw", "redo restores the stroke")
    um.redo()
    expectEqual(um.undoActionName, "Clear Canvas", "redo clears again")
    withExtendedLifetime(view) {}
}

// A freed canvas leaves no entries, and Undo doesn't crash.
do {
    let um = makeManager()
    weak var gone: ScratchpadNSView?
    autoreleasepool {
        let view = makeCanvas(um)
        gone = view
        stroke(on: view, um, from: 10)
        stroke(on: view, um, from: 60)
        clear(view, um)
        um.undo()
        expect(um.canUndo && um.canRedo, "entries on both stacks before the canvas goes")
    }
    expect(gone == nil, "canvas freed")
    expect(!um.canUndo, "no Undo entry outlives the canvas")
    expect(!um.canRedo, "no Redo entry outlives the canvas")
    um.undo()
    um.redo()
}

// Other entries on the device's manager survive the canvas.
do {
    let um = makeManager()
    let settings = SettingsTarget()
    um.beginUndoGrouping()
    um.registerUndo(withTarget: settings) { $0.value = 1 }
    um.setActionName("Change Setting")
    um.endUndoGrouping()
    autoreleasepool {
        let view = makeCanvas(um)
        stroke(on: view, um, from: 10)
        expectEqual(um.undoActionName, "Draw", "stroke on top of the setting")
    }
    expectEqual(um.undoActionName, "Change Setting", "the setting is next to undo")
    um.undo()
    expectEqual(settings.value, 1, "the setting's undo ran")
    expect(!um.canUndo, "nothing left to undo")
}

// Moving the canvas to another manager clears its entries from the old one.
do {
    let old = makeManager()
    let view = makeCanvas(old)
    stroke(on: view, old, from: 10)
    view.injectedUndoManager = makeManager()
    expect(!old.canUndo, "old manager keeps no canvas entries")
    withExtendedLifetime(view) {}
}

finish()
