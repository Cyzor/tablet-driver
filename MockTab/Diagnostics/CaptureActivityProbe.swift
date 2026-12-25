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
/// Global, like `TouchPipelineProbe`, since a session is single-owner. The
/// sheet's checklist reads every tablet together; the file reads the recorded
/// tablet's own entries, or another's working pen would vouch for it. `note`
/// runs on HIDThread, `snapshot`/`reset` on the main actor, under one lock.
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

        /// Records decoded activity. Flags latch on: a row records what the
        /// session captured, so lifting the pen must not un-tick it.
        fileprivate mutating func note(_ events: [TabletEvent], now: TimeInterval) {
            for event in events {
                switch event {
                case .pen(let point):
                    if point.weakSignal && point.inProximity {
                        // Further apart than the tablet's report gaps: a new stretch.
                        if now - senseOnlyLast > 0.1 { senseOnlySince = now }
                        senseOnlyLast = now
                        senseOnlyReports += 1
                        longestSenseOnly = max(longestSenseOnly, now - senseOnlySince)
                    } else {
                        senseOnlyLast = -.infinity
                    }
                    // Contact, not hover: the rows ask for a touch, and only
                    // contact records pressure.
                    if point.pressure > 0 {
                        decoded.insert(point.eraser ? .eraser : .penTip)
                        features.formUnion([.penPosition, .pressure])
                        if point.eraser { features.insert(.eraser) }
                    }
                    if point.inProximity, point.tiltX != 0 || point.tiltY != 0 { features.insert(.tilt) }
                    if point.penButton1 || point.penButton2 || point.penButton3
                        || point.penButton4 || point.penButton5 {
                        decoded.insert(.penButtons)
                    }
                case .tool(let tool):
                    // A puck has no pressure, so arriving is all it can show.
                    if tool.phase == .enter, tool.identity.isMouse { decoded.insert(.penTip) }
                case .pad(let pad):
                    if pad.buttons.contains(true) {
                        decoded.insert(.tabletButtons)
                        features.insert(.tabletButtons)
                    }
                    let ring = pad.rings.contains { $0.position != nil || $0.buttonDown }
                    let strip = pad.strips.contains { $0.position != nil }
                    if ring || strip { decoded.insert(.ringOrStrip) }
                    if ring { features.insert(.ring) }
                    if strip { features.insert(.strips) }
                case .dial:
                    decoded.insert(.ringOrStrip)
                    features.insert(.dial)
                default:
                    break
                }
            }
        }

        /// Adds what another part of the same tablet showed.
        fileprivate mutating func add(_ other: Seen) {
            decoded.formUnion(other.decoded)
            features.formUnion(other.features)
            senseOnlyReports += other.senseOnlyReports
            longestSenseOnly = max(longestSenseOnly, other.longestSenseOnly)
        }
    }

    /// One row of the capture sheet's checklist.
    enum Row: Hashable, Sendable {
        case penTip, penButtons, eraser, tabletButtons, ringOrStrip
    }

    /// A lone status frame shouldn't register; real use arrives in a burst.
    static let activityThreshold = 3

    private struct State {
        var all = Seen()
        var byProduct: [Int: Seen] = [:]
    }
    private static let state = OSAllocatedUnfairLock(initialState: State())

    /// Zeroed per session, so the checklist describes this run only.
    static func reset() {
        state.withLock { $0 = State() }
    }

    static func snapshot() -> Seen {
        state.withLock { $0.all }
    }

    /// Only what the tablet with these product IDs showed; one with its own
    /// USB device for touch has two.
    static func snapshot(of productIDs: Set<Int>) -> Seen {
        state.withLock { state in
            productIDs.reduce(into: Seen()) { seen, id in state.byProduct[id].map { seen.add($0) } }
        }
    }

    /// Records what one tablet's decoder read.
    static func note(_ events: [TabletEvent], productID: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        state.withLock {
            $0.all.note(events, now: now)
            $0.byProduct[productID, default: Seen()].note(events, now: now)
        }
    }

    /// Record one report no decoder handled. Deliberately unattributed:
    /// report IDs can't identify a control — an Xencelabs Pen Display sends
    /// pen motion, buttons and eraser all on 0x02.
    static func noteUndecoded() {
        state.withLock { $0.all.rawReports += 1 }
    }

    /// Record one report a tablet's decoder got nothing from. `isKnown` when
    /// it recognizes the report ID, so the sheet doesn't call it unreadable.
    static func noteUnread(productID: Int, report: UnsafeBufferPointer<UInt8>, isKnown: Bool) {
        guard let reportID = report.first else { return }
        // Unchecked: the report's memory is good for this synchronous call.
        state.withLockUnchecked {
            if !isKnown { $0.all.rawReports += 1 }
            $0.all.unreadReports[productID, default: [:]][reportID, default: Unread()].add(report)
        }
    }
}
