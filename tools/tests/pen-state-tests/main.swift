// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

// main.swift — Checks for PenState's decisions. Run via
// tools/tests/pen-state-tests/run.sh.

import Foundation

func sample(
    inRange: Bool = true, weak: Bool = false, eraser: Bool = false,
    pressure: Int = 0, tilt: Double = 0, x: Int = 0, y: Int = 0, at time: Double = 10
) -> PenState.Sample {
    PenState.Sample(
        inRange: inRange, weak: weak, eraser: eraser, rawPressure: pressure, tilt: tilt,
        x: x, y: y, time: time)
}

// MARK: Flat eraser

do {
    var pen = PenState()
    expect(pen.isFlatEraser(sample(eraser: true, tilt: 0.97), limit: 0.97), "a hovering eraser at the limit lies flat")
    var upright = PenState()
    expect(!upright.isFlatEraser(sample(eraser: true, tilt: 0.96), limit: 0.97), "just under the limit counts")
}

do {
    var pen = PenState()
    _ = pen.isFlatEraser(sample(eraser: true, tilt: 0.98), limit: 0.97)
    expect(pen.isFlatEraser(sample(eraser: true, tilt: 0.93), limit: 0.97), "once flat, 0.93 stays flat")
    expect(pen.isFlatEraser(sample(eraser: true, tilt: 0.921), limit: 0.97), "just over the release stays flat")
    expect(!pen.isFlatEraser(sample(eraser: true, tilt: 0.91), limit: 0.97), "under the release counts again")
    expect(!pen.isFlatEraser(sample(eraser: true, tilt: 0.95), limit: 0.97), "and needs the full limit to lie flat again")
}

do {
    var pen = PenState()
    expect(!pen.isFlatEraser(sample(eraser: true, pressure: 1, tilt: 0.99), limit: 0.97), "an eraser in contact always counts")
    expect(!pen.isFlatEraser(sample(tilt: 0.99), limit: 0.97), "the tip end never lies flat")
    expect(!pen.isFlatEraser(sample(inRange: false, eraser: true, tilt: 0.99), limit: 0.97), "out of range isn't flat")
    expect(!pen.isFlatEraser(sample(eraser: true, tilt: 0.99), limit: 1), "a limit of 1 turns it off")
    expect(!pen.isFlatEraser(sample(eraser: true, tilt: 1), limit: 1.5), "a limit over 1 turns it off")
}

do {
    var pen = PenState()
    _ = pen.isFlatEraser(sample(eraser: true, tilt: 0.99), limit: 0.97)
    expect(pen.isFlatEraser(sample(weak: true, eraser: true, tilt: 0), limit: 0.97), "a weak frame keeps a flat decision")
    var upright = PenState()
    expect(!upright.isFlatEraser(sample(weak: true, eraser: true, tilt: 0.99), limit: 0.97), "and an upright one")
    _ = pen.isFlatEraser(sample(eraser: true, pressure: 5, tilt: 0.99), limit: 0.97)
    expect(!pen.isFlatEraser(sample(eraser: true, tilt: 0.95), limit: 0.97), "contact ends a flat run")
}

// MARK: Weak signal

/// Sets whether the pen was in, as the injector's accessor would, then asks.
func admit(_ pen: inout PenState, _ s: PenState.Sample, steady: Bool = false, wasIn: Bool) -> PenState.Admission {
    pen.setInRange(wasIn)
    return pen.admit(s, steadyStream: steady)
}

do {
    var pen = PenState()
    expect(admit(&pen, sample(inRange: false, weak: true), wasIn: false) == .outOfRange,
           "a weak frame with the pen out is ignored")
    expect(admit(&pen, sample(weak: true, at: 5), steady: true, wasIn: false) == .proceed,
           "unless it's part of a steady stream")
    expect(admit(&pen, sample(at: 10), wasIn: false) == .proceed, "a strong frame goes on")
    expect(pen.lastStrongAt == 10, "and marks the time")
    expect(admit(&pen, sample(weak: true, at: 11), wasIn: true) == .proceed,
           "weak frames follow a pen in for the limit")
    expect(admit(&pen, sample(weak: true, at: 11.01), wasIn: true) == .leaveWeakOnly,
           "and past it, the pen leaves")
    expect(pen.lastStrongAt == 10, "weak frames don't mark the time")
    expect(admit(&pen, sample(weak: true, at: 12), steady: true, wasIn: true) == .proceed,
           "a steady stream keeps the pen in")
    expect(pen.lastStrongAt == 12, "and marks the time")
    expect(admit(&pen, sample(inRange: false, at: 20), wasIn: true) == .proceed,
           "a strong out-of-range report goes on")
    expect(pen.lastStrongAt == 12, "without marking the time")
}

/// Weak frames 0.025 s apart, moving 20 counts each; true when the last
/// one completes a steady stream.
func stream(_ pen: inout PenState, frames: Int, from start: Double = 10, x: Int = 0) -> Bool {
    var steady = false
    for i in 0..<frames {
        steady = pen.noteWeakStream(
            sample(weak: true, x: x + 20 * i, at: start + 0.025 * Double(i)), maxStep: 1000)
    }
    return steady
}

do {
    var pen = PenState()
    expect(!stream(&pen, frames: 6), "0.125 s of stream isn't steady yet")
    var full = PenState()
    expect(stream(&full, frames: 8), "0.175 s and 140 counts is steady")
    expect(!full.noteWeakStream(sample(weak: true, x: 160, at: 10.175 + 0.031), maxStep: 1000),
           "a 0.031 s gap restarts it")
}

do {
    var still = PenState()
    var steady = false
    for i in 0..<10 {
        steady = still.noteWeakStream(sample(weak: true, x: i, at: 10 + 0.025 * Double(i)), maxStep: 1000)
    }
    expect(!steady, "a stream that hardly moves isn't steady")
    var jumpy = PenState()
    for i in 0..<10 {
        steady = jumpy.noteWeakStream(
            sample(weak: true, x: i.isMultiple(of: 2) ? 0 : 5000, at: 10 + 0.025 * Double(i)), maxStep: 1000)
    }
    expect(!steady, "steps over the limit add no travel")
}

// MARK: Range

/// Asks about a report, then writes what the injector would.
func range(_ pen: inout PenState, _ s: PenState.Sample, tip: Bool = false) -> PenState.RangeChange {
    let change = pen.applyRange(s, rawTipDown: tip, now: s.time)
    switch change {
    case .enter(let eraser): pen.setEraser(eraser); pen.setInRange(true)
    case .leave: pen.setInRange(false); pen.setEraser(false); pen.leaveRange(now: s.time)
    case .flipEnd(let eraser): pen.setEraser(eraser)
    case .none: break
    }
    return change
}

do {
    var pen = PenState()
    expect(range(&pen, sample(inRange: false)) == .none, "out stays out")
    expect(range(&pen, sample()) == .enter(eraser: false), "out, then in, enters")
    expect(range(&pen, sample(at: 10.01)) == .none, "in, then in, changes nothing")
    expect(range(&pen, sample(inRange: false, at: 10.02)) == .leave, "in, then out, leaves")
    expect(range(&pen, sample(inRange: false, at: 10.03)) == .none, "and stays out")
    expect(range(&pen, sample(eraser: true, at: 11)) == .enter(eraser: true), "entering on the eraser")
    expect(range(&pen, sample(at: 11.01)) == .flipEnd(toEraser: false), "a turn in range flips the end")
    expect(range(&pen, sample(eraser: true, at: 11.02)) == .flipEnd(toEraser: true), "and back")
    pen.setEraser(false)  // a tool identity says tip
    expect(range(&pen, sample(eraser: true, at: 11.03)) == .none, "the reports' own end decides a flip")
}

// MARK: Touch gate

do {
    var pen = PenState()
    _ = range(&pen, sample(at: 0))
    _ = range(&pen, sample(at: 0.149))
    expect(!pen.touchPenConfirmedBusy, "a hover under the hold-off isn't busy")
    _ = range(&pen, sample(at: 0.15))
    expect(pen.touchPenConfirmedBusy && pen.touchPenBusyConfirmedAt == 0.15, "at the hold-off it is")
    expect(!pen.touchPenBusyHadTipSinceConfirmed, "with no tip yet")
    _ = range(&pen, sample(pressure: 9, at: 10.2), tip: true)
    expect(pen.touchPenBusyHadTipSinceConfirmed, "a contact marks real use")
    _ = range(&pen, sample(inRange: false, at: 10.3))
    expect(!pen.touchPenConfirmedBusy && pen.penProximityExitTime == 10.3, "leaving clears it and starts the grace")
    expect(pen.touchPenBusyConfirmedAt == 0 && !pen.touchPenBusyHadTipSinceConfirmed, "and resets the episode")
}

do {
    var pen = PenState()
    _ = range(&pen, sample(pressure: 9, at: 10), tip: true)
    expect(pen.touchPenConfirmedBusy && pen.touchPenBusyHadTipSinceConfirmed, "a tip at entry is busy at once")
    var flap = PenState()
    _ = range(&flap, sample(at: 20))
    _ = range(&flap, sample(inRange: false, at: 20.04))
    expect(flap.penProximityExitTime == 0, "a flap shorter than the hold-off doesn't start the grace")
    _ = range(&flap, sample(at: 20.06))
    _ = range(&flap, sample(at: 20.2))
    expect(!flap.touchPenConfirmedBusy, "the hold-off restarts at each entry")
}

// MARK: Tool change

do {
    var pen = PenState()
    expect(!pen.isNewTool(code: 0x0802, serial: 0), "the starting tool isn't new")
    expect(pen.isNewTool(code: 0x0804, serial: 0), "a new code is a new tool")
    pen.setTool(code: 0x0804, serial: 7, isMouse: false)
    expect(pen.toolCode == 0x0804 && pen.toolSerial == 7 && !pen.toolIsMouse, "setting takes the identity")
    expect(!pen.isNewTool(code: 0x0804, serial: 7), "the same code and serial aren't")
    expect(pen.isNewTool(code: 0x0804, serial: 8), "a new serial is: two pens of one model")
    // An Art Pen guessed from its twist, then named by the tablet.
    let isArtPen = { (code: UInt16) in [0x0804, 0x1804, 0x0204].contains(code) }
    pen.setTool(code: 0x0804, serial: 0, isMouse: false)
    expect(!pen.isAnotherPen(code: 0x1804, isArtPen: isArtPen), "its identity names the same pen")
    expect(!pen.isAnotherPen(code: 0x0204, isArtPen: isArtPen), "an Art Pen 2's does too")
    expect(pen.isAnotherPen(code: 0x0842, isArtPen: isArtPen), "a pen that isn't an Art Pen is another")
    expect(pen.isNewTool(code: 0x1804, serial: 7), "apps still hear about it, for its serial")
    pen.setTool(code: 0x1804, serial: 7, isMouse: false)
    expect(!pen.isAnotherPen(code: 0x1804, isArtPen: isArtPen), "the same code isn't another pen")
    expect(pen.isAnotherPen(code: 0x0204, isArtPen: isArtPen), "an Art Pen with a serial gives way to an Art Pen 2")
    pen.setTool(code: 0x0806, serial: 0, isMouse: true)
    expect(pen.toolIsMouse, "a mouse")
}

// MARK: Front app

do {
    var pen = PenState()
    expect(pen.frontAppChanged(tipDown: false) == .nothing, "out of range: nothing")
    pen.setInRange(true)
    expect(pen.frontAppChanged(tipDown: false) == .reannounce, "hovering: re-announce now")
    expect(!pen.proximityOwedToFrontApp, "with nothing owed")
    expect(pen.frontAppChanged(tipDown: true) == .oweUntilLift, "mid-stroke: owe it")
    expect(pen.proximityOwedToFrontApp, "until the lift")
    var mouse = PenState()
    mouse.setInRange(true)
    mouse.setTool(code: 0x0806, serial: 0, isMouse: true)
    expect(mouse.frontAppChanged(tipDown: false) == .nothing, "a mouse: nothing")
}

// MARK: Tip

/// A contact with nothing in the way, unless told otherwise.
func contact(
    _ pen: inout PenState, _ binding: PenState.TipBinding = .click,
    fired: Bool = false, panning: Bool = false, locked: Bool = false
) -> PenState.TipContact {
    let decision = pen.tipContact(binding, firedContactAction: fired, panning: panning, clickLocked: locked)
    pen.setTip(down: true)
    return decision
}

func lift(_ pen: inout PenState, locked: Bool = false) -> PenState.TipLift {
    pen.setTip(down: false)
    return pen.tipLift(clickLocked: locked)
}

do {
    var pen = PenState()
    expect(contact(&pen) == .press(startsClickLock: false), "a click presses")
    expect(lift(&pen) == .release, "and releases")
    expect(contact(&pen, .none) == .swallowNoClick, "None posts no press")
    expect(lift(&pen) == .swallowed, "and no release")
    expect(contact(&pen) == .press(startsClickLock: false), "the next click contact presses")
}

do {
    var pen = PenState()
    expect(contact(&pen, panning: true) == .swallowForPanView, "a Pan View contact grabs")
    expect(lift(&pen) == .swallowed, "and its lift is swallowed after the pan ends")
    expect(contact(&pen, .none, fired: true, panning: true) == .swallowForContactAction,
           "a Require Contact action comes first")
    expect(contact(&pen, .clickLock, panning: true, locked: true) == .swallowForPanView,
           "Pan View comes before Click Lock")
    expect(contact(&pen, .clickLock, fired: true, locked: true) == .swallowForContactAction,
           "and a Require Contact action before ending it")
}

do {
    var pen = PenState()
    expect(contact(&pen, .clickLock) == .press(startsClickLock: true), "Click Lock starts with a press")
    expect(lift(&pen, locked: true) == .keepClickLock, "and holds at the lift")
    expect(contact(&pen, .clickLock, locked: true) == .endClickLock, "the next contact ends it")
    expect(lift(&pen) == .swallowed, "with no second release")
    expect(contact(&pen, .click, locked: true) == .swallowWhileClickLocked, "a lock from a barrel holds a click tip")
    expect(lift(&pen, locked: true) == .swallowed, "its lift is swallowed too")
    expect(contact(&pen, .none, locked: true) == .swallowWhileClickLocked, "and a None tip")
}

do {
    var pen = PenState()
    _ = contact(&pen, .clickLock)
    pen.clickLockReleased()
    expect(lift(&pen) == .swallowed, "a lock ended with the tip down swallows its lift")
    var up = PenState()
    up.clickLockReleased()
    expect(!up.tipClickSwallowed, "a lock ended with the tip up swallows nothing")
}

// MARK: Barrel

/// Routes an edge for a binding of no special kind, unless told otherwise.
func press(_ pen: inout PenState, _ slot: PenState.Slot = .one, down: Bool = true,
           eraser: Bool = false, contact: Bool = false) -> PenState.BarrelRoute {
    _ = pen.updateBarrel(slot, down: down)
    return pen.route(slot, down: down, isEraserBinding: eraser, requiresContact: down && contact)
}

do {
    var pen = PenState()
    expect(pen.updateBarrel(.two, down: true), "a press changes")
    expect(!pen.updateBarrel(.two, down: true), "a repeat doesn't")
    expect(pen.isDown(.two) && !pen.isDown(.one) && !pen.isDown(.three), "only its own slot is down")
    expect(pen.updateBarrel(.two, down: false), "the release changes")
    expect(!pen.isDown(.two), "and clears it")
}

do {
    var pen = PenState()
    expect(press(&pen, contact: true) == .deferUntilContact, "a hovering Require Contact press defers")
    expect(pen.takeContactPending() == 0b001, "contact fires it")
    expect(pen.takeContactPending() == 0, "once per contact")
    expect(pen.takeContactFired() == 0b001, "the lift releases it")
    expect(pen.takeContactPending() == 0b001, "the next contact fires it again")
    expect(press(&pen, down: false) == .releaseContactAction, "a release after contact fired releases the action")
    expect(pen.takeContactFired() == 0, "leaving nothing for the lift")
    expect(press(&pen, .two, contact: true) == .deferUntilContact, "a second deferred press")
    expect(press(&pen, .two, down: false) == .nothingToRelease, "released before contact releases nothing")
    expect(pen.takeContactPending() == 0, "and contact then fires nothing")
    pen.setTip(down: true)
    expect(press(&pen, .three, contact: true) == .fire, "a press with the tip down fires at once")
    expect(press(&pen, .three, down: false) == .fire, "and so does its release")
}

do {
    var pen = PenState()
    pen.setTool(code: 0x0007, serial: 0, isMouse: true)
    expect(press(&pen, .two, contact: true) == .fire, "a mouse tool never defers")
    expect(press(&pen, .three, eraser: true) == .fire, "or switches ends")
}

do {
    var pen = PenState()
    pen.setInRange(true)
    expect(press(&pen, .two, eraser: true) == .eraserSwitch, "an Eraser press switches ends")
    expect(pen.syncBarrelEraser() == .swap(toEraser: true), "to the eraser")
    pen.setEraser(true)
    expect(pen.syncBarrelEraser() == .none, "once")
    pen.setTip(down: true)
    expect(press(&pen, .two, down: false) == .eraserSwitch, "its release switches back")
    expect(pen.syncBarrelEraser() == .none, "but not mid-stroke")
    pen.setTip(down: false)
    expect(pen.syncBarrelEraser() == .swap(toEraser: false), "at the lift")
    pen.setEraser(false)
    expect(pen.syncBarrelEraser() == .none, "once")
}

do {
    var pen = PenState()
    pen.setInRange(true)
    _ = press(&pen, eraser: true)
    _ = pen.syncBarrelEraser()
    pen.setEraser(false)  // a late tool identity resets the end
    expect(pen.syncBarrelEraser() == .swap(toEraser: true), "a reset end switches back while held")
    pen.setInRange(false)
    _ = press(&pen, down: false)
    expect(pen.syncBarrelEraser() == .none, "out of range, nothing to announce")
}

do {
    var pen = PenState()
    _ = pen.applyRange(sample(), rawTipDown: false, now: 0)
    pen.setInRange(true)
    _ = press(&pen, eraser: true)
    expect(pen.syncBarrelEraser() == .swap(toEraser: true), "a barrel Eraser switches")
    pen.setEraser(true)
    expect(pen.applyRange(sample(eraser: true), rawTipDown: false, now: 1) == .flipEnd(toEraser: true),
           "a real flip to the eraser")
    expect(!pen.barrelEraserActive, "takes over from the barrel Eraser")
    _ = press(&pen, down: false)
    expect(pen.syncBarrelEraser() == .none, "so its release leaves the reported end")
}

do {
    var pen = PenState()
    pen.setInRange(true)
    _ = press(&pen, eraser: true)
    _ = pen.syncBarrelEraser()
    _ = press(&pen, .two, contact: true)
    _ = pen.takeContactPending()
    pen.leaveRange(now: 0)
    pen.clearButtonDeferrals()
    expect(!pen.barrelEraserActive && pen.barrelEraserButtons == 0, "leaving clears the barrel Eraser")
    expect(pen.contactDeferredButtons == 0 && pen.contactFiredButtons == 0, "and the deferrals")
}

// MARK: Exit

/// Leaves range in `commitProximityExit`'s order.
func exit(_ pen: inout PenState) -> (tip: PenState.TipExit, buttons: [PenState.ButtonExit]) {
    pen.setEraser(false)
    pen.beginExit()
    let tip = pen.releaseTipForExit()
    pen.leaveRange(now: 0)
    pen.setInRange(false)
    let buttons = PenState.Slot.allCases.map { pen.releaseForExit($0) }
    pen.clearButtonDeferrals()
    return (tip, buttons)
}

do {
    var pen = PenState()
    pen.setInRange(true)
    _ = contact(&pen)
    _ = press(&pen, .two)
    let out = exit(&pen)
    expect(out.tip == .release, "lost proximity releases the tip")
    expect(out.buttons == [.none, .dispatchUp, .none, .none, .none], "and the held button alone")
    expect(!pen.lastTipDown && !pen.isDown(.two) && !pen.inRange, "leaving everything clear")
    expect(exit(&pen) == (PenState.TipExit.none, [.none, .none, .none, .none, .none]), "a second exit releases nothing")
}

do {
    var pen = PenState()
    _ = contact(&pen, .none)
    expect(exit(&pen).tip == .swallowed, "a swallowed contact posts no up at exit")
    expect(!pen.tipClickSwallowed, "and clears the swallow")
    _ = contact(&pen)
    expect(exit(&pen).tip == .release, "so the next contact releases normally")
}

do {
    var pen = PenState()
    pen.setInRange(true)
    _ = pen.frontAppChanged(tipDown: true)
    _ = exit(&pen)
    expect(!pen.proximityOwedToFrontApp, "an exit owes the front app nothing")
}

do {
    var pen = PenState()
    pen.setInRange(true)
    _ = press(&pen)
    expect(exit(&pen).buttons == [.dispatchUp, .none, .none, .none, .none], "a button held across the exit releases")
    pen.setInRange(true)
    expect(pen.updateBarrel(.one, down: true), "re-entering with it held is a new press")
    _ = pen.route(.one, down: true, isEraserBinding: false, requiresContact: false)
    pen.setInRange(true)
    _ = press(&pen, .two, eraser: true)
    _ = pen.syncBarrelEraser()
    _ = exit(&pen)
    expect(!pen.barrelEraserActive && pen.barrelEraserButtons == 0, "an Eraser held at exit clears")
    expect(!pen.isDown(.one) && !pen.isDown(.two) && !pen.isDown(.three), "every bit clear")
}

do {
    var pen = PenState()
    pen.setTool(code: 0x0007, serial: 0, isMouse: true)
    pen.setInRange(true)
    for slot in PenState.Slot.allCases { _ = pen.updateBarrel(slot, down: true) }
    expect(exit(&pen).buttons == Array(repeating: .dispatchUp, count: 5),
           "a mouse's held buttons all release")
    expect(!pen.anyButtonDown, "leaving none down")
    expect(Set(PenState.Slot.allCases.map(\.bit)).count == 5 && PenState.Slot.five.number == 5, "each with its own bit")
}

// MARK: - ModifierMismatchTrail

do {
    let ms: UInt64 = 1_000_000
    var trail = ModifierMismatchTrail()
    expect(!trail.shouldLog(agrees: true, now: 100 * ms), "agreement isn't logged")
    expect(trail.keyChanged(at: 101 * ms, now: 101 * ms) == nil, "nor a key change with no mismatch before it")
    expect(trail.shouldLog(agrees: false, now: 200 * ms), "a mismatch is")
    expect(!trail.shouldLog(agrees: false, now: 201 * ms), "once while it lasts")
    // MockTab's own post makes the two agree before any key moves.
    expect(!trail.shouldLog(agrees: true, now: 202 * ms), "agreement ends it quietly")
    expect(trail.keyChanged(at: 199 * ms, now: 203 * ms) == .init(changedAfterMs: -1, seenAfterMs: 3),
           "a key that changed first was on its way: a race")
    expect(trail.keyChanged(at: 300 * ms, now: 300 * ms) == nil, "only the first key change is timed")
    expect(trail.shouldLog(agrees: false, now: 400 * ms), "a new mismatch is logged again")
    expect(trail.keyChanged(at: 5400 * ms, now: 5401 * ms) == .init(changedAfterMs: 5000, seenAfterMs: 5001),
           "a key pressed much later: the cache was stuck")
    expect(!trail.shouldLog(agrees: false, now: 5402 * ms), "a key change alone doesn't end a mismatch")
}

finish()
