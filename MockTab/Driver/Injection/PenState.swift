// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The pen's state decisions, apart from the events they lead to: the
/// injector asks, then posts. Value fields only, so a pen report never
/// allocates, and free of AppKit and TabletKit so the checks in
/// tools/tests/pen-state-tests can compile it.
///
/// The injector owns the only instance and reads and writes it on the pen
/// thread.
struct PenState {
    /// What a decision needs from one pen report.
    struct Sample {
        var inRange: Bool
        /// A frame from the edge of range (`TabletPoint.weakSignal`).
        var weak: Bool
        var eraser: Bool
        /// Raw pressure, before any curve: hover reads exactly 0.
        var rawPressure: Int
        /// The larger of the two tilts, each -1...1.
        var tilt: Double
        /// Tablet counts.
        var x: Int
        var y: Int
        /// Uptime of the report.
        var time: Double
    }

    // MARK: Flat eraser

    /// How far under the flat limit the tilt must fall before the eraser
    /// counts again.
    static let eraserFlatRelease = 0.05

    /// Whether the eraser end is being ignored as flat.
    private(set) var flatEraserIgnored = false

    /// Whether `sample` comes from a hovering eraser end lying flat, held for
    /// typing or turning over rather than erasing. Tilt must reach `limit` to
    /// count, then fall `eraserFlatRelease` under it to count again; contact
    /// always counts. A `limit` of 1 or more turns this off. Weak frames keep
    /// the decision as it stands.
    mutating func isFlatEraser(_ sample: Sample, limit: Double) -> Bool {
        guard limit < 1 else { return false }
        if !sample.weak {
            if sample.inRange && sample.eraser && sample.rawPressure == 0 {
                flatEraserIgnored = sample.tilt >= (flatEraserIgnored ? limit - Self.eraserFlatRelease : limit)
            } else {
                flatEraserIgnored = false
            }
        }
        return flatEraserIgnored
    }

    // MARK: Weak signal

    /// Weak frames alone keep the pen in range this long at most: sparse
    /// ones can trickle in after the pen has gone.
    static let weakSignalLimit = 1.0

    /// A pen without an eraser end that the tablet senses continuously, but
    /// never calls in range, is the pen hovering a little too high: a CTL-x100
    /// kept up such a stream at its full rate for 19 s while the cursor sat
    /// still. Weak frames no more than `weakStreamGap` apart for
    /// `weakStreamSpan`, having moved `weakStreamTravel` tablet counts, bring
    /// that pen in, and keep it in while they last. Pens with an eraser keep
    /// `weakSignalLimit`: a sideways one sends weak streams that lead astray.
    static let weakStreamGap = 0.03
    static let weakStreamSpan = 0.15
    static let weakStreamTravel = 100

    /// Uptime of the last report with the pen fully in range.
    private(set) var lastStrongAt = 0.0
    private var weakStreamSince = 0.0
    private var lastWeakAt = 0.0
    /// Path traveled by the stream, counting only steps a pen could take:
    /// the jump to where a stream resumes doesn't count.
    private var weakStreamLast = (x: 0, y: 0)
    private var weakStreamTraveled = 0

    /// Tracks the run of weak frames, given one; true once the run has lasted
    /// `weakStreamSpan` and moved `weakStreamTravel`. Steps over `maxStep`
    /// add no travel. Whether the pen lacks an eraser end is the caller's
    /// check.
    mutating func noteWeakStream(_ sample: Sample, maxStep: Int) -> Bool {
        if sample.time - lastWeakAt > Self.weakStreamGap {
            weakStreamSince = sample.time
            weakStreamTraveled = 0
        } else {
            let step = Swift.max(abs(sample.x - weakStreamLast.x), abs(sample.y - weakStreamLast.y))
            if step <= maxStep { weakStreamTraveled += step }
        }
        weakStreamLast = (sample.x, sample.y)
        lastWeakAt = sample.time
        return sample.time - weakStreamSince >= Self.weakStreamSpan
            && weakStreamTraveled >= Self.weakStreamTravel
    }

    enum Admission: Equatable {
        /// A weak frame with the pen out: ignore it.
        case outOfRange
        case proceed
        /// Weak frames only, for longer than `weakSignalLimit`: the pen has left.
        case leaveWeakOnly
    }

    /// Whether a report goes on. A weak frame follows a pen already in
    /// (`wasIn`), for `weakSignalLimit` at most, unless it's part of a
    /// steady stream, which also brings the pen in.
    mutating func admit(_ sample: Sample, steadyStream: Bool, wasIn: Bool) -> Admission {
        if sample.weak && !steadyStream && !wasIn { return .outOfRange }
        if sample.inRange && (!sample.weak || steadyStream) { lastStrongAt = sample.time }
        if sample.weak && sample.time - lastStrongAt > Self.weakSignalLimit { return .leaveWeakOnly }
        return .proceed
    }
}
