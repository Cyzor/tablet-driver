// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// Double-Click Distance: whether a click lands close enough to the last
/// one, and soon enough after it, to raise the click count.
///
/// Measured as pen travel on the tablet, in points of 1/72 inch, so the
/// setting means the same nib movement on any tablet, mapping, or display.
/// A click without a pen position, such as a touch tap, is judged on screen
/// against the same travel at the pen's current scale.
///
/// Free of AppKit and TabletKit so the checks can compile it.
struct DoubleClickJudge {
    /// Where a click landed: on screen, and for the pen, on the tablet in
    /// millimeters, oriented as mapped.
    struct Click {
        var screen: CGPoint
        var penMM: CGPoint?
        var time: Double
    }

    static let millimetersPerPoint = 25.4 / 72
    /// Off still allows this much travel, in points: a nib wobbles a little
    /// between taps.
    static let minimumTravel: Double = 0.5
    /// Off's allowance on screen, in screen points.
    static let minimumScreenDistance: Double = 2
    /// Screen points per point of travel before the pen has been mapped.
    /// Keeps each label's earlier screen distance, such as 10 for Medium.
    static let fallbackScreenPointsPerPoint: Double = 2.5

    private(set) var last: Click?
    private(set) var count = 0

    /// Records `click` and returns its click count: one more than the last
    /// click's when it lands within `travel` points of it and within
    /// `interval` seconds, else 1. `screenPointsPerMM` is the pen's current
    /// scale, nil before the pen has been mapped.
    mutating func count(_ click: Click, travel: Double, interval: Double, screenPointsPerMM: Double?) -> Int {
        if let last, click.time - last.time < interval,
           Self.isNear(click, last, travel: travel, screenPointsPerMM: screenPointsPerMM) {
            count += 1
        } else {
            count = 1
        }
        last = click
        return count
    }

    /// Whether `a` lands within `travel` points of `b`: on the tablet when
    /// both carry a pen position, else on screen.
    static func isNear(_ a: Click, _ b: Click, travel: Double, screenPointsPerMM: Double?) -> Bool {
        let points = max(travel, minimumTravel)
        if let p = a.penMM, let q = b.penMM {
            return hypot(p.x - q.x, p.y - q.y) < points * millimetersPerPoint
        }
        let screen = screenPointsPerMM.map { points * millimetersPerPoint * $0 }
            ?? points * fallbackScreenPointsPerPoint
        return hypot(a.screen.x - b.screen.x, a.screen.y - b.screen.y) < max(screen, minimumScreenDistance)
    }
}
