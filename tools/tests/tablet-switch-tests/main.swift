// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

// main.swift — Checks for TabletSwitch. Run via
// tools/tests/tablet-switch-tests/run.sh.

typealias Switch = TabletSwitch<Int, String>

let silence = 2.0

func reading(
    inRange: Bool = true, weak: Bool = false, contact: Bool = false, at time: Double
) -> Switch.Reading {
    Switch.Reading(inRange: inRange, weak: weak, contact: contact, time: time)
}

/// Notes each reading in turn and returns which ones start using the tablet.
func starts(_ s: inout Switch, _ readings: [Switch.Reading]) -> [Bool] {
    readings.map { s.noteReport($0, silence: silence) }
}

// MARK: What starts using a tablet

do {
    var s = Switch()
    expectEqual(starts(&s, [reading(at: 1), reading(at: 1.006), reading(at: 1.012)]), [true, false, false],
                "a pen coming into range starts once, then rests")
}

do {
    var s = Switch()
    expectEqual(starts(&s, [reading(at: 1), reading(inRange: false, at: 1.1), reading(at: 1.2)]),
                [true, false, true], "a pen that leaves and comes back starts again")
}

do {
    var s = Switch()
    expectEqual(starts(&s, [reading(at: 1), reading(contact: true, at: 1.1), reading(contact: true, at: 1.2),
                            reading(at: 1.3), reading(contact: true, at: 1.4)]),
                [true, true, false, false, true], "each touch-down starts; holding contact doesn't")
}

do {
    var s = Switch()
    expectEqual(starts(&s, [reading(weak: true, at: 1), reading(weak: true, at: 1.006), reading(at: 1.012)]),
                [false, false, true], "edge-of-range frames don't bring the pen in; the first full frame does")
    var resting = Switch()
    expectEqual(starts(&resting, [reading(at: 1), reading(weak: true, at: 1.1), reading(at: 1.2)]),
                [true, false, false], "a resting pen flickering to the edge doesn't arrive again")
}

do {
    var s = Switch()
    expectEqual(starts(&s, [reading(at: 1), reading(at: 1 + silence + 0.1)]), [true, true],
                "after a silence longer than the limit, the pen counts as arriving")
    var steady = Switch()
    expectEqual(starts(&steady, [reading(at: 1), reading(at: 1 + silence - 0.1)]), [true, false],
                "a shorter gap doesn't")
}

// MARK: Reports while another tablet is active

do {
    var s = Switch()
    expectEqual(s.inactiveReport(1, starts: false), .ignore, "a resting pen's report is ignored")
    expect(s.held.isEmpty && !s.switchRequested, "and nothing waits")
    expectEqual(s.inactiveReport(2, starts: true), .holdAndSwitch, "a start asks for the switch")
    expectEqual(s.inactiveReport(3, starts: false), .hold, "later reports wait for it")
    expectEqual(s.inactiveReport(4, starts: true), .hold, "a second start doesn't ask again")
    expectEqual(s.held, [2, 3, 4], "in order")
}

// MARK: A mouse moved while another tablet is active

do {
    var s = Switch()
    func moved(_ x: Int, _ y: Int, at time: Double) -> Bool { s.mouseMoved(x: x, y: y, time: time, distance: 195) }
    // A PTH-850's KC-100 at rest reads within about 10 units, at 200 Hz.
    let resting = (0..<2000).filter { moved(22222 + $0 % 9, 18840 + $0 % 7, at: 1 + Double($0) * 0.005) }
    expect(resting.isEmpty, "a resting mouse never asks")
    let creeping = (0..<400).filter { moved(22222 + $0, 18840, at: 20 + Double($0) * 0.005) }
    expect(creeping.isEmpty, "nor one creeping 100 units in half a second")
    let pushed = (0..<40).first { moved(30000 + $0 * 14, 18840 + $0 * 14, at: 30 + Double($0) * 0.005) }
    expectEqual(pushed, 10, "one pushed about a millimeter does, once it has gone that far")
    expect(!moved(40000, 9000, at: 40), "a new place after a pause is a new rest, not a move")
}

// MARK: The handoff

do {
    var s = Switch()
    _ = s.inactiveReport(1, starts: true)
    _ = s.inactiveReport(2, starts: false)
    s.owe("A leaves")
    let handoff = s.takeHandoff()
    expectEqual(handoff.exit, "A leaves", "the owed exit comes with the handoff")
    expectEqual(handoff.held, [1, 2], "and the held reports after it, in order")
    let again = s.takeHandoff()
    expect(again.exit == nil && again.held.isEmpty, "whoever takes second finds nothing")
    expect(!s.switchRequested, "the handoff ends the request")
    expectEqual(s.inactiveReport(3, starts: false), .ignore, "so a resting pen is ignored again")
}

do {
    var s = Switch()
    _ = s.inactiveReport(0, starts: true)
    for i in 1..<(Switch.heldLimit + 3) { _ = s.inactiveReport(i, starts: false) }
    expectEqual(s.held.count, Switch.heldLimit, "held reports stop at the limit")
    expectEqual(s.held.first, 3, "the oldest give way")
}

finish()
