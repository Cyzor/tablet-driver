// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

// main.swift — Checks for TabletSwitch. Run via
// tools/tests/tablet-switch-tests/run.sh.

typealias Switch = TabletSwitch<Int, String>

// MARK: Holding and the handoff

do {
    var s = Switch()
    expect(!s.hold(1, inRange: false), "an out-of-range report with nothing held isn't held")
    expect(s.hold(2, inRange: true), "a report in range is held")
    expect(s.hold(3, inRange: false), "an exit after held reports joins them")
    let handoff = s.takeHandoff()
    expectEqual(handoff.held, [2, 3], "held reports go out in order")
    expect(handoff.exit == nil, "no exit owed without a switch from another tablet")
    expect(s.takeHandoff().held.isEmpty, "the handoff is taken once")
}

do {
    var s = Switch()
    _ = s.hold(1, inRange: true)
    s.owe("A leaves")
    let handoff = s.takeHandoff()
    expectEqual(handoff.exit, "A leaves", "the owed exit comes with the handoff")
    expectEqual(handoff.held, [1], "and the held reports after it")
    let again = s.takeHandoff()
    expect(again.exit == nil && again.held.isEmpty, "whoever takes second finds nothing")
}

do {
    var s = Switch()
    for i in 0..<(Switch.heldLimit + 3) { _ = s.hold(i, inRange: true) }
    expectEqual(s.held.count, Switch.heldLimit, "held reports stop at the limit")
    expectEqual(s.held.first, 3, "the oldest give way")
}

finish()
