// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Drag Threshold: holds a contact's drags for its first moments, so a quick
/// tap whose nib wobbles still clicks where it touched down.
///
/// Measured in screen points, as apps tell a click from a drag, so the most
/// the cursor waits behind the pen is the radius on any mapping. A small
/// tablet mapped to a large display turns the same nib wobble into more
/// points, so past `densePointsPerMM` the radius grows with the mapping, up
/// to `largestScaledRadius` (`radius(setting:screenPointsPerMM:)`).
///
/// The hold ends at whichever comes first, the radius or `holdSeconds`, so a
/// drag or stroke never waits longer than that. The guard loses nothing the
/// pen does while it holds: a stroke replays the held samples where and when
/// they happened, and a tap posts their pressure where it touched down.
///
/// Free of AppKit and TabletKit so the checks can compile it.
struct TouchdownGuard {
    /// Radius in points. 0 turns the guard off.
    var radius: Double
    /// Longest a contact holds, however little it travels.
    static let holdSeconds: Double = 0.150
    /// Drag Threshold's default, in points.
    static let defaultRadius: Double = 5
    /// Mapping density, in screen points per millimeter of pen travel, up to
    /// which the setting applies as is.
    static let densePointsPerMM: Double = 10
    /// The most the radius grows to on a dense mapping.
    static let largestScaledRadius: Double = 15

    /// The radius for Drag Threshold `setting` on a mapping of
    /// `screenPointsPerMM`: the setting, grown in step with the mapping past
    /// `densePointsPerMM`, never above `largestScaledRadius` unless the
    /// setting is. Off stays off, and an unknown mapping keeps the setting.
    static func radius(setting: Double, screenPointsPerMM: Double?) -> Double {
        guard setting > 0, let perMM = screenPointsPerMM, perMM > densePointsPerMM else { return setting }
        return max(setting, min(largestScaledRadius, setting * perMM / densePointsPerMM))
    }

    /// Whether a contact `elapsed` seconds old, `travel` points from its
    /// touchdown point, should still hold its drags.
    func holds(elapsed: Double, travel: Double) -> Bool {
        radius > 0 && elapsed < Self.holdSeconds && travel <= radius
    }
}
