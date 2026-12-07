// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

/// One tablet's side of a switch to it from the tablet driving the cursor:
/// the pen reports that arrive before the switch, and the exit the outgoing
/// tablet still owes apps. Free of AppKit and TabletKit so the checks in
/// tools/tests/tablet-switch-tests can compile it.
///
/// The owner keeps it behind a lock. Main records the owed exit before it
/// makes this tablet active; the pen thread takes the handoff, so the old
/// pen leaves before anything from the new one goes out.
struct TabletSwitch<Report, Exit> {
    /// At about 200 reports a second, a few seconds of reports, in case the
    /// switch never comes.
    static var heldLimit: Int { 512 }

    /// Reports from this tablet waiting for the switch, oldest first.
    private(set) var held: [Report] = []
    /// The outgoing tablet's exit, owed before `held` goes out.
    private(set) var owedExit: Exit?

    /// A report while another tablet is active. Holds it while the pen is in
    /// range, and holds an exit after held reports, so the pen that enters
    /// through them also leaves. False when nothing is held.
    mutating func hold(_ report: Report, inRange: Bool) -> Bool {
        guard inRange || !held.isEmpty else { return false }
        if held.count == Self.heldLimit { held.removeFirst() }
        held.append(report)
        return true
    }

    /// Main, as it makes this tablet active: the exit the outgoing tablet
    /// owes.
    mutating func owe(_ exit: Exit) {
        owedExit = exit
    }

    /// The pen thread's half of the switch: the owed exit, then the held
    /// reports in order. Whichever of the pen path and main's queued block
    /// runs first takes it; the other finds nothing.
    mutating func takeHandoff() -> (exit: Exit?, held: [Report]) {
        defer {
            owedExit = nil
            held = []
        }
        return (owedExit, held)
    }
}

extension TabletSwitch: Sendable where Report: Sendable, Exit: Sendable {}
