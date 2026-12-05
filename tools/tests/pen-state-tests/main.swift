// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

// main.swift — Checks for PenState's decisions. Run via
// tools/tests/pen-state-tests/run.sh.

import Foundation

func sample(
    inRange: Bool = true, weak: Bool = false, eraser: Bool = false,
    pressure: Int = 0, tilt: Double = 0
) -> PenState.Sample {
    PenState.Sample(inRange: inRange, weak: weak, eraser: eraser, rawPressure: pressure, tilt: tilt)
}

// MARK: Flat eraser

do {
    var pen = PenState()
    expect(pen.isFlatEraser(sample(eraser: true, tilt: 0.97), limit: 0.97), "a hovering eraser at the limit lies flat")
    var upright = PenState()
    expect(!upright.isFlatEraser(sample(eraser: true, tilt: 0.96), limit: 0.97), "just under the limit counts")
}

do {
    var pen = PenState()
    _ = pen.isFlatEraser(sample(eraser: true, tilt: 0.98), limit: 0.97)
    expect(pen.isFlatEraser(sample(eraser: true, tilt: 0.93), limit: 0.97), "once flat, 0.93 stays flat")
    expect(pen.isFlatEraser(sample(eraser: true, tilt: 0.921), limit: 0.97), "just over the release stays flat")
    expect(!pen.isFlatEraser(sample(eraser: true, tilt: 0.91), limit: 0.97), "under the release counts again")
    expect(!pen.isFlatEraser(sample(eraser: true, tilt: 0.95), limit: 0.97), "and needs the full limit to lie flat again")
}

do {
    var pen = PenState()
    expect(!pen.isFlatEraser(sample(eraser: true, pressure: 1, tilt: 0.99), limit: 0.97), "an eraser in contact always counts")
    expect(!pen.isFlatEraser(sample(tilt: 0.99), limit: 0.97), "the tip end never lies flat")
    expect(!pen.isFlatEraser(sample(inRange: false, eraser: true, tilt: 0.99), limit: 0.97), "out of range isn't flat")
    expect(!pen.isFlatEraser(sample(eraser: true, tilt: 0.99), limit: 1), "a limit of 1 turns it off")
    expect(!pen.isFlatEraser(sample(eraser: true, tilt: 1), limit: 1.5), "a limit over 1 turns it off")
}

do {
    var pen = PenState()
    _ = pen.isFlatEraser(sample(eraser: true, tilt: 0.99), limit: 0.97)
    expect(pen.isFlatEraser(sample(weak: true, eraser: true, tilt: 0), limit: 0.97), "a weak frame keeps a flat decision")
    var upright = PenState()
    expect(!upright.isFlatEraser(sample(weak: true, eraser: true, tilt: 0.99), limit: 0.97), "and an upright one")
    _ = pen.isFlatEraser(sample(eraser: true, pressure: 5, tilt: 0.99), limit: 0.97)
    expect(!pen.isFlatEraser(sample(eraser: true, tilt: 0.95), limit: 0.97), "contact ends a flat run")
}

finish()
