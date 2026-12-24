// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import TabletKit
import os

/// What a collection session has seen, for the capture sheet's checklist.
///
/// A tick claims only that activity arrived, never that MockTab understood it —
/// an undecodable stream is one of the things that can be broken, so the
/// stronger claim would fail exactly when it matters.
///
/// Not fed from `DeviceContext.liveButtons`, which is written only while the
/// Info tab and app are both frontmost and throttled to ~16 Hz
/// (`TabletManager.infoViewVisible`); a modal sheet leaves it blank.
///
/// Global, like `TouchPipelineProbe` — a session is single-owner, and this
/// path carries no per-device identity. `note` runs on HIDThread,
/// `snapshot`/`reset` on the main actor, under one unfair lock.
enum CaptureActivityProbe {

    /// Reports of one ID that decoded to nothing: how many, and how many
    /// bytes changed among them, counted up to `CaptureUnreadReports.enough`.
    struct Unread: Equatable, Sendable {
        var count = 0
        var first: [UInt8] = []
        var changed: Set<Int> = []

        mutating func add(_ report: UnsafeBufferPointer<UInt8>) {
            count += 1
            if count == 1 { first = Array(report); return }
            guard changed.count < CaptureUnreadReports.enough else { return }
            for i in 0..<min(first.count, report.count) where report[i] != first[i] {
                changed.insert(i)
                if changed.count == CaptureUnreadReports.enough { return }
            }
        }
    }

    /// Decoded activity per row, plus a session-wide count of reports no
    /// decoder claimed — unattributable, so it can't belong to a row. Kept
    /// separate rather than summed, so a later "some activity" vs. "fully
    /// understood" split needs no new plumbing.
    struct Seen: Equatable, Sendable {
        var decoded: Set<Row> = []
        var rawReports = 0
        /// Every report a tablet's decoder got nothing from, by product ID,
        /// then report ID. Goes in the file. Unlike `rawReports`, counts ones
        /// the decoder knows and may ignore on purpose.
        var unreadReports: [Int: [UInt8: Unread]] = [:]
        /// Features this session exercised, for the file's coverage list.
        /// Finer than the rows: tilt, and rings apart from strips.
        var features: Set<TabletFeature> = []
        /// Reports of a pen the tablet sensed without identifying it, which
        /// carry position only, and the longest unbroken stretch of them.
        var senseOnlyReports = 0
        var longestSenseOnly: TimeInterval = 0
        fileprivate var senseOnlySince: TimeInterval = 0
        fileprivate var senseOnlyLast = -TimeInterval.infinity

        /// Rows a decoder has positively confirmed.
        func confirmed() -> Set<Row> { decoded }

        /// Traffic arrived that nothing could read.
        var hasUndecodedTraffic: Bool { rawReports >= activityThreshold }
    }

    /// One row of the capture sheet's checklist.
    enum Row: Hashable, Sendable {
        case penTip, penButtons, eraser, tabletButtons, ringOrStrip
    }

    /// A lone status frame shouldn't register; real use arrives in a burst.
    static let activityThreshold = 3

    private static let state = OSAllocatedUnfairLock(initialState: Seen())

    /// Zeroed per session, so the checklist describes this run only.
    static func reset() {
        state.withLock { $0 = Seen() }
    }

    static func snapshot() -> Seen {
        state.withLock { $0 }
    }

    /// Record decoded activity. Flags latch on — a row records what the
    /// session captured, so lifting the pen must not un-tick it.
    static func note(_ results: [TabletEvent]) {
        for result in results {
            switch result {
            case .pen(let point):
                let now = ProcessInfo.processInfo.systemUptime
                state.withLock {
                    if point.weakSignal && point.inProximity {
                        // Further apart than the tablet's report gaps: a new stretch.
                        if now - $0.senseOnlyLast > 0.1 { $0.senseOnlySince = now }
                        $0.senseOnlyLast = now
                        $0.senseOnlyReports += 1
                        $0.longestSenseOnly = max($0.longestSenseOnly, now - $0.senseOnlySince)
                    } else {
                        $0.senseOnlyLast = -.infinity
                    }
                    // Contact, not hover: the rows ask for a touch, and only
                    // contact records pressure.
                    if point.pressure > 0 {
                        if point.eraser { $0.decoded.insert(.eraser) }
                        else { $0.decoded.insert(.penTip) }
                        $0.features.formUnion([.penPosition, .pressure])
                        if point.eraser { $0.features.insert(.eraser) }
                    }
                    if point.inProximity, point.tiltX != 0 || point.tiltY != 0 {
                        $0.features.insert(.tilt)
                    }
                    if point.penButton1 || point.penButton2 || point.penButton3
                        || point.penButton4 || point.penButton5 {
                        $0.decoded.insert(.penButtons)
                    }
                }
            case .tool(let event):
                // A puck has no pressure, so arriving is all it can show.
                if event.phase == .enter, event.identity.isMouse {
                    state.withLock { _ = $0.decoded.insert(.penTip) }
                }
            case .pad(let pad):
                state.withLock {
                    if pad.buttons.contains(true) {
                        $0.decoded.insert(.tabletButtons)
                        $0.features.insert(.tabletButtons)
                    }
                    let ring = pad.rings.contains { $0.position != nil || $0.buttonDown }
                    let strip = pad.strips.contains { $0.position != nil }
                    if ring || strip { $0.decoded.insert(.ringOrStrip) }
                    // A dial reports as a ring; the engine tells them apart.
                    if ring { $0.features.insert(.ring) }
                    if strip { $0.features.insert(.strips) }
                }
            default:
                break
            }
        }
    }

    /// Record one report no decoder handled. Deliberately unattributed:
    /// report IDs can't identify a control — an Xencelabs Pen Display sends
    /// pen motion, buttons and eraser all on 0x02.
    static func noteUndecoded() {
        state.withLock { $0.rawReports += 1 }
    }

    /// Record one report a tablet's decoder got nothing from. `isKnown` when
    /// it recognizes the report ID, so the sheet doesn't call it unreadable.
    static func noteUnread(productID: Int, report: UnsafeBufferPointer<UInt8>, isKnown: Bool) {
        guard let reportID = report.first else { return }
        // Unchecked: the report's memory is good for this synchronous call.
        state.withLockUnchecked {
            if !isKnown { $0.rawReports += 1 }
            $0.unreadReports[productID, default: [:]][reportID, default: Unread()].add(report)
        }
    }
}
