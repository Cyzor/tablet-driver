// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

// main.swift — Checks for PenState's decisions. Run via
// tools/tests/pen-state-tests/run.sh.

import Foundation

func sample(
    inRange: Bool = true, weak: Bool = false, eraser: Bool = false,
    pressure: Int = 0, tilt: Double = 0, x: Int = 0, y: Int = 0, at time: Double = 10
) -> PenState.Sample {
    PenState.Sample(
        inRange: inRange, weak: weak, eraser: eraser, rawPressure: pressure, tilt: tilt,
        x: x, y: y, time: time)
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

// MARK: Weak signal

do {
    var pen = PenState()
    expect(pen.admit(sample(inRange: false, weak: true), steadyStream: false, wasIn: false) == .outOfRange,
           "a weak frame with the pen out is ignored")
    expect(pen.admit(sample(weak: true, at: 5), steadyStream: true, wasIn: false) == .proceed,
           "unless it's part of a steady stream")
    expect(pen.admit(sample(at: 10), steadyStream: false, wasIn: false) == .proceed, "a strong frame goes on")
    expect(pen.lastStrongAt == 10, "and marks the time")
    expect(pen.admit(sample(weak: true, at: 11), steadyStream: false, wasIn: true) == .proceed,
           "weak frames follow a pen in for the limit")
    expect(pen.admit(sample(weak: true, at: 11.01), steadyStream: false, wasIn: true) == .leaveWeakOnly,
           "and past it, the pen leaves")
    expect(pen.lastStrongAt == 10, "weak frames don't mark the time")
    expect(pen.admit(sample(weak: true, at: 12), steadyStream: true, wasIn: true) == .proceed,
           "a steady stream keeps the pen in")
    expect(pen.lastStrongAt == 12, "and marks the time")
    expect(pen.admit(sample(inRange: false, at: 20), steadyStream: false, wasIn: true) == .proceed,
           "a strong out-of-range report goes on")
    expect(pen.lastStrongAt == 12, "without marking the time")
}

/// Weak frames 0.025 s apart, moving 20 counts each; true when the last
/// one completes a steady stream.
func stream(_ pen: inout PenState, frames: Int, from start: Double = 10, x: Int = 0) -> Bool {
    var steady = false
    for i in 0..<frames {
        steady = pen.noteWeakStream(
            sample(weak: true, x: x + 20 * i, at: start + 0.025 * Double(i)), maxStep: 1000)
    }
    return steady
}

do {
    var pen = PenState()
    expect(!stream(&pen, frames: 6), "0.125 s of stream isn't steady yet")
    var full = PenState()
    expect(stream(&full, frames: 8), "0.175 s and 140 counts is steady")
    expect(!full.noteWeakStream(sample(weak: true, x: 160, at: 10.175 + 0.031), maxStep: 1000),
           "a 0.031 s gap restarts it")
}

do {
    var still = PenState()
    var steady = false
    for i in 0..<10 {
        steady = still.noteWeakStream(sample(weak: true, x: i, at: 10 + 0.025 * Double(i)), maxStep: 1000)
    }
    expect(!steady, "a stream that hardly moves isn't steady")
    var jumpy = PenState()
    for i in 0..<10 {
        steady = jumpy.noteWeakStream(
            sample(weak: true, x: i.isMultiple(of: 2) ? 0 : 5000, at: 10 + 0.025 * Double(i)), maxStep: 1000)
    }
    expect(!steady, "steps over the limit add no travel")
}

finish()
