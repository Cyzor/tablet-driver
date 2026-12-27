// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

// DisplayRegionTests.swift — Standalone checks for DisplayMapper's display
// sub-region mapping (tablet-driver#15): mapping the full tablet active area
// onto a rectangular sub-region of a display instead of the whole display.
//
// These run as a small executable compiled
// against the real DisplayMapper.swift plus a hand-written stand-in for
// InjectionSnapshot (see TabletSettingsStub.swift for why). Run via
// tools/tests/display-region-tests/run.sh. Exits non-zero on the first failure.

import CoreGraphics
import Foundation
import TabletKit

// MARK: - applyDisplayRegion

/// Default region fields (0,0,1,1) must be a no-op, so every build predating
/// this feature keeps behaving exactly as before.
private func testDefaultRegionIsWholeDisplay() {
    let bounds = CGRect(x: 100, y: 200, width: 3440, height: 1440)
    let snapshot = InjectionSnapshot.fixture()
    let narrowed = DisplayMapper.applyDisplayRegion(bounds, snapshot: snapshot)
    expect(narrowed == bounds, "default region fields must leave the display's bounds untouched")
}

/// The reporter's actual scenario: map onto the left 2/3 of an ultrawide.
private func testPartialRegionNarrowsIntoSubRect() {
    let bounds = CGRect(x: 0, y: 0, width: 3440, height: 1440)
    let snapshot = InjectionSnapshot.fixture(
        displayRegionX: 0, displayRegionY: 0,
        displayRegionWidth: 2.0 / 3.0, displayRegionHeight: 1.0)
    let narrowed = DisplayMapper.applyDisplayRegion(bounds, snapshot: snapshot)
    expectClose(Double(narrowed.minX), 0, 1e-9, "left edge of a left-aligned region stays at the display's left edge")
    expectClose(Double(narrowed.width), 3440 * 2.0 / 3.0, 1e-6, "width narrows to the configured fraction")
    expectClose(Double(narrowed.height), 1440, 1e-9, "height is untouched when only width is narrowed")
}

/// A region offset away from the display's origin — e.g. the *right* portion
/// of the display rather than the left — must translate, not just resize.
private func testOffsetRegionTranslatesOrigin() {
    let bounds = CGRect(x: 0, y: 0, width: 3000, height: 1000)
    let snapshot = InjectionSnapshot.fixture(
        displayRegionX: 0.5, displayRegionY: 0.25,
        displayRegionWidth: 0.5, displayRegionHeight: 0.5)
    let narrowed = DisplayMapper.applyDisplayRegion(bounds, snapshot: snapshot)
    expectClose(Double(narrowed.minX), 1500, 1e-9, "region x-offset scales by display width and adds to its origin")
    expectClose(Double(narrowed.minY), 250, 1e-9, "region y-offset scales by display height and adds to its origin")
    expectClose(Double(narrowed.width), 1500, 1e-9, "width narrows to the configured fraction")
    expectClose(Double(narrowed.height), 500, 1e-9, "height narrows to the configured fraction")
}

/// A display whose origin isn't (0,0) — the common case for a secondary
/// monitor in a multi-display layout — must have the region resolved
/// relative to ITS origin, not the global origin.
private func testRegionRespectsNonZeroDisplayOrigin() {
    let bounds = CGRect(x: 1920, y: -300, width: 1920, height: 1080)
    let snapshot = InjectionSnapshot.fixture(
        displayRegionX: 0.25, displayRegionY: 0,
        displayRegionWidth: 0.5, displayRegionHeight: 1.0)
    let narrowed = DisplayMapper.applyDisplayRegion(bounds, snapshot: snapshot)
    expectClose(Double(narrowed.minX), 1920 + 1920 * 0.25, 1e-6, "x narrowing is relative to the display's own minX")
    expectClose(Double(narrowed.minY), -300, 1e-9, "y is untouched, still anchored at the display's own minY")
}

// MARK: - displayBounds(for:) cache invalidation

/// A display-region-only change (index unchanged) must still invalidate the
/// cache — this was a real bug in the first cut of this feature, where
/// cachedDisplayIndex alone gated the cache and a region edit silently had
/// no effect until some unrelated event (e.g. a display reconfiguration)
/// happened to also change the index.
private func testCacheInvalidatesOnRegionChangeAlone() {
    var mapper = DisplayMapper()
    let wide = InjectionSnapshot.fixture(targetDisplayIndex: 0)
    let first = mapper.displayBounds(for: wide)

    let narrowed = InjectionSnapshot.fixture(
        targetDisplayIndex: 0,  // same index as `wide`
        displayRegionWidth: 0.5)
    let second = mapper.displayBounds(for: narrowed)

    expect(first.width != second.width,
           "changing only the display region (index held constant) must invalidate the bounds cache")
    expectClose(Double(second.width), Double(first.width) * 0.5, 1e-6,
                "the re-resolved bounds must reflect the new region, not a stale cached rect")
}

@main
enum DisplayRegionTestRunner {
    // PTH-850: 325×203 mm surface.
    static func testTouchAspectFollowsOrientation() {
        let full = (x: 0.0, y: 0.0, w: 1.0, h: 1.0)
        expectClose(
            DisplayMapper.orientedCropAspect(
                widthMM: 325, heightMM: 203, crop: full, orientation: .landscape),
            325.0 / 203.0, 1e-9, "landscape keeps the surface aspect")
        for orientation in [TabletOrientation.portrait, .portraitFlipped] {
            expectClose(
                DisplayMapper.orientedCropAspect(
                    widthMM: 325, heightMM: 203, crop: full, orientation: orientation),
                203.0 / 325.0, 1e-9, "\(orientation) inverts the surface aspect")
        }
    }

    static func testTouchAspectFollowsCrop() {
        // Left half of a landscape surface, turned portrait: the crop is
        // already oriented, so it's the top half of a 203×325 surface.
        let crop = DisplayMapper.orientedCropRect(
            areaX: 0, areaY: 0, areaWidth: 0.5, areaHeight: 1, orientation: .portrait)
        expectClose(
            DisplayMapper.orientedCropAspect(
                widthMM: 325, heightMM: 203, crop: crop, orientation: .portrait),
            203.0 / 162.5, 1e-9, "portrait crop uses the cropped physical size")
    }

    /// A pen leaning toward a spot on the tablet leans toward where that spot
    /// lands once turned, in every orientation.
    static func testTiltTurnsWithPosition() {
        let (maxX, maxY) = (100.0, 60.0)
        let from = (x: 50.0, y: 30.0), to = (x: 80.0, y: 10.0)
        for orientation in [TabletOrientation.landscape, .portrait, .landscapeFlipped, .portraitFlipped] {
            let a = DisplayMapper.orient(x: from.x, y: from.y, maxX: maxX, maxY: maxY, orientation: orientation)
            let b = DisplayMapper.orient(x: to.x, y: to.y, maxX: maxX, maxY: maxY, orientation: orientation)
            let tilt = DisplayMapper.orientTilt(x: to.x - from.x, y: to.y - from.y, orientation: orientation)
            expectClose(tilt.x, b.ox - a.ox, 1e-9, "\(orientation) tilt x follows position")
            expectClose(tilt.y, b.oy - a.oy, 1e-9, "\(orientation) tilt y follows position")
        }
    }

    // tablet-driver#17: two spanned displays with unaligned bottoms. The left
    // one is 2560×1440; the right one is 1920×1080 and sits 200 pt lower, so
    // its bottom is 160 pt above the union's.
    static func testEdgePinningFollowsEachDisplay() {
        let left = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let right = CGRect(x: 2560, y: 200, width: 1920, height: 1080)
        let members = [left, right]
        let union = left.union(right)
        let inset = DisplayMapper.edgePinInset
        func pin(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            DisplayMapper.pinNearEdges(CGPoint(x: x, y: y), in: union, members: members)
        }

        // The tablet's bottom edge maps to the union's bottom. Under the
        // shorter display that's empty space; it must land on that display's
        // own bottom edge, all the way along it.
        for x: CGFloat in [2600, 3500, 4400] {
            let p = pin(x, 1440)
            expectClose(p.y, 1280 - inset, 1e-9, "x=\(x): pinned to the right display's bottom")
            expectClose(p.x, x, 1e-9, "x=\(x): sideways position kept")
        }
        expectClose(pin(1000, 1440).y, 1440 - inset, 1e-9, "left display keeps its own bottom")

        // The edge between the two displays never pins, so crossing is free.
        expectClose(pin(2559.5, 700).x, 2559.5, 1e-9, "shared edge, left side: no pin")
        expectClose(pin(2561, 700).x, 2561, 1e-9, "shared edge, right side: no pin")
        expectClose(pin(2561, 1279).x, 2561, 1e-9, "shared edge at the bottom corner: no x pin")
        expectClose(pin(2561, 1279).y, 1280 - inset, 1e-9, "…but the bottom still pins")

        // Outer edges still pin, including the top of the lower display.
        expectClose(pin(4479, 700).x, 4480 - inset, 1e-9, "right outer edge pins")
        expectClose(pin(3000, 100).y, 200 + inset, 1e-9, "gap above: lands on the display's top edge")

        // A skipped display in the middle of a span is still a surface: the
        // cursor crosses it, and the selected displays' inner edges don't pin.
        let a = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let skipped = CGRect(x: 1920, y: 0, width: 1920, height: 1080)
        let c = CGRect(x: 3840, y: 0, width: 1920, height: 1080)
        let row = [a, skipped, c]
        let across = DisplayMapper.pinNearEdges(
            CGPoint(x: 2800, y: 500), in: a.union(c), members: row)
        expect(across == CGPoint(x: 2800, y: 500), "skipped display: cursor crosses it")
        expectClose(DisplayMapper.pinNearEdges(
            CGPoint(x: 1919, y: 500), in: a.union(c), members: row).x,
            1919, 1e-9, "skipped display: edge next to it doesn't pin")

        // One display: unchanged, no clamping.
        let single = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let p = DisplayMapper.pinNearEdges(CGPoint(x: 1919, y: 1079), in: single, members: [])
        expectClose(p.x, 1920 - inset, 1e-9, "single display: right edge pins")
        expectClose(p.y, 1080 - inset, 1e-9, "single display: bottom edge pins")
        let mid = DisplayMapper.pinNearEdges(CGPoint(x: 900, y: 500), in: single, members: [])
        expect(mid == CGPoint(x: 900, y: 500), "single display: interior untouched")

        // A hidden Dock widens the band on its own edge only.
        let nearBottom = CGPoint(x: 900, y: 1073)
        expectClose(DisplayMapper.pinNearEdges(nearBottom, in: single, members: []).y,
                    1073, 1e-9, "Dock shown: 7 pt above the bottom stays put")
        expectClose(DisplayMapper.pinNearEdges(nearBottom, in: single, members: [], dockEdge: .bottom).y,
                    1080 - inset, 1e-9, "Dock hidden at the bottom: 7 pt above pins")
        expectClose(DisplayMapper.pinNearEdges(nearBottom, in: single, members: [], dockEdge: .left).y,
                    1073, 1e-9, "Dock hidden at the left: bottom band unchanged")
        expectClose(DisplayMapper.pinNearEdges(CGPoint(x: 6, y: 500), in: single, members: [], dockEdge: .left).x,
                    inset, 1e-9, "Dock hidden at the left: left band widens")
        // Only where the Dock can appear: not where the area ends partway
        // across a screen, nor at a side bordering another one.
        let crop = CGRect(x: 0, y: 0, width: 1920, height: 600)
        let beside = CGRect(x: 1920, y: 0, width: 1920, height: 1080)
        let below = CGRect(x: 0, y: 1080, width: 1920, height: 1080)
        func pinned(_ x: CGFloat, _ y: CGFloat, _ area: CGRect, _ dock: DisplayMapper.DockEdge, _ desktop: [CGRect]) -> CGPoint {
            DisplayMapper.pinNearEdges(CGPoint(x: x, y: y), in: area, members: [], dockEdge: dock, desktop: desktop)
        }
        expectClose(pinned(900, 593, crop, .bottom, [single]).y, 593, 1e-9, "area ends mid-screen: 7 pt above stays put")
        expectClose(pinned(900, 599, crop, .bottom, [single]).y, 600 - inset, 1e-9, "area ends mid-screen: 1 pt above still pins")
        expectClose(pinned(900, 1073, single, .bottom, [single]).y, 1080 - inset, 1e-9, "whole screen: the wider band stays")
        expectClose(pinned(900, 1073, single, .bottom, [single, below]).y, 1080 - inset, 1e-9, "screen below: the wider band stays")
        expectClose(pinned(1926, 500, beside, .left, [single, beside]).x, 1926, 1e-9, "shared left edge: 6 pt in stays put")
        expectClose(pinned(1921, 500, beside, .left, [single, beside]).x, 1920 + inset, 1e-9, "shared left edge: 1 pt in still pins")
        expectClose(pinned(1914, 500, single, .right, [single, beside]).x, 1914, 1e-9, "shared right edge: 6 pt in stays put")
        expectClose(pinned(6, 500, single, .left, [single, beside]).x, inset, 1e-9, "outer left edge: the wider band stays")

        expectClose(DisplayMapper.pinNearEdges(CGPoint(x: 2600, y: 1273), in: union, members: members,
                                               dockEdge: .bottom).y,
                    1280 - inset, 1e-9, "span: the wider band follows each display's own bottom")
    }

    /// Relative mode stops inside the desktop's outer edges, keeps to each
    /// display, and lets slow motion leave an edge.
    static func testRelativeStepStaysOnDisplays() {
        let inset = DisplayMapper.edgePinInset
        func step(_ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat, _ displays: [CGRect],
                  dock: DisplayMapper.DockEdge? = nil) -> (carried: CGPoint, posted: CGPoint) {
            DisplayMapper.relativeStep(from: CGPoint(x: x, y: y), dx: dx, dy: dy, displays: displays, dockEdge: dock)
        }

        // One odd-sized display: the far edges are past the last column and
        // row, so a push past them posts just inside.
        let single = [CGRect(x: 0, y: 0, width: 1913, height: 935)]
        let right = step(1900, 500, 50, 0, single)
        expectClose(right.carried.x, 1913, 1e-9, "push right: carried stops at the edge")
        expectClose(right.posted.x, 1913 - inset, 1e-9, "push right: posted inside the last column")
        expect(single[0].contains(right.posted), "push right: posted point is on the display")
        let corner = step(1910, 930, 40, 40, single)
        expect(single[0].contains(corner.posted), "push into the corner: posted point is on the display")
        expectClose(step(10, 10, -40, -40, single).posted.x, inset, 1e-9, "push left: posted inside")
        // Rounding alone reaches the far edge from half a point inside.
        expect(single[0].contains(step(1912.4, 500, 0.2, 0, single).posted), "rounded onto the edge: pinned back inside")

        // Away from an edge one point per report: the carried position isn't
        // pinned, so it leaves the band; only the posted point snaps.
        var p = right.carried
        for _ in 0..<3 { p = step(p.x, p.y, -1, 0, single).carried }
        expectClose(p.x, 1910, 1e-9, "slow move off the edge isn't held back")
        expectClose(step(p.x, p.y, 0, 0, single).posted.x, 1910, 1e-9, "out of the band: posted unpinned")
        // A hidden Dock's wider band is for the posted point only.
        var q = CGPoint(x: 900, y: 935)
        for _ in 0..<12 { q = step(q.x, q.y, 0, -1, single, dock: .bottom).carried }
        expectClose(q.y, 923, 1e-9, "hidden Dock: slow move up isn't held at the edge")

        // Touch posts unrounded: a slow stroke off the edge snaps only while
        // inside the band, then posts its own fraction.
        func touch(_ p: CGPoint, _ dx: CGFloat, _ dy: CGFloat, dock: DisplayMapper.DockEdge? = nil)
            -> (carried: CGPoint, posted: CGPoint) {
            DisplayMapper.relativeStep(from: p, dx: dx, dy: dy, displays: single, dockEdge: dock, rounded: false)
        }
        var t = touch(CGPoint(x: 1900, y: 500), 50, 0)
        expectClose(t.posted.x, 1913 - inset, 1e-9, "touch push right: posted inside the last column")
        t = touch(t.carried, -0.8, 0)
        expectClose(t.posted.x, 1913 - inset, 1e-9, "touch slow off the edge: still in the band, pinned")
        for _ in 0..<3 { t = touch(t.carried, -0.8, 0) }
        expectClose(t.carried.x, 1909.8, 1e-9, "touch slow off the edge: every report counts")
        expectClose(t.posted.x, 1909.8, 1e-9, "touch out of the band: posted unrounded")
        var u = touch(CGPoint(x: 900, y: 900), 0, 60, dock: .bottom)
        for _ in 0..<15 { u = touch(u.carried, 0, -0.8, dock: .bottom) }
        expectClose(u.posted.y, 923, 1e-9, "touch, hidden Dock: slow move up leaves the wider band")

        // Two displays, the right one shorter: below it is a gap of the
        // union, which the cursor never enters.
        let left = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let short = CGRect(x: 1920, y: 0, width: 1512, height: 982)
        let span = [left, short]
        let down = step(2500, 970, 0, 50, span)
        expectClose(down.carried.y, 982, 1e-9, "gap below: carried stops at the shorter display's bottom")
        expectClose(down.posted.y, 982 - inset, 1e-9, "gap below: posted inside that bottom")
        let across = step(1915, 500, 10, 0, span)
        expect(across.posted == CGPoint(x: 1925, y: 500), "shared edge: crossing is free")

        // Past an edge where no display continues, the cursor stops, however
        // far above or below another display is.
        let tall = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let beside = CGRect(x: 2560, y: 0, width: 1512, height: 982)
        let under = CGRect(x: 500, y: 1440, width: 1512, height: 982)
        let open = step(2555, 1400, 8, 0, [tall, beside]).carried
        expect(open == CGPoint(x: 2560, y: 1400), "open edge beside a shorter display: \(open)")
        let side = step(505, 2300, -8, 0, [tall, under]).carried
        expect(side == CGPoint(x: 500, y: 2300), "open edge below a wider display: \(side)")
        expect(step(1000, 1070, 0, 30, span).posted.y < 1080, "left display keeps its own, lower bottom")
    }

    /// A recorded UUID outranks list position; without one, the index decides.
    static func testSpecificDisplayResolution() {
        let main = CGMainDisplayID()
        expect(DisplayMapper.specificDisplay(index: 2, uuid: "", in: [11, 22]) == 22,
               "no UUID: index picks by list position")
        expect(DisplayMapper.specificDisplay(index: 1, uuid: "0-0-0", in: [11, 22]) == 11,
               "unreliable UUID: index picks by list position")
        expect(DisplayMapper.specificDisplay(index: 5, uuid: "", in: [11, 22]) == main,
               "index past the list: main display")
        // Toggle Display's first press moves on from the display in use.
        expect(DisplayMapper.nextTogglePlace(after: 0, in: [11, 22], mappedTo: 22) == 0, "from the second to the first")
        expect(DisplayMapper.nextTogglePlace(after: 1, in: [11, 22], mappedTo: 11) == 1, "from the first to the second")
        expect(DisplayMapper.nextTogglePlace(after: 1, in: [11, 22, 33], mappedTo: nil) == 2, "then around in order")
        expect(DisplayMapper.nextTogglePlace(after: 1, in: [22, 33], mappedTo: 11) == 0, "one outside starts at the first")
        // The displays chosen for Toggle and Span.
        let ids: [CGDirectDisplayID] = [11, 22, 33]
        let names: (CGDirectDisplayID) -> String = { $0 == 33 ? "0-0-0" : "\($0)-1-1" }
        func chosen(_ stored: String) -> Set<CGDirectDisplayID> {
            DisplayMapper.chosenDisplays(stored: stored, in: ids, main: 11, identity: names)
        }
        expect(chosen("") == [], "nothing chosen: every display")
        expect(chosen("22-1-1, 11-1-1") == [11, 22], "all of them connected")
        expect(chosen("22-1-1,8-1-1") == [22], "one connected, one not")
        expect(chosen("8-1-1,9-1-1") == [11], "none connected: the main display, not every one")
        expect(chosen("0-0-0") == [11], "a display without an identity can't be told")
        expect(chosen("2,3") == [], "the old format of plain numbers: every display")
        expect(chosen("2,22-1-1") == [22], "old numbers beside a choice are skipped")
        // Two displays of one model, neither with a serial number.
        let twins: (CGDirectDisplayID) -> String = { $0 == 33 ? "9-9-9" : "100-7-0" }
        expect(DisplayMapper.specificDisplay(index: 2, uuid: "100-7-0", in: [11, 22, 33], identity: twins) == 22,
               "twins: the one chosen, not the first")
        expect(DisplayMapper.specificDisplay(index: 2, uuid: "9-9-9", in: [11, 22, 33], identity: twins) == 33,
               "a unique identity still outranks the position")
        expect(DisplayMapper.specificDisplay(index: 2, uuid: "5-6-7", in: [11, 22, 33], identity: twins) == nil,
               "an absent display leaves the main one")
        expect(DisplayMapper.specificDisplay(index: 1, uuid: "5-6-7", in: [11, 22]) == main,
               "recorded display unplugged: main display, not the index")
        let mainUUID = CalibrationKey.uuidString(for: main)
        if CalibrationKey.isReliable(mainUUID) {
            expect(DisplayMapper.specificDisplay(index: 1, uuid: mainUUID, in: [11, main]) == main,
                   "recorded display found at a new list position")
        }
    }

    /// A zero range maps nowhere instead of to NaN, which traps when posted,
    /// and leaves relative mode working once a real range arrives.
    static func testZeroRangeMapsNowhere() {
        func point(x: Int, max: Int) -> TabletPoint {
            TabletPoint(
                x: x, y: 0, maxX: max, maxY: max, pressure: 0, maxPressure: 1,
                tiltX: 0, tiltY: 0, penButton1: false, penButton2: false,
                eraser: false, inProximity: true, hoverDistance: 0)
        }
        var mapper = DisplayMapper()
        let snapshot = InjectionSnapshot.fixture()
        expect(mapper.mapToScreen(point(x: 0, max: 0), snapshot: snapshot, deviceProductID: 0) == nil,
               "zero range: no absolute position")

        let start = CGPoint(x: 100, y: 100)
        func relative(_ p: TabletPoint) -> CGPoint {
            mapper.resolveRelativePoint(
                p, snapshot: snapshot, currentCursorPosition: start, deviceProductID: 0)
        }
        _ = relative(point(x: 0, max: 0))
        expect(relative(point(x: 0, max: 0)) == start, "zero range: relative cursor stays put")
        let moved = relative(point(x: 1000, max: 10000))
        expect(moved.x.isFinite && moved.x > start.x, "real range afterward: relative cursor moves")
    }

    /// A pointer another device moved while the pen rested becomes the new
    /// start; one whose reading only trails MockTab's own move doesn't.
    static func testPointerMovedElsewhere() {
        let sent = CGPoint(x: 700, y: 400), away = CGPoint(x: 200, y: 200)
        func moved(_ p: CGPoint, _ last: CGPoint?, _ pause: TimeInterval) -> Bool {
            DisplayMapper.pointerMovedElsewhere(p, lastSent: last, sinceSent: pause)
        }
        expect(moved(away, sent, 0.5), "moved while the pen rested")
        expect(!moved(away, sent, 0.005), "reading trails a move just sent")
        expect(!moved(CGPoint(x: 701, y: 401), sent, 0.5), "rounding isn't a move")
        expect(moved(away, nil, 0.5), "a finger moved it")
    }

    /// The largest centered shape inside a rectangle, and how a crop turns
    /// with the tablet.
    static func testShapesStayCentered() {
        let wide = CGRect(x: 100, y: 50, width: 2000, height: 1000)
        expect(DisplayMapper.aspectFitRect(wide, aspect: 1) == CGRect(x: 600, y: 50, width: 1000, height: 1000), "narrower shape")
        expect(DisplayMapper.aspectFitRect(wide, aspect: 4) == CGRect(x: 100, y: 300, width: 2000, height: 500), "wider shape")
        expect(DisplayMapper.aspectFitRect(wide, aspect: 0) == wide, "no shape, no change")

        // 2:1 surface onto a square screen, then a square one onto 2:1.
        let narrow = DisplayMapper.proportionalCrop(
            areaX: 0, areaY: 0, areaW: 2000, areaH: 1000, effMaxX: 2000, effMaxY: 1000, surfaceAspect: 2, displayAspect: 1)
        expect(narrow == (500, 0, 1000, 1000), "surface wider than the screen: \(narrow)")
        let low = DisplayMapper.proportionalCrop(
            areaX: 0, areaY: 0, areaW: 1000, areaH: 1000, effMaxX: 1000, effMaxY: 1000, surfaceAspect: 1, displayAspect: 2)
        expect(low == (0, 250, 1000, 500), "surface taller than the screen: \(low)")

        let crop = DisplayMapper.orientedCropRect(
            areaX: 0, areaY: 0, areaWidth: 0.25, areaHeight: 0.5, orientation: .landscapeFlipped)
        expect(crop == (0.75, 0.5, 0.25, 0.5), "a flipped tablet's corner moves to the opposite one: \(crop)")
    }

    /// The parallax offset moves the point, which stops at the screen's edges.
    static func testParallaxOffsetMovesThePoint() {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        guard bounds.width > 100 else { return }
        func map(_ x: Int, _ y: Int, _ snapshot: InjectionSnapshot) -> CGPoint? {
            var mapper = DisplayMapper()
            return mapper.mapToScreen(
                TabletPoint(
                    x: x, y: y, maxX: 1000, maxY: 1000, pressure: 0, maxPressure: 1, tiltX: 0, tiltY: 0,
                    penButton1: false, penButton2: false, eraser: false, inProximity: true, hoverDistance: 0),
                snapshot: snapshot, deviceProductID: 0)
        }
        let nudged = InjectionSnapshot.fixture(parallaxOffsetX: 10, parallaxOffsetY: -5)
        let p = map(500, 500, nudged) ?? .zero
        expect(abs(p.x - bounds.midX - 10) < 0.01 && abs(p.y - bounds.midY + 5) < 0.01, "parallax offset adds: \(p)")
        let far = InjectionSnapshot.fixture(parallaxOffsetX: 1e6, parallaxOffsetY: -1e6)
        expect(map(500, 500, far) == CGPoint(x: bounds.maxX, y: bounds.minY), "and stops at the edges")
        expect(map(-50, 2000, .fixture()) == CGPoint(x: bounds.minX, y: bounds.maxY), "past the active area is its edge")
    }

    /// A pen at rest repeats its point. Pinning applies to moves only, or a
    /// position taken over near a hidden Dock would drift to the edge.
    static func testRestingPenStaysPut() {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        guard bounds.width > 100 else { return }
        var mapper = DisplayMapper()
        let still = TabletPoint(
            x: 500, y: 500, maxX: 1000, maxY: 1000, pressure: 0, maxPressure: 1, tiltX: 0, tiltY: 0,
            penButton1: false, penButton2: false, eraser: false, inProximity: true, hoverDistance: 0)
        for cursor in [CGPoint(x: bounds.midX, y: bounds.maxY - 1), CGPoint(x: bounds.minX, y: bounds.midY + 0.4)] {
            mapper.clearRelativeAnchor()
            for _ in 0..<3 {
                let p = mapper.resolveRelativePoint(
                    still, snapshot: .fixture(), currentCursorPosition: cursor, deviceProductID: 0)
                expect(p == cursor, "a resting pen leaves the pointer at \(cursor): \(p)")
            }
        }
    }

    /// A lifted mouse holds the pointer, and setting it down elsewhere goes on
    /// from there without a jump.
    static func testLiftedMouseHoldsThePointer() {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        guard bounds.width > 100 else { return }
        var mapper = DisplayMapper()
        let start = CGPoint(x: bounds.midX, y: bounds.midY)
        func move(_ x: Int, lifted: Bool, cursor: CGPoint = start) -> CGPoint {
            mapper.resolveRelativePoint(
                TabletPoint(
                    x: x, y: 5000, maxX: 10000, maxY: 10000, pressure: 0, maxPressure: 1, tiltX: 0, tiltY: 0,
                    penButton1: false, penButton2: false, eraser: false, inProximity: true, hoverDistance: 0),
                snapshot: .fixture(), currentCursorPosition: cursor, deviceProductID: 0, lifted: lifted)
        }
        for x in stride(from: 5000, through: 5300, by: 50) { _ = move(x, lifted: false) }
        let before = move(5350, lifted: false)
        expect(before.x > start.x, "the mouse moves the pointer: \(before)")
        // The system's reading of the pointer trails, so a lift must not adopt it.
        for x in stride(from: 5300, through: 3000, by: -100) {
            let held = move(x, lifted: true, cursor: start)
            expect(held == before, "a lifted mouse holds the pointer: \(held), not \(before)")
        }
        let landed = move(3000, lifted: false)
        expect(landed == before, "landing elsewhere doesn't jump: \(landed)")
        var after = landed
        for x in stride(from: 3050, through: 3300, by: 50) { after = move(x, lifted: false) }
        expect(after.x > before.x && after.x - before.x < bounds.width / 4, "and goes on from there: \(after)")
        // Coming down from out of range moves nothing either.
        mapper.clearRelativeAnchor()
        for x in stride(from: 6000, through: 7000, by: 100) {
            expect(move(x, lifted: true) == start, "a mouse on its way down leaves the pointer alone")
        }
    }

    /// A mouse moves the pointer by its own travel, so the tablet's crop and
    /// the way it maps to the display don't change its speed.
    static func testMouseSpeedIgnoresTheMapping() {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        guard bounds.width > 100 else { return }
        func travel(_ snapshot: InjectionSnapshot, speed: Double?, pid: Int = 0) -> CGFloat {
            var mapper = DisplayMapper()
            let start = CGPoint(x: bounds.minX + 10, y: bounds.midY)
            var p = start
            for x in stride(from: 1000, through: 1400, by: 20) {
                p = mapper.resolveRelativePoint(
                    TabletPoint(
                        x: x, y: 5000, maxX: 10000, maxY: 10000, pressure: 0, maxPressure: 1, tiltX: 0, tiltY: 0,
                        penButton1: false, penButton2: false, eraser: false, inProximity: true, hoverDistance: 0),
                    snapshot: snapshot, currentCursorPosition: start, deviceProductID: pid, mouseSpeed: speed)
                usleep(5000)
            }
            return p.x - start.x
        }
        let half = InjectionSnapshot.fixture(activeAreaWidth: 0.5, activeAreaHeight: 0.5)
        let full = travel(.fixture(), speed: 1), cropped = travel(half, speed: 1)
        expect(full > 50 && abs(cropped / full - 1) < 0.25, "a crop leaves a mouse's speed alone: \(full), \(cropped)")
        expect(travel(half, speed: nil) > travel(.fixture(), speed: nil) * 1.5, "and speeds a pen up")
        let slow = travel(.fixture(), speed: 0.5)
        expect(abs(slow / full - 0.5) < 0.15, "half speed goes half as far: \(slow), \(full)")
        // On the wireless kit, the paired tablet's size counts: a PTH-850 is
        // wider than the stand-in size.
        var paired = InjectionSnapshot.fixture()
        paired.pairedProductID = 0x0028
        expect(travel(paired, speed: 1) > full * 1.2, "a wireless tablet uses its own size")
    }

    static func main() {
        testMouseSpeedIgnoresTheMapping()
        testRestingPenStaysPut()
        testLiftedMouseHoldsThePointer()
        testShapesStayCentered()
        testParallaxOffsetMovesThePoint()
        testZeroRangeMapsNowhere()
        testPointerMovedElsewhere()
        testDefaultRegionIsWholeDisplay()
        testPartialRegionNarrowsIntoSubRect()
        testOffsetRegionTranslatesOrigin()
        testRegionRespectsNonZeroDisplayOrigin()
        testCacheInvalidatesOnRegionChangeAlone()
        testTouchAspectFollowsOrientation()
        testTouchAspectFollowsCrop()
        testTiltTurnsWithPosition()
        testEdgePinningFollowsEachDisplay()
        testRelativeStepStaysOnDisplays()
        testSpecificDisplayResolution()

        finish()
    }
}
