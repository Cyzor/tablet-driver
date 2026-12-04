// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

// main.swift — Checks for Double-Click Distance, measured as pen travel.
// Run via tools/tests/double-click-tests/run.sh.

import CoreGraphics
import Foundation

typealias Click = DoubleClickJudge.Click
let mmPerPoint = 25.4 / 72

func pen(_ x: Double, _ y: Double, screen: CGPoint = .zero, at t: Double) -> Click {
    Click(screen: screen, penMM: CGPoint(x: x, y: y), time: t)
}
func tap(_ x: Double, _ y: Double, at t: Double) -> Click {
    Click(screen: CGPoint(x: x, y: y), penMM: nil, time: t)
}

// Pen after pen: judged on the tablet, whatever the screen says.
do {
    var j = DoubleClickJudge()
    let medium = 4.0  // 1.41 mm
    expectEqual(j.count(pen(10, 10, at: 0), travel: medium, interval: 0.5, screenPointsPerMM: 7), 1, "first click")
    expectEqual(j.count(pen(11, 10, screen: CGPoint(x: 500, y: 0), at: 0.2), travel: medium, interval: 0.5, screenPointsPerMM: 7),
                2, "1 mm on the tablet counts, however far the screen point moved")
    expectEqual(j.count(pen(13, 10, at: 0.4), travel: medium, interval: 0.5, screenPointsPerMM: 7),
                1, "2 mm on the tablet starts over at Medium")
    expectEqual(j.count(pen(13, 10, at: 1.0), travel: medium, interval: 0.5, screenPointsPerMM: 7),
                1, "too late starts over")
}

// Travel limits, in millimeters.
do {
    func near(_ dx: Double, travel: Double) -> Bool {
        DoubleClickJudge.isNear(pen(dx, 0, at: 0), pen(0, 0, at: 0), travel: travel, screenPointsPerMM: nil)
    }
    expect(near(9 * mmPerPoint - 0.01, travel: 9), "Max allows just under 3.2 mm")
    expect(!near(9 * mmPerPoint, travel: 9), "Max stops at 3.2 mm")
    expect(near(0.17, travel: 0), "Off still allows a 0.17 mm wobble")
    expect(!near(0.18, travel: 0), "Off allows no more than 0.5 pt")
    expect(!near(0.18, travel: -3), "a negative value counts as Off")
}

// Anisotropic and turned tablets arrive already oriented in millimeters;
// the judge measures straight-line travel.
expect(DoubleClickJudge.isNear(pen(0.8, 0.8, at: 0), pen(0, 0, at: 0), travel: 4, screenPointsPerMM: nil),
       "1.13 mm diagonally is within Medium")
expect(!DoubleClickJudge.isNear(pen(1.2, 1.2, at: 0), pen(0, 0, at: 0), travel: 4, screenPointsPerMM: nil),
       "1.7 mm diagonally is past Medium")

// Without a pen position on either side: judged on screen at the pen's scale.
do {
    // Medium at 7 screen points per mm: 1.41 mm is 9.9 screen points.
    expect(DoubleClickJudge.isNear(tap(9.8, 0, at: 0), tap(0, 0, at: 0), travel: 4, screenPointsPerMM: 7),
           "a touch tap 9.8 pt away counts at Medium and 7 pt/mm")
    expect(!DoubleClickJudge.isNear(tap(10, 0, at: 0), tap(0, 0, at: 0), travel: 4, screenPointsPerMM: 7),
           "a touch tap 10 pt away doesn't")
    expect(!DoubleClickJudge.isNear(pen(0, 0, screen: CGPoint(x: 30, y: 0), at: 0), tap(0, 0, at: 0),
                                    travel: 4, screenPointsPerMM: 7),
           "a pen click after a tap is judged on screen")
    // Before the pen has been mapped, each point of travel is 2.5 screen points.
    expect(DoubleClickJudge.isNear(tap(9.9, 0, at: 0), tap(0, 0, at: 0), travel: 4, screenPointsPerMM: nil),
           "unmapped Medium allows just under 10 screen points")
    expect(!DoubleClickJudge.isNear(tap(10, 0, at: 0), tap(0, 0, at: 0), travel: 4, screenPointsPerMM: nil),
           "unmapped Medium stops at 10 screen points")
    // Off keeps its 2-point screen allowance at any scale.
    expect(DoubleClickJudge.isNear(tap(1.9, 0, at: 0), tap(0, 0, at: 0), travel: 0, screenPointsPerMM: 1),
           "Off allows 1.9 screen points")
    expect(!DoubleClickJudge.isNear(tap(2, 0, at: 0), tap(0, 0, at: 0), travel: 0, screenPointsPerMM: 1),
           "Off stops at 2 screen points")
}

// Triple clicks keep counting.
do {
    var j = DoubleClickJudge()
    for (i, t) in [0.0, 0.2, 0.4].enumerated() {
        expectEqual(j.count(pen(5, 5, at: t), travel: 4, interval: 0.5, screenPointsPerMM: nil), i + 1, "click \(i + 1)")
    }
}

finish()
