// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

/// One tablet's side of a switch to it from the tablet driving the cursor:
/// when its pen asks for the cursor, the reports that arrive before the
/// switch, and the exit the outgoing tablet still owes apps. Free of AppKit
/// and TabletKit so the checks in tools/tests/tablet-switch-tests can
/// compile it.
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
    /// This tablet asked main for the switch and hasn't been handed over yet.
    private(set) var switchRequested = false

    /// What one report says about the pen, from its raw fields.
    struct Reading: Equatable {
        var inRange: Bool
        /// A frame from the edge of range: it neither brings the pen in nor
        /// takes it out.
        var weak: Bool
        /// The tip touches, or a mouse tool's first button is down.
        var contact: Bool
        /// Uptime of the report.
        var time: Double
    }

    /// The pen is in range, by the last report that wasn't from the edge.
    private var sensed = false
    private var touching = false
    private var lastReportAt = -Double.infinity

    /// Follows the pen through every report, active or not. True when the
    /// report starts using this tablet: the pen comes into range, or touches
    /// down. A pen resting in range does neither, so it never takes the
    /// cursor from another tablet; a mouse also starts by moving
    /// (`mouseMoved`). A tablet silent for `silence` counts its
    /// pen as gone: some send no report as the pen leaves.
    mutating func noteReport(_ r: Reading, silence: Double) -> Bool {
        let gone = r.time - lastReportAt > silence
        lastReportAt = r.time
        let arrives = r.inRange && !r.weak && (!sensed || gone)
        let touches = r.inRange && r.contact && (!touching || gone)
        if !r.inRange {
            sensed = false
        } else if !r.weak {
            sensed = true
        }
        touching = r.inRange && r.contact
        return arrives || touches
    }

    /// Where a resting mouse was, and when; see `mouseMoved`.
    private var mouseRest: (x: Int, y: Int, time: Double)?

    /// Whether a mouse on this tablet has been moved, rather than jostled:
    /// `distance` units within half a second. A mouse stays in range when
    /// it's let go, so unlike a pen it never arrives.
    mutating func mouseMoved(x: Int, y: Int, time: Double, distance: Int) -> Bool {
        guard let rest = mouseRest, time - rest.time < 0.5 else {
            mouseRest = (x, y, time)
            return false
        }
        let (dx, dy) = (x - rest.x, y - rest.y)
        guard dx * dx + dy * dy >= distance * distance else { return false }
        mouseRest = nil
        return true
    }

    enum Inactive: Equatable {
        /// Not a start, and no switch waiting: another tablet keeps the cursor.
        case ignore
        /// Held for the switch already asked for.
        case hold
        /// Held, and the first of this tablet's reports to ask for the switch.
        case holdAndSwitch
    }

    /// A report while another tablet is active. `starts` is `noteReport`'s
    /// answer for it. Once a switch is asked for, every report waits for it,
    /// an exit included, so the pen that enters through them also leaves.
    mutating func inactiveReport(_ report: Report, starts: Bool) -> Inactive {
        let decision: Inactive
        if switchRequested {
            decision = .hold
        } else if starts {
            switchRequested = true
            decision = .holdAndSwitch
        } else {
            return .ignore
        }
        if held.count == Self.heldLimit { held.removeFirst() }
        held.append(report)
        return decision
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
            switchRequested = false
        }
        return (owedExit, held)
    }
}

extension TabletSwitch: Sendable where Report: Sendable, Exit: Sendable {}
