// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab Authors
// SPDX-License-Identifier: GPL-3.0-or-later

// HIDCaptureCondenseTests.swift — Standalone checks for HIDCapture.Condenser,
// the run-collapse/transition-preservation logic behind the "Record Raw Data…"
// capture tool.
//
// This runs as a small executable compiled
// against the real HIDCapture.swift. Run via
// tools/tests/hid-capture-condense-tests/run.sh. Exits non-zero on the first
// failure.

import Foundation
import TabletKit

// MARK: - Sample builders

private func penPoint(
    x: Int, y: Int, pressure: Int = 0, inProximity: Bool = true, eraser: Bool = false,
    penButton1: Bool = false, rotation: Double = 0, hoverDistance: Int = 0
) -> TabletPoint {
    var point = TabletPoint(
        x: x, y: y, maxX: 15200, maxY: 9500, pressure: pressure, maxPressure: 4095,
        tiltX: 0, tiltY: 0, penButton1: penButton1, penButton2: false, eraser: eraser,
        inProximity: inProximity, hoverDistance: hoverDistance)
    point.rotation = rotation
    return point
}

private func sample(
    at elapsed: TimeInterval, id: UInt8 = 0x1F, x: Int, y: Int, pressure: Int = 0,
    inProximity: Bool = true, eraser: Bool = false, penButton1: Bool = false,
    rotation: Double = 0, hoverDistance: Int = 0,
    decoded: [TabletEvent]? = nil
) -> HIDCapture.Sample {
    let results = decoded ?? [.pen(penPoint(x: x, y: y, pressure: pressure, inProximity: inProximity, eraser: eraser, penButton1: penButton1, rotation: rotation, hoverDistance: hoverDistance))]
    return HIDCapture.Sample(
        elapsed: elapsed, tag: "Test Device", reportID: id, length: 18,
        hex: "1F 01 00 \(x) 00 \(y)", decoded: results,
        signature: HIDCapture.signature(for: results))
}

/// A report whose bytes are all the log has: nothing read it, or an unknown
/// tablet's decoder did, which is a guess.
private func raw(at elapsed: TimeInterval, _ hex: String, decoded: [TabletEvent] = []) -> HIDCapture.Sample {
    var signature = HIDCapture.signature(for: decoded)
    signature.keepsEveryChange = true
    return HIDCapture.Sample(
        elapsed: elapsed, tag: "Unknown Tablet", reportID: UInt8(hex.prefix(2), radix: 16)!, length: (hex.count + 1) / 3,
        hex: hex, decoded: decoded, signature: signature)
}

/// Matches the old one-shot `HIDCapture.condense(_:)` this file's tests were
/// originally written against: feed everything in one batch, then close out
/// whatever run is still open. Most tests don't care about flush boundaries,
/// so this keeps them simple; the flush-continuity tests below call
/// `feed`/`finish` directly across multiple batches instead.
private func condenseAll(_ samples: [HIDCapture.Sample]) -> [String] {
    var condenser = HIDCapture.Condenser()
    var lines = condenser.feed(samples)
    lines.append(contentsOf: condenser.finish())
    return lines
}

// MARK: - Tests

// A run of steady-state samples (same proximity/button/eraser state, only
// position/pressure moving) collapses to one line, not one per sample.
do {
    let samples = (0..<50).map { i in
        sample(at: TimeInterval(i) * 0.01, x: 1000 + i * 10, y: 2000 + i * 5)
    }
    let lines = condenseAll(samples)
    expect(lines.count == 1, "expected steady-state run of 50 to collapse to 1 line, got \(lines.count)")
    expect(lines.first?.contains("×50") == true, "collapsed line should report the run count: \(lines.first ?? "")")
    expect(lines.first?.contains("x:1000-1490") == true, "collapsed line should carry the observed X range: \(lines.first ?? "")")
}

// A proximity transition (pen lifts) must break the run and appear verbatim,
// not get folded into either the run before or after it.
do {
    var samples = (0..<10).map { i in sample(at: TimeInterval(i) * 0.01, x: 1000, y: 2000, inProximity: true) }
    samples.append(sample(at: 0.11, x: 1000, y: 2000, inProximity: false))
    samples.append(contentsOf: (0..<10).map { i in sample(at: 0.12 + TimeInterval(i) * 0.01, x: 1000, y: 2000, inProximity: true) })
    let lines = condenseAll(samples)
    // Both the exit (true→false) and the re-entry (false→true) are
    // transitions in their own right: run, exit-line, enter-line, run.
    expect(lines.count == 4, "expected run, exit, enter, run (4 lines), got \(lines.count): \(lines)")
    if lines.count == 4 {
        expect(lines[0].contains("×10"), "first run should show ×10: \(lines[0])")
        expect(!lines[1].contains("×"), "proximity-exit transition line must be verbatim (no × count): \(lines[1])")
        expect(!lines[2].contains("×"), "proximity-enter transition line must be verbatim (no × count): \(lines[2])")
        expect(lines[3].contains("×9"), "second run should show ×9 (one sample consumed by the enter transition): \(lines[3])")
    }
}

// A button-down edge must break the run even though position is unchanged.
do {
    var samples = (0..<5).map { i in sample(at: TimeInterval(i) * 0.01, x: 1000, y: 2000, penButton1: false) }
    samples.append(sample(at: 0.06, x: 1000, y: 2000, penButton1: true))
    samples.append(contentsOf: (0..<5).map { i in sample(at: 0.07 + TimeInterval(i) * 0.01, x: 1000, y: 2000, penButton1: true) })
    let lines = condenseAll(samples)
    expect(lines.count == 3, "expected run, button-down transition, run (3 lines), got \(lines.count): \(lines)")
}

// A one-shot event (toolEnter) is always a transition, even if the pen
// signature fields didn't change from the previous sample.
do {
    var samples = [sample(at: 0.0, x: 1000, y: 2000)]
    samples.append(
        HIDCapture.Sample(
            elapsed: 0.01, tag: "Test Device", reportID: 0x1F, length: 18, hex: "1F 01",
            decoded: [.tool(ToolEvent(identity: ToolIdentity(serial: 12345, toolCode: 0x0842, isEraser: false, isMouse: false), phase: .enter))],
            signature: HIDCapture.signature(for: [
                .tool(ToolEvent(identity: ToolIdentity(serial: 12345, toolCode: 0x0842, isEraser: false, isMouse: false), phase: .enter))
            ])))
    samples.append(sample(at: 0.02, x: 1000, y: 2000))
    let lines = condenseAll(samples)
    expect(lines.count == 3, "toolEnter must force a standalone verbatim line, got \(lines.count): \(lines)")
}

// Interleaved report IDs (e.g. a pen stream and a periodic status report)
// must not reset each other's run just because delivery order alternates.
do {
    var samples: [HIDCapture.Sample] = []
    for i in 0..<20 {
        samples.append(sample(at: TimeInterval(i) * 0.01, id: 0x1F, x: 1000 + i, y: 2000))
        if i % 5 == 0 {
            samples.append(
                HIDCapture.Sample(
                    elapsed: TimeInterval(i) * 0.01 + 0.001, tag: "Test Device", reportID: 0x13, length: 9,
                    hex: "13 50 00", decoded: [.device(.battery(percent: 80, charging: false))],
                    signature: HIDCapture.signature(for: [.device(.battery(percent: 80, charging: false))])))
        }
    }
    let lines = condenseAll(samples)
    let penLines = lines.filter { $0.contains("ID=1F") }
    expect(penLines.count == 1, "interleaved 0x13 status reports must not fragment the 0x1F run, got \(penLines.count) pen lines: \(penLines)")
}

// Which reports keep every change: any that decodes to nothing, unless its
// decoder lists it, as for a pen out of range, and all of an unknown tablet's.
do {
    func keeps(_ reportID: UInt8, _ format: ReportFormat, events: [TabletEvent] = [], isGuess: Bool = false) -> Bool {
        HIDCapture.keepsEveryChange(events, reportID: reportID, format: format, isGuess: isGuess)
    }
    let pen: [TabletEvent] = [.pen(penPoint(x: 1, y: 1))]
    expect(!keeps(0x10, .intuosV2), "a decoder that lists the report has read it")
    expect(keeps(0x44, .intuosV2), "one that lists others hasn't")
    expect(keeps(0x02, .xencelabs), "nor has one with no list")
    expect(!keeps(0x02, .xencelabs, events: pen), "a report that decodes was read")
    expect(keeps(0x10, .intuosV2, isGuess: true), "an unknown tablet's list may be wrong")
    expect(keeps(0x02, .intuosV1, events: pen, isGuess: true), "and so may its decode")
}

// Every change keeps its own line, however fast the reports come and whatever
// a guessed decoder made of them.
for decoded in [[], [TabletEvent.pen(penPoint(x: 5, y: 5))]] {
    let lines = condenseAll((0..<200).map { raw(at: Double($0) * 0.005, String(format: "44 C1 %02X", $0), decoded: decoded) })
    expect(lines.count == 200, "200 different reports must keep 200 lines, got \(lines.count)")
    expect(lines.last?.contains("  44 C1 C7") == true, "each with its bytes: \(lines.last ?? "")")
}

// Identical ones share a line that shows their bytes.
do {
    let hexes = Array(repeating: "37 00 00", count: 5) + Array(repeating: "37 01 00", count: 4)
    let lines = condenseAll(hexes.enumerated().map { raw(at: Double($0.offset) * 0.005, $0.element) })
    expect(lines.count == 3, "a run, the change, and a run: \(lines)")
    expect(lines.first?.hasSuffix("×5 steady-state  →  37 00 00") == true, "a run shows its bytes: \(lines.first ?? "")")
    expect(lines.last?.hasSuffix("×3 steady-state  →  37 01 00") == true, "so does the next: \(lines.last ?? "")")
}

// One that was read never joins them, though it left nothing to tell it apart.
do {
    var read = raw(at: 0.01, "37 00 00")
    read.signature.keepsEveryChange = false
    let lines = condenseAll([raw(at: 0, "37 00 00"), read, raw(at: 0.02, "37 00 00"), raw(at: 0.03, "37 00 00")])
    expect(lines.count == 4 && lines.allSatisfy { $0.contains("  37 00 00") }, "each keeps its bytes: \(lines)")
}

// A tablet can idle on one such report for the whole capture. Its run ends
// with each batch, so the other reports still reach the disk.
do {
    var condenser = HIDCapture.Condenser()
    var saved: [String] = []
    for batch in 0..<3 {
        let start = Double(batch) * 15
        saved += condenser.feed((0..<100).map { raw(at: start + Double($0) * 0.1, "37 00 00") } + [raw(at: start + 11, "44 C1 01")])
    }
    expect(saved.filter { $0.contains("44 C1 01") }.count == 3, "an idle stream must not hold back other lines: \(saved)")
    expect(saved.filter { $0.contains("×100") }.count == 3, "it takes a line a batch: \(saved)")
    expect(condenser.finish().isEmpty, "nothing waits for the end")
}

// Two different tags reporting the same report ID (a device with more than
// one registered HID interface; see TransportEventHandler's tag) must
// get independent runs, not merge into one just because the report ID
// matches. This is the interleaved-interface case: real, simultaneous,
// unrelated traffic, not a duplicate.
do {
    var samples: [HIDCapture.Sample] = []
    for i in 0..<10 {
        samples.append(sample(at: TimeInterval(i) * 0.01, id: 0x02, x: 1000 + i, y: 2000))
        samples.append(
            HIDCapture.Sample(
                elapsed: TimeInterval(i) * 0.01 + 0.001, tag: "Test Device [iface2]", reportID: 0x02,
                length: 8, hex: "02 FF FF FF", decoded: [], signature: HIDCapture.signature(for: [])))
    }
    let lines = condenseAll(samples)
    let secondaryLines = lines.filter { $0.contains("[iface2]") }
    expect(!secondaryLines.isEmpty, "second interface's traffic must appear in the output at all: \(lines)")
    expect(
        lines.contains(where: { $0.contains("×10") && !$0.contains("[iface2]") }),
        "primary interface's 0x02 stream should still collapse to one run despite interleaving with iface2: \(lines)")
}

// Output must be in chronological order overall, not grouped by
// (tag, reportID) emission/flush order.
do {
    let samples: [HIDCapture.Sample] = [
        HIDCapture.Sample(
            elapsed: 0.0, tag: "A", reportID: 0x01, length: 4, hex: "01 00",
            decoded: [.device(.battery(percent: 10, charging: false))],
            signature: HIDCapture.signature(for: [.device(.battery(percent: 10, charging: false))])),
        HIDCapture.Sample(
            elapsed: 0.5, tag: "B", reportID: 0x01, length: 4, hex: "01 00",
            decoded: [.device(.battery(percent: 20, charging: false))],
            signature: HIDCapture.signature(for: [.device(.battery(percent: 20, charging: false))])),
        HIDCapture.Sample(
            elapsed: 0.2, tag: "A", reportID: 0x02, length: 4, hex: "02 00",
            decoded: [.device(.battery(percent: 30, charging: false))],
            signature: HIDCapture.signature(for: [.device(.battery(percent: 30, charging: false))])),
    ]
    let lines = condenseAll(samples)
    // Extract each line's leading [mm:ss.ms] and confirm non-decreasing order.
    let timestamps = lines.compactMap { line -> String? in
        guard line.hasPrefix("["), let end = line.firstIndex(of: "]") else { return nil }
        return String(line[line.index(after: line.startIndex)..<end])
    }
    expect(timestamps == timestamps.sorted(), "condensed output must be in chronological order, got: \(timestamps)")
}

// Two identical reports (same tag, same reportID, same elapsed, same hex)
// must collapse to one line — the double-dispatch/relay case seen on a real
// Xencelabs dongle capture, not two distinct events.
do {
    let a = HIDCapture.Sample(
        elapsed: 1.0, tag: "Test Device", reportID: 0x02, length: 4, hex: "02 AA BB CC",
        decoded: [.tool(ToolEvent(identity: ToolIdentity(serial: 1, toolCode: 0x0842, isEraser: false, isMouse: false), phase: .enter)), .pen(penPoint(x: 100, y: 200))],
        signature: HIDCapture.signature(for: [.tool(ToolEvent(identity: ToolIdentity(serial: 1, toolCode: 0x0842, isEraser: false, isMouse: false), phase: .enter))]))
    let b = HIDCapture.Sample(
        elapsed: 1.0, tag: "Test Device", reportID: 0x02, length: 4, hex: "02 AA BB CC",
        decoded: [.pen(penPoint(x: 100, y: 200))],
        signature: HIDCapture.signature(for: [.pen(penPoint(x: 100, y: 200))]))
    let lines = condenseAll([a, b])
    expect(lines.count == 1, "identical same-instant reports must collapse to 1 line, got \(lines.count): \(lines)")
    expect(lines.first?.contains("toolEnter") == true, "the surviving line should keep the richer (toolEnter) annotation from the first copy: \(lines.first ?? "")")
}

// A run spanning a flush boundary (two separate `feed(_:)` batches) must
// still read as one collapsed line, not be cut into two by the boundary —
// this is the core guarantee that makes periodic disk flushing safe to add
// without changing what a steady sweep looks like in the saved file.
do {
    var condenser = HIDCapture.Condenser()
    let batch1 = (0..<20).map { i in sample(at: TimeInterval(i) * 0.01, x: 1000 + i, y: 2000) }
    let batch2 = (20..<40).map { i in sample(at: TimeInterval(i) * 0.01, x: 1000 + i, y: 2000) }

    let out1 = condenser.feed(batch1)
    expect(out1.isEmpty, "a run still open at the end of a batch must not be emitted yet, got \(out1)")

    let out2 = condenser.feed(batch2)
    expect(out2.isEmpty, "the run continues through batch 2 uninterrupted (no transition), so still nothing should flush: \(out2)")

    let final = condenser.finish()
    expect(final.count == 1, "the whole 40-sample run should close as exactly one line at finish(), got \(final.count): \(final)")
    expect(final.first?.contains("×40") == true, "finish()'s line should report the full run count across both batches: \(final.first ?? "")")
}

// A transition arriving in a later batch must still close out a run that
// was left open from an earlier batch — the carried-forward run must be
// visible to the next feed(_:) call, not reset.
do {
    var condenser = HIDCapture.Condenser()
    let batch1 = (0..<10).map { i in sample(at: TimeInterval(i) * 0.01, x: 1000, y: 2000, inProximity: true) }
    let batch2 = [sample(at: 0.11, x: 1000, y: 2000, inProximity: false)]

    let out1 = condenser.feed(batch1)
    expect(out1.isEmpty, "run open at end of batch 1, nothing to emit yet: \(out1)")

    let out2 = condenser.feed(batch2)
    expect(out2.count == 2, "batch 2's proximity-exit transition should close batch 1's run AND emit itself verbatim: \(out2)")
    if out2.count == 2 {
        expect(out2[0].contains("×10"), "the closed run from batch 1 should show all 10 samples: \(out2[0])")
        expect(!out2[1].contains("×"), "the transition itself stays verbatim: \(out2[1])")
    }
}

// A single implausible jump inside an otherwise steady run must surface as
// its own verbatim line, not get silently absorbed into the run's x/y
// range — a min/max range across thousands of samples can hide exactly the
// kind of discontinuity (sign flip, coordinate wraparound, decoder bug)
// this tool exists to catch. Motion here is steady ~10 units/sample; one
// sample jumps 5000 units, an order of magnitude past anything the run has
// established as normal.
do {
    var samples = (0..<20).map { i in sample(at: TimeInterval(i) * 0.01, x: 1000 + i * 10, y: 2000) }
    samples.append(sample(at: 0.21, x: 6200, y: 2000))  // the outlier: +5000 from the last sample
    samples.append(contentsOf: (0..<20).map { i in sample(at: 0.22 + TimeInterval(i) * 0.01, x: 6200 + i * 10, y: 2000) })
    let lines = condenseAll(samples)
    expect(lines.count == 3, "expected run, outlier, run (3 lines), got \(lines.count): \(lines)")
    if lines.count == 3 {
        expect(lines[0].contains("×20"), "first run (before the jump) should show ×20: \(lines[0])")
        expect(!lines[1].contains("×"), "the outlier sample itself must be verbatim, not folded into a range: \(lines[1])")
        expect(lines[1].contains("x=6200"), "the outlier line should show the actual jumped-to value: \(lines[1])")
        expect(lines[2].contains("×20"), "second run (after the jump, motion resumes at the new position) should show ×20: \(lines[2])")
    }
}

// Ordinary pen motion — even fast strokes with naturally varying step
// sizes — must NOT trip the outlier detector. Only a jump an order of
// magnitude past the run's own established range should break it; normal
// speed variance (a flick after a slow stroke) is expected pen behavior,
// not a decoder bug.
do {
    // Steps ranging 5-50 units, well within the 5x-of-max-seen tolerance
    // relative to each other (max ratio here is 10x from smallest to
    // largest step, but each individual step is compared against the
    // *running* max-seen, which grows to absorb legitimate speed changes).
    var x = 1000
    let steps = [10, 12, 15, 20, 18, 14, 11, 25, 30, 22, 16, 13, 19, 21, 17, 24, 28, 15, 12, 10]
    var samples: [HIDCapture.Sample] = []
    for (i, step) in steps.enumerated() {
        x += step
        samples.append(sample(at: TimeInterval(i) * 0.01, x: x, y: 2000))
    }
    let lines = condenseAll(samples)
    expect(lines.count == 1, "gradually-varying normal pen motion must stay one run, got \(lines.count) lines: \(lines)")
}

// The watermark: a run that stays open across MANY feed() calls (not just
// two) must hold back every other stream's newer transition lines until it
// finally closes — this is the second real-capture bug, distinct from the
// grace-window one below. A long, genuinely continuous steady sweep on one
// report ID can outlive many flush intervals while a busier stream (e.g.
// periodic wireless status) keeps producing transition lines throughout;
// releasing those transitions immediately, as the pre-watermark design did,
// writes them to disk before the slow stream's earlier-starting run closes
// and catches up — confirmed on a real capture where a run starting at
// 00:09 never closed until end-of-session, by which point several newer
// ACK-40401 lines (up to 00:11) had already been flushed ahead of it.
do {
    var condenser = HIDCapture.Condenser()

    // Stream B's run opens at t=0 and never transitions — genuinely
    // continuous across every feed() call below.
    var allOut: [String] = []
    for batchStart in stride(from: 0, to: 100, by: 10) {
        var batch = (batchStart..<(batchStart + 10)).map { i in
            sample(at: TimeInterval(i) * 0.1, id: 0x02, x: 1000 + i, y: 2000)
        }
        // Stream A fires one transition (battery report) partway through
        // each batch, always newer than stream B's run start (0.0).
        batch.append(
            HIDCapture.Sample(
                elapsed: TimeInterval(batchStart) * 0.1 + 0.05, tag: "StreamA", reportID: 0x13,
                length: 4, hex: "13 00",
                decoded: [.device(.battery(percent: batchStart, charging: false))],
                signature: HIDCapture.signature(for: [.device(.battery(percent: batchStart, charging: false))])))
        batch.sort { $0.elapsed < $1.elapsed }
        allOut.append(contentsOf: condenser.feed(batch))
    }

    expect(
        allOut.isEmpty,
        "every StreamA transition arrived after StreamB's still-open run started, so none should release before the run closes or finish() is called — got \(allOut.count) early: \(allOut)")

    let final = condenser.finish()
    let batteryLines = final.filter { $0.contains("ID=13") }
    expect(batteryLines.count == 10, "all 10 held-back StreamA transitions should release at finish(), got \(batteryLines.count)")
    let timestamps = final.compactMap { line -> String? in
        guard line.hasPrefix("["), let end = line.firstIndex(of: "]") else { return nil }
        return String(line[line.index(after: line.startIndex)..<end])
    }
    expect(timestamps == timestamps.sorted(), "finish()'s combined output (closed run + all held-back transitions) must be in chronological order, got: \(timestamps)")
}

// splitByGraceWindow: the exact real-capture bug this exists to prevent — a
// quiet stream's old samples must classify as "old" (flushable) even when
// the buffer also holds a much newer, high-volume stream's samples. Without
// this split, a naive "flush everything buffered" would write the quiet
// stream's decade-old-by-comparison samples in whatever position they
// happened to occupy in the array, landing chronologically out of order
// relative to already-flushed batches of the busy stream.
do {
    // Stream A (busy): samples every 0.5s from 0.0 to 44.5s (90 samples).
    let streamA = stride(from: 0.0, through: 44.5, by: 0.5).map { t in
        HIDCapture.Sample(
            elapsed: t, tag: "StreamA", reportID: 0x80, length: 4, hex: "80 00",
            decoded: [], signature: HIDCapture.signature(for: []))
    }
    // Stream B (quiet): one sample at 10.6s, then silent until the buffer
    // is flushed — this is the ×16848 Xencelabs run from the real capture,
    // reduced to its essential shape: old by elapsed, but present in the
    // same buffer as much newer stream-A samples at flush time.
    let streamB = [
        HIDCapture.Sample(
            elapsed: 10.6, tag: "StreamB", reportID: 0x02, length: 4, hex: "02 00",
            decoded: [], signature: HIDCapture.signature(for: []))
    ]
    let buffer = streamA + streamB  // interleaved arrival order, as record() would see it

    let split = HIDCapture.splitByGraceWindow(buffer, graceWindow: HIDCapture.graceWindow)
    expect(
        split.old.contains(where: { $0.tag == "StreamB" }),
        "stream B's old (10.6s) sample must be classified as flushable, not held back as 'recent', given the buffer's newest sample is 44.5s: \(split.old.map(\.tag))")
    expect(
        split.recent.contains(where: { $0.tag == "StreamA" && $0.elapsed > 44.5 - HIDCapture.graceWindow }),
        "stream A's newest samples (within graceWindow of the buffer's max) must stay held back, not flushed yet")
    expect(
        !split.old.contains(where: { $0.tag == "StreamA" && $0.elapsed > 44.5 - HIDCapture.graceWindow }),
        "no sample within graceWindow of the buffer's newest should be in 'old'")
}

// MARK: - Barrel rotation in condensed runs

// A condensed run used to drop rotation entirely, so a capture could show
// thousands of absorbed frames with no way to tell whether the Art Pen's one
// distinguishing axis was live. Pins both halves: present when it varies,
// absent when it never does.
do {
    let samples = (0..<8).map {
        sample(at: 1.0 + Double($0) * 0.01, x: 500 + $0, y: 600, rotation: 90.0 + Double($0))
    }
    let lines = condenseAll(samples)
    let run = lines.first { $0.contains("steady-state") }
    expect(run != nil, "eight same-signature samples should collapse into one run line")
    expect(
        run?.contains("rot:90.0-97.0") == true,
        "a condensed run must report the rotation range it absorbed, else an Art Pen capture hides its main axis: \(run ?? "<none>")")
}

do {
    // Every TabletPoint carries rotation (default 0), so a pen with no barrel
    // sensor would otherwise add a meaningless "rot:0.0-0.0" to every run.
    let samples = (0..<8).map {
        sample(at: 2.0 + Double($0) * 0.01, x: 700 + $0, y: 800)
    }
    let lines = condenseAll(samples)
    let run = lines.first { $0.contains("steady-state") }
    expect(run != nil, "eight same-signature samples should collapse into one run line")
    expect(
        run?.contains("rot:") == false,
        "an all-zero rotation run must omit the field entirely, so its presence means the sensor was live: \(run ?? "<none>")")
}

do {
    // Rotation on only some frames of a run: the range must still surface it
    // rather than dropping it for reading zero part of the time.
    let samples = (0..<8).map { i in
        sample(at: 3.0 + Double(i) * 0.01, x: 900 + i, y: 1000, rotation: i == 4 ? -252.0 : 0)
    }
    let lines = condenseAll(samples)
    let run = lines.first { $0.contains("steady-state") }
    expect(
        run?.contains("rot:-252.0-0.0") == true,
        "a run where only some frames carried rotation must still report it: \(run ?? "<none>")")
}

// MARK: - Rotation correlated with hover height

// The question `rotationRange` cannot answer: a run rendering
// `hover:20-122 rot:0-358` fits both rotation tracking the full height and
// rotation dying just off the surface. These pin the tally separating them.
do {
    // Rotation live near the surface, absent high up — the cutoff shape.
    let low = (0..<4).map { i in
        sample(at: 4.0 + Double(i) * 0.01, x: 500 + i, y: 600, rotation: 90.0 + Double(i), hoverDistance: 25)
    }
    let high = (0..<4).map { i in
        sample(at: 4.1 + Double(i) * 0.01, x: 510 + i, y: 600, rotation: 0, hoverDistance: 105)
    }
    let run = condenseAll(low + high).first { $0.contains("steady-state") }
    expect(
        run?.contains("20-39:4/4") == true,
        "every low-hover frame carried rotation, so its bucket must read 4/4: \(run ?? "<none>")")
    expect(
        run?.contains("100-119:0/4") == true,
        "no high-hover frame carried rotation, so its bucket must read 0/4 — this is the shape that would confirm a height cutoff: \(run ?? "<none>")")
}

do {
    // The opposite shape: rotation live at every height. Telling this from
    // the run above is the entire point of the field.
    let samples = (0..<6).map { i in
        sample(at: 5.0 + Double(i) * 0.01, x: 700 + i, y: 800, rotation: 45.0 + Double(i), hoverDistance: 25 + i * 20)
    }
    let run = condenseAll(samples).first { $0.contains("steady-state") }
    expect(
        run?.contains("20-39:1/1") == true && run?.contains("120-139:1/1") == true,
        "rotation present at both the lowest and highest bucket must show 1/1 at each, not a cutoff: \(run ?? "<none>")")
}

do {
    // A pen with no barrel sensor must not gain a rot@hover block, for the
    // same reason it gains no rot: range — presence has to mean something.
    let samples = (0..<6).map { i in
        sample(at: 6.0 + Double(i) * 0.01, x: 900 + i, y: 1000, hoverDistance: 30 + i)
    }
    let run = condenseAll(samples).first { $0.contains("steady-state") }
    expect(
        run?.contains("rot@hover") == false,
        "a run with no rotation at all must omit the bucket tally entirely: \(run ?? "<none>")")
}

do {
    // A note from `recordNote` lands verbatim, in time order, and leaves the
    // pen run around it intact.
    var samples = (0..<6).map { i in sample(at: 7.0 + Double(i) * 0.01, x: 1100 + i, y: 1200) }
    samples.insert(
        HIDCapture.Sample(
            elapsed: 7.025, tag: "MockTab", reportID: 0, length: 0, hex: "", decoded: [],
            signature: HIDCapture.Signature(hasOneShotEvent: true),
            note: "pen button 2 down → leftClick, tool 0x0862"),
        at: 3)
    let lines = condenseAll(samples)
    let noteIndex = lines.firstIndex { $0.contains("pen button 2 down → leftClick") }
    expect(noteIndex != nil, "the note must appear in the output: \(lines)")
    expect(
        lines.filter { $0.contains("steady-state") }.count == 1,
        "the pen run must not split around a note: \(lines)")
    expect(
        lines.first?.contains("steady-state") == true && noteIndex == 1,
        "the note must follow the run that started before it: \(lines)")
}

do {
    // A run that closes after one sample still shows its decode, like a
    // verbatim line. A first report followed by a transition hits this.
    let aux = { (mask: UInt8) -> [TabletEvent] in
        [.pad(PadState(buttons: (0..<8).map { (mask & (1 << $0)) != 0 }))]
    }
    let samples = [UInt8(0x01), 0x00].enumerated().map { i, mask in
        HIDCapture.Sample(
            elapsed: Double(i) * 0.1, tag: "Test Device", reportID: 0x11, length: 9,
            hex: String(format: "11 %02X", mask), decoded: aux(mask),
            signature: HIDCapture.signature(for: aux(mask)))
    }
    let lines = condenseAll(samples)
    expect(
        lines.contains { $0.contains("11 01") && $0.contains("→ aux buttons=[0]") },
        "a single-sample run must keep its decode: \(lines)")
}

do {
    // A strip swipe keeps its touch-down verbatim and its zones in order,
    // so the log shows which way the finger moved.
    let pad = { (zone: Int?) -> [TabletEvent] in
        [.pad(PadState(buttons: [], strips: [StripState(position: nil), StripState(position: zone)]))]
    }
    let zones: [Int?] = [nil, 0, 0, 1, 2, 3, 3, 4, nil]
    let samples = zones.enumerated().map { i, zone in
        HIDCapture.Sample(
            elapsed: Double(i) * 0.01, tag: "Test Device", reportID: 0x0C, length: 10,
            hex: String(format: "0C %02X", zone ?? 0xFF), decoded: pad(zone),
            signature: HIDCapture.signature(for: pad(zone)))
    }
    let lines = condenseAll(samples)
    expect(
        lines.contains { $0.contains("0C 00") && $0.contains("→ aux buttons=[] strip2=0") },
        "touch-down must stay verbatim with its zone: \(lines)")
    expect(
        lines.contains { $0.contains("steady-state") && $0.contains("strip2:0→1→2→3→4") },
        "the run must list zones in arrival order: \(lines)")
    expect(
        !lines.contains { $0.contains("strip1") },
        "an untouched strip must not appear: \(lines)")
}

do {
    // A long ring scrub keeps only each end of its path.
    let pad = { (position: Int) -> [TabletEvent] in
        [.pad(PadState(buttons: [], rings: [RingState(position: position, buttonDown: false)]))]
    }
    let samples = (0..<40).map { i in
        HIDCapture.Sample(
            elapsed: Double(i) * 0.01, tag: "Test Device", reportID: 0x0C, length: 10,
            hex: String(format: "0C %02X", i), decoded: pad(i),
            signature: HIDCapture.signature(for: pad(i)))
    }
    let lines = condenseAll(samples)
    expect(
        lines.contains { $0.contains("ring1:0→1→") && $0.contains("→…→") && $0.contains("→38→39 ") },
        "a long path must elide its middle: \(lines)")
}

do {
    // Each finger landing or lifting stays verbatim, and a run shows where
    // each contact went, so one that never moves or lifts is visible.
    let touch = { (contacts: [(id: Int, x: Int, y: Int)]) -> [TabletEvent] in
        [.touch(TouchFrame(contacts: contacts.map {
            TouchContact(id: $0.id, x: $0.x, y: $0.y, contactArea: nil)
        }))]
    }
    var frames: [[TabletEvent]] = []
    for _ in 0..<10 { frames.append(touch([(1, 500, 300)])) }
    for i in 0..<10 { frames.append(touch([(1, 500, 300), (2, 100 + i * 10, 200)])) }
    for _ in 0..<10 { frames.append(touch([(1, 500, 300)])) }
    frames.append(touch([]))
    let samples = frames.enumerated().map { i, decoded in
        HIDCapture.Sample(
            elapsed: Double(i) * 0.01, tag: "Test Device", reportID: 0x21, length: 44,
            hex: String(format: "21 %02X", i), decoded: decoded,
            signature: HIDCapture.signature(for: decoded))
    }
    let lines = condenseAll(samples)
    expect(
        lines.contains { !$0.contains("steady-state") && $0.contains("touch contacts=2 #1(500,300) #2(100,200)") },
        "a second finger landing must stay verbatim with both contacts: \(lines)")
    expect(
        lines.contains { !$0.contains("steady-state") && $0.contains("touch contacts=0") },
        "the lift must stay verbatim: \(lines)")
    expect(
        lines.first.map { !$0.contains("steady-state") && $0.contains("touch contacts=1 #1(500,300)") } == true,
        "a finger already down when the stream starts is a landing: \(lines)")
    expect(
        lines.contains { $0.contains("steady-state") && $0.contains("#1 x:500-500 y:300-300 #2 x:110-190 y:200-200") },
        "a run must show each contact's range: \(lines)")
}

do {
    // A slow report nothing is decoded from keeps a byte change verbatim;
    // a fast one folds and names the bytes that varied.
    let status = { (elapsed: TimeInterval, hex: String) in
        HIDCapture.Sample(
            elapsed: elapsed, tag: "Test Device", reportID: 0x13, length: 3,
            hex: hex, decoded: [], signature: HIDCapture.signature(for: []))
    }
    let slow = (0..<8).map { status(Double($0) * 2, $0 < 4 ? "13 E4 0E" : "13 E4 8E") }
    let slowLines = condenseAll(slow)
    expect(
        slowLines.contains { !$0.contains("steady-state") && $0.contains("13 E4 8E") },
        "a status change must stay verbatim: \(slowLines)")
    expect(slowLines.count == 3, "one change makes a run, a line, and a run: \(slowLines)")

    let fast = (0..<20).map { status(Double($0) * 0.005, String(format: "13 E4 %02X", $0)) }
    let fastLines = condenseAll(fast)
    expect(
        fastLines.count == 1 && fastLines[0].contains("bytes 2 varied"),
        "a fast stream must fold and name its varied bytes: \(fastLines)")
}

do {
    // The Intuos Pro (2017) status report names its touch switch.
    let pth860 = 0x0358
    expect(
        HIDCapture.statusLabel(reportID: 0x13, bytes: [0x13, 0x64, 0x8E, 0, 0, 0, 0, 0, 0], productID: pth860)
            == "touch switch on", "bit 7 of byte 2 set means touch on")
    expect(
        HIDCapture.statusLabel(reportID: 0x13, bytes: [0x13, 0x64, 0x0E, 0, 0, 0, 0, 0, 0], productID: pth860)
            == "touch switch off", "bit 7 of byte 2 clear means touch off")
    expect(
        HIDCapture.statusLabel(reportID: 0x13, bytes: [0x13, 0x64, 0x8E, 0, 0, 0, 0, 0, 0], productID: 0x00B9) == nil,
        "another family's 0x13 gets no label")
    expect(
        HIDCapture.statusLabel(reportID: 0x13, bytes: [0x13, 0x64, 0x8E], productID: pth860) == nil,
        "a short report gets no label")
    // The CTH-690's 0xC0 status report names its touch mute.
    let mutedC0: [UInt8] = [0xC0, 0, 0, 0, 0, 0, 0, 0, 0x40, 0]
    expect(
        HIDCapture.statusLabel(reportID: 0xC0, bytes: mutedC0, productID: 0x033E) == "touch muted",
        "bit 6 of byte 8 set means touch muted")
    expect(
        HIDCapture.statusLabel(reportID: 0xC0, bytes: [0xC0, 0, 0, 0, 0, 0, 0, 0, 0, 0], productID: 0x033E)
            == "touch not muted", "bit 6 of byte 8 clear means touch not muted")
    expect(
        HIDCapture.statusLabel(reportID: 0xC0, bytes: mutedC0, productID: 0x033B) == nil,
        "a pen-only model's 0xC0 gets no label")

    let status = { (elapsed: TimeInterval, hex: String, label: String) in
        HIDCapture.Sample(
            elapsed: elapsed, tag: "Test Device", reportID: 0x13, length: 9,
            hex: hex, decoded: [], signature: HIDCapture.signature(for: []), label: label)
    }
    let samples = (0..<8).map {
        $0 < 4
            ? status(Double($0), "13 64 8E 00 00 00 00 00 00", "touch switch on")
            : status(Double($0), "13 64 0E 00 00 00 00 00 00", "touch switch off")
    }
    let lines = condenseAll(samples)
    expect(
        lines.contains { $0.contains("steady-state") && $0.hasSuffix("touch switch on") },
        "a run of status reports names the switch: \(lines)")
    expect(
        lines.contains { !$0.contains("steady-state") && $0.hasSuffix("13 64 0E 00 00 00 00 00 00  → touch switch off") },
        "the flip names the switch: \(lines)")
}

// MARK: - Random streams

/// SplitMix64, so a failing trial repeats.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// Several tablets at once, at random speeds and in random batches. The log
// must account for every report, give back the exact bytes of those MockTab
// can't read, and stay in time order.
for trial in 0..<200 {
    var random = Seeded(state: UInt64(trial))
    var samples: [HIDCapture.Sample] = []
    var sent: [String: [String]] = [:]
    var unread: Set<String> = []

    for stream in 0..<Int.random(in: 2...5, using: &random) {
        let tag = "Stream \(stream)", id = UInt8(stream * 16 + 2)
        // A pen, a report with nothing to tell, one nothing reads, and a guess.
        let kind = Int.random(in: 0...3, using: &random)
        if kind >= 2 { unread.insert(tag) }
        let spacing = [0.004, 0.007, 0.05, 0.6].randomElement(using: &random)!
        var time = Double.random(in: 0...3, using: &random)
        var pen = (x: 5000, y: 5000, near: true, button: false)
        var bytes: [UInt8] = [id, 0, 0, 0]

        for _ in 0..<Int.random(in: 5...600, using: &random) {
            time += spacing * Double.random(in: 0.5...1.5, using: &random)
            if Int.random(in: 0..<300, using: &random) == 0 { time += Double.random(in: 1...20, using: &random) }
            var decoded: [TabletEvent] = []
            if kind == 0 {
                pen.x += Int.random(in: -30...30, using: &random)
                pen.y += Int.random(in: -30...30, using: &random)
                if Int.random(in: 0..<200, using: &random) == 0 { pen.x += 9000 }
                if Int.random(in: 0..<60, using: &random) == 0 { pen.near.toggle() }
                if Int.random(in: 0..<60, using: &random) == 0 { pen.button.toggle() }
                bytes = [id, UInt8(truncatingIfNeeded: pen.x), UInt8(truncatingIfNeeded: pen.y), pen.near ? 1 : 0]
                decoded = [.pen(penPoint(x: pen.x, y: pen.y, inProximity: pen.near, penButton1: pen.button))]
            } else if Int.random(in: 0..<3, using: &random) == 0 {
                bytes[Int.random(in: 1...3, using: &random)] = UInt8.random(in: 0...3, using: &random)
            }
            if kind == 3 {
                decoded = [.pen(penPoint(x: Int(bytes[1]) * 100, y: Int(bytes[2]), inProximity: bytes[3] & 1 == 0))]
            }
            var signature = HIDCapture.signature(for: decoded)
            signature.keepsEveryChange = kind >= 2
            let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
            samples.append(HIDCapture.Sample(
                elapsed: time, tag: tag, reportID: id, length: bytes.count, hex: hex, decoded: decoded,
                signature: signature))
            sent[tag, default: []].append(hex)
        }
    }
    samples.sort { $0.elapsed < $1.elapsed }

    var condenser = HIDCapture.Condenser()
    var lines: [String] = []
    var rest = samples[...]
    while !rest.isEmpty {
        let count = min(rest.count, Int.random(in: 1...400, using: &random))
        lines += condenser.feed(Array(rest.prefix(count)))
        rest = rest.dropFirst(count)
    }
    lines += condenser.finish()

    let stamps = lines.map { $0.prefix { $0 != "]" } }
    expect(stamps == stamps.sorted(), "trial \(trial): lines out of time order")
    for (tag, reports) in sent {
        var logged: [String] = []
        for line in lines where line.contains(tag) {
            // "×<count> steady-state  →  <bytes>" for a run, else "<bytes>".
            var text = line[(line.range(of: "len=4")?.upperBound ?? line.endIndex)...].drop { $0 == " " }
            var count = 1
            if text.hasPrefix("×"), let arrow = text.range(of: "  →  ") {
                count = Int(text.dropFirst().prefix { $0.isNumber }) ?? 0
                text = text[arrow.upperBound...]
            }
            logged += Array(repeating: String(text.prefix(11)), count: count)
        }
        expect(logged.count == reports.count, "trial \(trial), \(tag): \(logged.count) of \(reports.count) reports logged")
        if unread.contains(tag) {
            expect(logged == reports, "trial \(trial), \(tag): the bytes of reports MockTab can't read differ")
        }
    }
}

// From the driver's call to the file: an unknown tablet's reports arrive with
// every byte, though its decoder read them. run.sh points the Desktop at a
// scratch folder.
do {
    let log = HIDCapture.shared
    log.start()
    for (i, isGuess) in [true, true, false, false].enumerated() {
        let report: [UInt8] = [0x10, 0x60, UInt8(i)]
        log.record(
            tag: isGuess ? "Unknown" : "Known", report: report, length: report.count,
            events: [.pen(penPoint(x: 100 + i, y: 100))], format: .intuosV2, isGuess: isGuess, productID: 0x0357)
    }
    log.stop()
    let text = log.finish().flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    let lines = text.split(separator: "\n").filter { $0.contains("ID=10") }
    expect(lines.filter { $0.contains("Unknown") && !$0.contains("steady-state") }.count == 2, "a line each: \(lines)")
    expect(lines.filter { $0.contains("Known") && $0.contains("×2 steady-state  →  x:102-103") }.count == 1, "a known tablet's fold: \(lines)")
}

finish()
