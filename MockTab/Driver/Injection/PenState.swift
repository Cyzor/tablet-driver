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
}
