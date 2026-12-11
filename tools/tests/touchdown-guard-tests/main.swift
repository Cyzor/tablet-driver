// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

// main.swift — Checks for Drag Threshold's touchdown guard (issue #26: taps
// turning into drags). Run via tools/tests/touchdown-guard-tests/run.sh.

import Foundation

private let guardOn = TouchdownGuard(radius: 5)

// Within both limits: held.
expect(guardOn.holds(elapsed: 0, travel: 0), "a contact's first sample is held")
expect(guardOn.holds(elapsed: 0.1, travel: 4), "a small wobble during a tap is held")
expect(guardOn.holds(elapsed: 0.149, travel: 5), "travel exactly at the radius is held")

// Past the radius: lets go at once.
expect(!guardOn.holds(elapsed: 0.01, travel: 5.1), "travel past the radius lets the drag go")

// Past the hold time: lets go however little the pen moved.
expect(!guardOn.holds(elapsed: 0.150, travel: 0), "at exactly 150 ms a still pen lets go")
expect(!guardOn.holds(elapsed: 0.3, travel: 1), "a slow start isn't pinned after the hold time")
expect(!guardOn.holds(elapsed: 2, travel: 0), "a long press isn't pinned")
expect(TouchdownGuard.defaultRadius == 5, "Drag Threshold defaults to 5 pt")

// Radius on dense mappings: a small tablet on a large display.
private func radius(_ setting: Double, _ perMM: Double?) -> Double {
    TouchdownGuard.radius(setting: setting, screenPointsPerMM: perMM)
}
expectEqual(radius(5, 8.2), 5, "a large tablet on a large display keeps the setting")
expectEqual(radius(5, 10), 5, "the setting applies as is up to 10 pt/mm")
expectClose(radius(5, 20.2), 10.1, 1e-9, "a Graphire 3 on 2560 pt grows to 0.5 mm of pen travel")
expectEqual(radius(5, 40), 15, "growth stops at 15 pt")
expectEqual(radius(12, 20), 15, "a larger setting also stops at 15 pt")
expectEqual(radius(15, 40), 15, "the largest setting stays as is")
expectEqual(radius(0, 20), 0, "Off stays off on a dense mapping")
expectEqual(radius(5, nil), 5, "before the pen is mapped, the setting applies")
expectEqual(radius(3, 0.5), 3, "a sparse mapping never shrinks the setting")

// Off.
expect(!TouchdownGuard(radius: 0).holds(elapsed: 0, travel: 0), "radius 0 never holds")
expect(!TouchdownGuard(radius: -1).holds(elapsed: 0, travel: 0), "a negative radius never holds")

finish()
