// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CoreGraphics
import os
import TabletKit

private let displayMapperLog = Logger(subsystem: "com.cyzor.mocktab", category: "inject")

/// Maps tablet points and raw touch reports to screen coordinates: display
/// selection, orientation and active-area crop, multi-point calibration, and
/// relative (mouse-like) mode.
///
/// `InputInjector` holds this as a `var` field and calls its mutating methods
/// inline on the hot path. All reads and writes happen on HIDThread.
struct DisplayMapper {

    /// Insets an active-area crop rect (in raw device units) so its visual
    /// aspect ratio matches the display's, avoiding stretching. Shared by
    /// `mapToScreen` (runtime injection), `CalibrationSession.normalizeRawPoint`
    /// (calibration-sample normalization), and the Active Area editor's
    /// preview overlay.
    ///
    /// `surfaceAspect` should already reflect orientation (swapped if the
    /// device is in a portrait orientation) and any vendor-profile physical
    /// mm aspect; pass `effMaxX / effMaxY` for isotropic hardware with no mm
    /// data. `areaX/Y/W/H` are the pre-crop active-area rect in raw units
    /// (already scaled by the user's active-area fractions); `effMaxX/Y` are
    /// the oriented axis ranges the crop rect lives within.
    static func proportionalCrop(
        areaX: Double, areaY: Double, areaW: Double, areaH: Double,
        effMaxX: Double, effMaxY: Double,
        surfaceAspect: Double, displayAspect: Double
    ) -> (areaX: Double, areaY: Double, areaW: Double, areaH: Double) {
        var areaX = areaX, areaY = areaY, areaW = areaW, areaH = areaH
        // Crop as a *ratio of aspects*, never by cross-multiplying one axis's
        // raw units against the other's: nothing guarantees the two axes
        // share a units-per-mm scale, and if they don't, `areaH *
        // displayAspect` is not an X-axis length. For isotropic hardware
        // these expressions reduce exactly to the old areaH*displayAspect /
        // areaW/displayAspect forms.
        let tabletAspect = surfaceAspect * (areaW / effMaxX) / (areaH / effMaxY)
        if tabletAspect > displayAspect {
            let effectiveW = areaW * (displayAspect / tabletAspect)
            areaX += (areaW - effectiveW) / 2
            areaW = effectiveW
        } else if tabletAspect < displayAspect {
            let effectiveH = areaH * (tabletAspect / displayAspect)
            areaY += (areaH - effectiveH) / 2
            areaH = effectiveH
        }
        return (areaX, areaY, areaW, areaH)
    }

    // MARK: - Display bounds cache

    private var cachedDisplayBounds: CGRect = .zero
    private var cachedDisplayIndex: Int = Int.min
    /// Tracked alongside `cachedDisplayIndex` so a display-region-only change
    /// (index unchanged) still invalidates the cache — index alone doesn't
    /// capture that.
    private var cachedDisplayRegion: (x: Double, y: Double, w: Double, h: Double) = (0, 0, 1, 1)
    /// Tracked alongside `cachedDisplayIndex` because Toggle/Span mode keeps
    /// `targetDisplayIndex` constant regardless of which displays are
    /// selected — without this, editing the selection while already in
    /// Toggle/Span wouldn't invalidate the cache.
    private var cachedToggleDisplayIDs: Set<CGDirectDisplayID> = []
    private var cachedDisplayUUID: String = ""
    private var cachedTargetUUID: String = ""
    /// Bounds of every display inside the Span/All union (selected or not);
    /// empty for a single display. Edge pinning works per display, not on
    /// the union.
    private var cachedMemberRects: [CGRect] = []
    /// Hidden Dock's edge, re-read every `dockEdgeRefreshInterval`.
    private var cachedDockEdge: DockEdge?
    /// Every active display, for relative touch and pen, which roam the
    /// whole desktop. Cleared with the display cache.
    private var cachedDesktopRects: [CGRect]?
    private var dockEdgeCheckedAt: TimeInterval = -.infinity
    private var cachedCalibration: CalibrationEntry?
    private var cachedCalibrationOrientation: Int = -1
    /// Toggle Display's place in its rotation, nil until the first press. The
    /// screen last chosen for the tablet stands in until then, so a relaunch
    /// doesn't send the pen to the main screen.
    private var togglePlace: Int?

    /// Cached physical active-area aspect ratio (width/height in mm),
    /// invalidated when the device's productID changes. nil when the registry
    /// doesn't have mm dimensions for this device, or the raw digitizer
    /// coordinate space happens to be isotropic (physical aspect and raw
    /// maxX/maxY ratio agree, as on Wacom hardware) — either way proportional
    /// mapping falls back to the raw-unit ratio. Needed because raw
    /// coordinate density isn't always the same on both axes (confirmed on
    /// Xencelabs' Pen Display: X and Y have very different units-per-mm), so
    /// `areaW / areaH` in raw units is not a reliable proxy for the tablet's
    /// visual aspect ratio — using it directly let proportional mapping
    /// letterbox against a fictitious ~2.7x-too-tall "aspect ratio" and
    /// badly distort the mapped area.
    private var cachedPhysicalAspect: Double?
    private var cachedAspectSpecPID: Int = -1

    /// Last pen position (oriented raw units) while in relative mode.
    /// Cleared at proximity exit so the first report after hover-entry doesn't
    /// produce a large jump.
    private var lastRelativeNorm: CGPoint? = nil

    /// The relative-mode cursor position, owned here as an unrounded float and
    /// carried report-to-report — not re-read from the OS cursor each time.
    /// Re-reading (`CGEvent(source: nil).location`) races WindowServer's async
    /// commit of the previous posted move: at ~5ms between reports the readback
    /// often hasn't caught up yet, so computing the next delta from a stale
    /// base produces a stall-then-jump stutter (worse the higher the report
    /// rate — Xencelabs' faster stream hobbles more visibly than Wacom's).
    /// Owning the position sidesteps the race entirely and doubles as the
    /// sub-point accumulator: only the final post is rounded, the stored value
    /// keeps its fraction. Seeded from the real cursor once per anchor (first
    /// report after proximity entry) so it can't drift from reality.
    private var ownedRelativePosition: CGPoint? = nil
    /// The point last returned. A pen at rest repeats it, since pinning a
    /// position taken over from another device would move the pointer.
    private var lastRelativePosted: CGPoint? = nil

    /// Cached physical active-area size in millimeters, used to convert
    /// relative-mode deltas into a gain expressed relative to real pen
    /// travel rather than tablet-model-specific raw units. Invalidated when
    /// the device's productID changes.
    private var cachedRelativeSurfaceMM: (w: Double, h: Double)?
    private var cachedRelativeSurfaceSpecPID: Int = -1

    /// The last mapping's scale: screen points across the whole oriented
    /// surface on each axis. Nil before the pen has been mapped.
    private var lastMappingScale: (acrossX: Double, acrossY: Double, swapsAxes: Bool)?

    /// Speed-dependent scaling for relative mode; see `RelativeBallistics`.
    private var relativeBallistics = RelativeBallistics()
    private var lastRelativeTime: TimeInterval = 0

    /// Fallback physical width/height (mm) used when the device's active
    /// area isn't in the registry (no vendor mm data). Matches a typical
    /// mid-size tablet so relative mode still feels reasonable rather than
    /// falling back to the old screen-union-relative behavior.
    private static let relativeFallbackSurfaceMM: (w: Double, h: Double) = (216, 135)

    // MARK: - Cache invalidation

    /// Forces a display-bounds and calibration cache miss on the next lookup.
    /// Called when the target display changes (settings edit, screen
    /// reconfiguration) or the toggle rotation advances.
    mutating func invalidateDisplayCache() {
        cachedDisplayIndex = Int.min
        cachedCalibrationOrientation = -1
        cachedDesktopRects = nil
    }

    /// Force re-read of calibration data on next inject.
    /// Call after calibration data is stored or cleared.
    mutating func invalidateCalibrationCache() {
        cachedCalibrationOrientation = -1
    }

    /// Clears the relative-mode anchor. Call at proximity exit and on
    /// deadzone rejection so the pen doesn't re-anchor from stale state.
    mutating func clearRelativeAnchor() {
        lastRelativeNorm = nil
        ownedRelativePosition = nil
        lastRelativePosted = nil
        relativeBallistics.reset()
    }

    // MARK: - Orientation

    /// Rotates a raw device-space point (and its axis maxima) into oriented
    /// (post-rotation) space. Shared by `mapToScreen`, `resolveRelativePoint`,
    /// the touch injection path (`InputInjector+Touch.swift`), and
    /// `CalibrationSession.normalizeRawPoint`.
    static func orient(
        x: Double, y: Double, maxX: Double, maxY: Double, orientation: TabletOrientation
    ) -> (ox: Double, oy: Double, effMaxX: Double, effMaxY: Double) {
        switch orientation {
        case .landscape:
            return (x, y, maxX, maxY)
        case .portrait:  // 90° CCW — USB port moves to right
            return (y, maxX - x, maxY, maxX)
        case .landscapeFlipped:  // 180° — USB port at top
            return (maxX - x, maxY - y, maxX, maxY)
        case .portraitFlipped:  // 90° CW — USB port moves to left
            return (maxY - y, x, maxY, maxX)
        }
    }

    /// Turns a tilt vector the way `orient` turns a position, so a pen leaning
    /// toward you on a turned tablet still reads as leaning toward you. A
    /// vector has no origin, so the maxima are zero.
    static func orientTilt(
        x: Double, y: Double, orientation: TabletOrientation
    ) -> (x: Double, y: Double) {
        let o = orient(x: x, y: y, maxX: 0, maxY: 0, orientation: orientation)
        return (o.ox, o.oy)
    }

    /// Rotates a raw-space crop rect (fractions of the raw axes) into
    /// oriented-space fractions, by running the rect's two opposite corners
    /// through `orient` (with maxX=maxY=1, the fraction-space unit square)
    /// and normalizing the result back into (x, y, w, h) form — `orient`
    /// stays the single source of truth for the rotation math. Used by the
    /// touch injection path, whose crop rect (`touchAreaX/Y/Width/Height`)
    /// is stored in raw space — unlike pen's `activeAreaX/Y/Width/Height`,
    /// which are already stored oriented.
    static func orientedCropRect(
        areaX: Double, areaY: Double, areaWidth: Double, areaHeight: Double,
        orientation: TabletOrientation
    ) -> (x: Double, y: Double, w: Double, h: Double) {
        let (x1, y1, _, _) = orient(
            x: areaX, y: areaY, maxX: 1, maxY: 1, orientation: orientation)
        let (x2, y2, _, _) = orient(
            x: areaX + areaWidth, y: areaY + areaHeight, maxX: 1, maxY: 1, orientation: orientation)
        return (
            x: Swift.min(x1, x2), y: Swift.min(y1, y2),
            w: Swift.abs(x2 - x1), h: Swift.abs(y2 - y1))
    }

    /// Largest centered sub-rect of `bounds` matching `aspect` (w/h).
    /// `aspect <= 0` returns `bounds` unchanged.
    static func aspectFitRect(_ bounds: CGRect, aspect: Double) -> CGRect {
        guard aspect > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let boundsAspect = bounds.width / bounds.height
        var w = bounds.width
        var h = bounds.height
        if boundsAspect > aspect {
            w = bounds.height * CGFloat(aspect)
        } else {
            h = bounds.width / CGFloat(aspect)
        }
        return CGRect(
            x: bounds.minX + (bounds.width - w) / 2,
            y: bounds.minY + (bounds.height - h) / 2,
            width: w, height: h)
    }

    /// Physical w/h of a normalized crop of a `widthMM`×`heightMM` surface,
    /// as it sits once the tablet is turned to `orientation`. `crop` is in
    /// already-oriented 0…1 space (`orientedCropRect`), so only the surface
    /// size needs swapping.
    static func orientedCropAspect(
        widthMM: Double, heightMM: Double,
        crop: (x: Double, y: Double, w: Double, h: Double),
        orientation: TabletOrientation
    ) -> Double {
        let (w, h) = orientation.swapsAxes ? (heightMM, widthMM) : (widthMM, heightMM)
        guard crop.h > 0, h > 0 else { return 0 }
        return (crop.w * w) / (crop.h * h)
    }

    // MARK: - Point mapping

    /// In relative mode: moves the cursor from where it is by the pen's travel
    /// since the previous report.
    ///
    /// The travel is first scaled exactly as absolute mode would draw it (crop,
    /// display region, proportional mapping), so relative mode keeps the same
    /// proportions, the way touch does. `RelativeBallistics` then speeds up
    /// quick sweeps and holds a resting pen still. Sub-point remainders are
    /// carried across reports. The cursor roams every display and stops a
    /// fraction of a point inside the desktop's outer edges, as in absolute
    /// mode. A `lifted` mouse holds the cursor and re-anchors on each report, so
    /// setting it down elsewhere doesn't jump.
    ///
    /// With `mouseSpeed`, the tool is a mouse: its travel in millimeters alone
    /// moves the cursor, times that speed, whatever the crop or display.
    mutating func resolveRelativePoint(
        _ point: TabletPoint, snapshot: InjectionSnapshot, currentCursorPosition: CGPoint,
        deviceProductID: Int, lifted: Bool = false, mouseSpeed: Double? = nil
    ) -> CGPoint {
        let orientation = snapshot.tabletOrientation
        let (ox, oy, effMaxX, effMaxY) = Self.orient(
            x: Double(point.x), y: Double(point.y),
            maxX: Double(point.maxX), maxY: Double(point.maxY), orientation: orientation)
        let pen = CGPoint(x: ox, y: oy)

        // First report after proximity entry: anchor without moving, seeding
        // the owned position from the real cursor so it can't drift from
        // reality across a proximity exit/re-entry.
        let now = ProcessInfo.processInfo.systemUptime
        guard let prev = lastRelativeNorm else {
            lastRelativeNorm = pen
            lastRelativeTime = now
            relativeBallistics.reset()
            ownedRelativePosition = currentCursorPosition
            lastRelativePosted = currentCursorPosition
            return currentCursorPosition
        }
        lastRelativeNorm = pen
        let dt = now - lastRelativeTime
        lastRelativeTime = now
        if lifted, let lastRelativePosted {
            relativeBallistics.reset()
            return lastRelativePosted
        }

        let dox: Double = ox - Double(prev.x)
        let doy: Double = oy - Double(prev.y)

        // Absolute mode's scale, points per raw unit on each axis.
        let bounds = displayBounds(for: snapshot)
        let area = mappedArea(
            snapshot: snapshot, deviceProductID: deviceProductID, orientation: orientation,
            effMaxX: effMaxX, effMaxY: effMaxY, displayBounds: bounds)
        let pointsX: Double = dox * Double(bounds.width) / area.w
        let pointsY: Double = doy * Double(bounds.height) / area.h

        // Physical travel for speed and rest detection.
        // A wireless receiver has no size of its own; the paired tablet does.
        let surfaceProductID = mouseSpeed != nil && snapshot.pairedProductID != 0
            ? snapshot.pairedProductID : deviceProductID
        let surfaceMM = relativeSurfaceMM(deviceProductID: surfaceProductID)
        let widthMM: Double = orientation.swapsAxes ? surfaceMM.h : surfaceMM.w
        let heightMM: Double = orientation.swapsAxes ? surfaceMM.w : surfaceMM.h
        let dxMM = dox / effMaxX * widthMM
        let dyMM = doy / effMaxY * heightMM
        // A zero range makes these NaN, which would stick in the ballistics
        // and the owned position. Keep the cursor put.
        guard dxMM.isFinite, dyMM.isFinite, pointsX.isFinite, pointsY.isFinite else {
            return ownedRelativePosition ?? currentCursorPosition
        }
        let (dx, dy) = relativeBallistics.cursorDelta(
            dxMM: dxMM, dyMM: dyMM,
            dxPoints: mouseSpeed.map { dxMM * $0 } ?? pointsX,
            dyPoints: mouseSpeed.map { dyMM * $0 } ?? pointsY,
            dt: dt, curve: mouseSpeed == nil ? .pen : .mouse)
        if dx == 0, dy == 0, let lastRelativePosted { return lastRelativePosted }

        // Accumulate on the owned float — never on a value read back from the
        // OS. The float itself carries sub-point precision across reports, so
        // slow motion still registers instead of rounding away to nothing;
        // only the returned point is rounded.
        let base = ownedRelativePosition ?? currentCursorPosition
        let dockEdge = refreshDockEdge()
        let step = Self.relativeStep(
            from: base, dx: dx, dy: dy, displays: desktopRects(), dockEdge: dockEdge)
        ownedRelativePosition = step.carried
        lastRelativePosted = step.posted
        return step.posted
    }

    /// Whether something other than the pen moved the pointer since MockTab
    /// last sent it to `lastSent` (nil after a finger did). The pointer's
    /// reading trails a move just sent, so only a pause makes it trustworthy.
    static func pointerMovedElsewhere(_ cursor: CGPoint, lastSent: CGPoint?, sinceSent: TimeInterval) -> Bool {
        guard sinceSent > 0.12 else { return false }
        guard let lastSent else { return true }
        return hypot(cursor.x - lastSent.x, cursor.y - lastSent.y) > 2
    }

    /// One relative move from `base`. `carried` stays on the display it
    /// lands on, or stops at the edge of the one it's leaving where no other
    /// continues, as a mouse does. It's unpinned, so slow motion can leave
    /// an edge. `posted` is pinned inside outer edges, after rounding
    /// when `rounded`: a display's far edge lies past its last column, where
    /// clicks hit no window.
    static func relativeStep(
        from base: CGPoint, dx: CGFloat, dy: CGFloat, displays: [CGRect], dockEdge: DockEdge?,
        rounded: Bool = true
    ) -> (carried: CGPoint, posted: CGPoint) {
        let moved = CGPoint(x: base.x + dx, y: base.y + dy)
        func post(_ p: CGPoint) -> CGPoint { rounded ? CGPoint(x: p.x.rounded(), y: p.y.rounded()) : p }
        guard let union = displays.first.map({ displays.dropFirst().reduce($0) { $0.union($1) } }),
              let screen = displays.first(where: { $0.contains(moved) }) ?? display(for: base, among: displays)
        else { return (moved, post(moved)) }
        let carried = clamp(moved, to: screen)
        let posted = pinNearEdges(post(carried), in: union, members: displays, dockEdge: dockEdge)
        return (carried, posted)
    }

    /// One relative touch move across every display. Unrounded: touch posts
    /// sub-point positions.
    mutating func touchRelativeStep(
        from base: CGPoint, dx: CGFloat, dy: CGFloat
    ) -> (carried: CGPoint, posted: CGPoint) {
        let dockEdge = refreshDockEdge()
        return Self.relativeStep(
            from: base, dx: dx, dy: dy, displays: desktopRects(), dockEdge: dockEdge, rounded: false)
    }

    /// Physical active-area size (mm) for the given device, cached per
    /// productID. Checks the Wacom registry first, then vendor profiles
    /// (Xencelabs etc.), falling back to a representative mid-size tablet
    /// when no mm data is registered for the device.
    private mutating func relativeSurfaceMM(deviceProductID: Int) -> (w: Double, h: Double) {
        if cachedRelativeSurfaceSpecPID == deviceProductID, let cached = cachedRelativeSurfaceMM {
            return cached
        }
        var result = Self.relativeFallbackSurfaceMM
        if let spec = WacomDeviceRegistry.spec(for: deviceProductID),
            let w = spec.activeWidthMM, w > 0, let h = spec.activeHeightMM, h > 0
        {
            result = (w, h)
        } else if let profile = VendorDeviceRegistry.profile(forProductID: deviceProductID),
            let w = profile.activeWidthMM, w > 0, let h = profile.activeHeightMM, h > 0
        {
            result = (w, h)
        }
        cachedRelativeSurfaceMM = result
        cachedRelativeSurfaceSpecPID = deviceProductID
        return result
    }

    /// Screen points per millimeter of pen travel at the last mapping, the
    /// mean of the two axes. Nil before the pen has been mapped.
    mutating func screenPointsPerMM(deviceProductID: Int) -> Double? {
        guard let scale = lastMappingScale else { return nil }
        let mm = relativeSurfaceMM(deviceProductID: deviceProductID)
        let (w, h) = scale.swapsAxes ? (mm.h, mm.w) : (mm.w, mm.h)
        let perMM = (scale.acrossX / w + scale.acrossY / h) / 2
        return perMM.isFinite && perMM > 0 ? perMM : nil
    }

    /// Where `point` sits on the tablet, in millimeters from its origin. Nil
    /// for a zero range.
    mutating func penMillimeters(_ point: TabletPoint, deviceProductID: Int) -> CGPoint? {
        guard point.maxX > 0, point.maxY > 0 else { return nil }
        let mm = relativeSurfaceMM(deviceProductID: deviceProductID)
        return CGPoint(x: Double(point.x) / Double(point.maxX) * mm.w, y: Double(point.y) / Double(point.maxY) * mm.h)
    }

    /// Maps a tablet point to screen coordinates, accounting for orientation and active area cropping.
    /// Returns nil when the point can't be mapped, such as from a zero range.
    mutating func mapToScreen(
        _ point: TabletPoint, snapshot: InjectionSnapshot, deviceProductID: Int
    ) -> CGPoint? {
        let displayBounds = displayBounds(for: snapshot)

        // Apply orientation transform before the active-area crop.
        // The active-area fractions are defined in oriented (post-rotation) space,
        // so the transform runs on raw hardware coordinates first, then the crop.
        let rawX = Double(point.x)
        let rawY = Double(point.y)
        let rawMaxX = Double(point.maxX)
        let rawMaxY = Double(point.maxY)

        let orientation = snapshot.tabletOrientation
        let (ox, oy, effMaxX, effMaxY) = Self.orient(
            x: rawX, y: rawY, maxX: rawMaxX, maxY: rawMaxY, orientation: orientation)

        let (areaX, areaY, areaW, areaH) = mappedArea(
            snapshot: snapshot, deviceProductID: deviceProductID, orientation: orientation,
            effMaxX: effMaxX, effMaxY: effMaxY, displayBounds: displayBounds)

        // Clamped, not rejected: once the pen tip is beyond the mapped
        // active area, the cursor is already sitting at the edge of where
        // it can appear onscreen — exactly like a physical mouse cursor
        // pinned at a monitor's edge while the mouse keeps moving past it.
        // Overshoot past the boundary simply doesn't matter once clamped,
        // however far or erratic it gets, so there's no need to detect or
        // filter it upstream. Matches the existing touch-at-screen-edges precedent
        // (`DisplayMapper.pinNearEdges`, +Touch.swift) that made
        // touch-triggered Dock reveal reliable the same way.
        let relX = Swift.min(Swift.max((ox - areaX) / areaW, 0), 1)
        let relY = Swift.min(Swift.max((oy - areaY) / areaH, 0), 1)

        // Apply multi-point calibration transform in normalized space (if available).
        var calX = relX, calY = relY
        let orientRaw = orientation.rawValue
        if cachedCalibrationOrientation != orientRaw {
            cachedCalibration = snapshot.calibration(for: orientation,
                                                     displayUUID: cachedDisplayUUID)
            cachedCalibrationOrientation = orientRaw
        }
        if let cal = cachedCalibration {
            (calX, calY) = cal.apply(to: (relX, relY))
        }

        var sx = displayBounds.minX + calX * displayBounds.width
        var sy = displayBounds.minY + calY * displayBounds.height

        // Additive fine-tune offset (points, user-configured) — stacks on top of calibration.
        sx += snapshot.parallaxOffsetX
        sy += snapshot.parallaxOffsetY

        // Clamping keeps NaN, and posting it traps.
        guard sx.isFinite, sy.isFinite else { return nil }
        sx = Swift.min(Swift.max(sx, displayBounds.minX), displayBounds.maxX)
        sy = Swift.min(Swift.max(sy, displayBounds.minY), displayBounds.maxY)
        return CGPoint(x: sx, y: sy)
    }

    /// The active area in oriented raw units that maps onto `displayBounds`,
    /// after the user's crop and, when proportional mapping is on, the aspect
    /// correction. Shared by absolute mapping and relative mode's scale.
    private mutating func mappedArea(
        snapshot: InjectionSnapshot, deviceProductID: Int, orientation: TabletOrientation,
        effMaxX: Double, effMaxY: Double, displayBounds: CGRect
    ) -> (x: Double, y: Double, w: Double, h: Double) {
        var areaX = snapshot.activeAreaX * effMaxX
        var areaY = snapshot.activeAreaY * effMaxY
        var areaW = Swift.max(snapshot.activeAreaWidth, 0.001) * effMaxX
        var areaH = Swift.max(snapshot.activeAreaHeight, 0.001) * effMaxY

        if snapshot.proportionalMapping {
            if cachedAspectSpecPID != deviceProductID {
                // Wacom hardware's raw units are isotropic, so WacomDeviceRegistry
                // doesn't need this — only vendor (Xencelabs/XP-Pen/etc.) profiles
                // carry activeWidthMM/Height for this purpose. Look up by
                // productID alone (not vendorID+productID): deviceVendorID
                // is correct at DeviceContext construction time, but proved
                // unreliable to depend on here in practice (this cache
                // observably flipped to the raw-ratio fallback partway
                // through a session, right when the pen tool was first
                // detected) — simplest fix is to not need it.
                if let profile = VendorDeviceRegistry.profile(forProductID: deviceProductID),
                    let w = profile.activeWidthMM, w > 0, let h = profile.activeHeightMM, h > 0
                {
                    cachedPhysicalAspect = w / h
                } else {
                    cachedPhysicalAspect = nil
                }
                cachedAspectSpecPID = deviceProductID
            }
            // Visual aspect of the (possibly cropped) active area. With mm
            // data: physical surface aspect, orientation-swapped, scaled by
            // the crop fractions of each axis. Without: raw-unit ratio
            // (correct for isotropic Wacom hardware).
            let surfaceAspect: Double
            if let phys = cachedPhysicalAspect {
                surfaceAspect = orientation.swapsAxes ? 1.0 / phys : phys
            } else {
                surfaceAspect = effMaxX / effMaxY
            }
            let displayAspect = Double(displayBounds.width) / Double(displayBounds.height)
            (areaX, areaY, areaW, areaH) = Self.proportionalCrop(
                areaX: areaX, areaY: areaY, areaW: areaW, areaH: areaH,
                effMaxX: effMaxX, effMaxY: effMaxY,
                surfaceAspect: surfaceAspect, displayAspect: displayAspect)
        }
        lastMappingScale = (
            Double(displayBounds.width) / areaW * effMaxX, Double(displayBounds.height) / areaH * effMaxY,
            orientation.swapsAxes)
        return (areaX, areaY, areaW, areaH)
    }

    // MARK: - Display bounds resolution

    /// Returns bounds for `snapshot.targetDisplayIndex`, using the cache when the
    /// index hasn't changed. Also used by the touch path, which shares the pen's
    /// target display.
    mutating func displayBounds(for snapshot: InjectionSnapshot) -> CGRect {
        let idx = snapshot.targetDisplayIndex
        let region = (
            snapshot.displayRegionX, snapshot.displayRegionY,
            snapshot.displayRegionWidth, snapshot.displayRegionHeight
        )
        let toggleIDs = snapshot.toggleDisplayIDs
        if cachedDisplayIndex != idx || cachedDisplayRegion != region || cachedToggleDisplayIDs != toggleIDs
            || cachedTargetUUID != snapshot.targetDisplayUUID
        {
            let (bounds, displayID, members) = resolveDisplayBoundsAndID(snapshot: snapshot)
            cachedDisplayBounds = bounds
            cachedMemberRects = members.count > 1 ? members.map { CGDisplayBounds($0) } : []
            cachedDisplayUUID = CalibrationKey.uuidString(for: displayID)
            cachedDisplayIndex = idx
            cachedDisplayRegion = region
            cachedToggleDisplayIDs = toggleIDs
            cachedTargetUUID = snapshot.targetDisplayUUID
            // Invalidate calibration cache when display changes.
            cachedCalibrationOrientation = -1
        }
        return cachedDisplayBounds
    }

    /// Queries the OS display list and returns the target display's bounds and ID.
    /// Only called on cache miss; results stored in cachedDisplayBounds/cachedDisplayUUID.
    private func resolveDisplayBoundsAndID(snapshot: InjectionSnapshot) -> (CGRect, CGDirectDisplayID, [CGDirectDisplayID]) {
        let mainID = CGMainDisplayID()
        let fallback = CGRect(
            x: 0, y: 0,
            width: CGFloat(CGDisplayPixelsWide(mainID)),
            height: CGFloat(CGDisplayPixelsHigh(mainID))
        )
        let ids = Self.activeDisplayIDs()
        guard !ids.isEmpty else {
            displayMapperLog.info("displayUnion: no active displays listed — falling back to main display")
            return (fallback, mainID, [])
        }
        let idx = snapshot.targetDisplayIndex
        if idx == TabletSettings.displayModeAll {
            // Union bounding rect spanning every active display — no single display ID.
            return (Self.unionBounds(of: ids), 0, ids)
        }
        if idx == TabletSettings.displayModeSpan {
            // Union bounding rect over the selected subset — no single display ID.
            let included = toggleRotation(snapshot: snapshot, allIDs: ids)
            guard !included.isEmpty else { return (Self.unionBounds(of: ids), 0, ids) }
            // An unselected display inside the span stays reachable, as it
            // always has; only empty space in the union counts as a gap.
            let union = Self.unionBounds(of: included)
            let surface = ids.filter { !CGDisplayBounds($0).intersection(union).isEmpty }
            return (union, 0, surface)
        }
        if idx == TabletSettings.displayModeToggle {
            let rotation = toggleRotation(snapshot: snapshot, allIDs: ids)
            guard !rotation.isEmpty else { return (CGDisplayBounds(mainID), mainID, []) }
            let place = togglePlace ?? Self.toggleStart(in: rotation, uuid: snapshot.targetDisplayUUID)
            let toggleID = rotation[place % rotation.count]
            return (CGDisplayBounds(toggleID), toggleID, [])
        }
        // Any other value resolves to exactly one specific display — either an
        // explicit 1-indexed pick, or the mainID fallback for idx==0 ("Primary
        // display", a first-class, commonly-used UI selection — not a
        // vestigial sentinel) and for any out-of-range index. The sub-region
        // narrowing applies uniformly across this whole branch, since all of
        // it resolves to a single display's bounds.
        let targetID = Self.specificDisplay(index: idx, uuid: snapshot.targetDisplayUUID, in: ids)
        return (Self.applyDisplayRegion(CGDisplayBounds(targetID), snapshot: snapshot), targetID, [])
    }

    // ── Screen-edge pinning (Dock reveal / hot corners) ─────────────────────
    // A hidden Dock and hot corners never trigger from injected moves that
    // stop at the integer bounds edge; the OS detector wants the pointer
    // fractionally *at* the edge, so positions near an edge are pinned a
    // sub-pixel inside it.

    /// How close (points) a mapped position must get to a bounds edge
    /// before it is pinned onto that edge.
    static let edgePinThreshold: CGFloat = 2.0
    /// Sub-pixel inset from the exact edge.
    static let edgePinInset: CGFloat = 0.1196
    /// Wider band on a hidden Dock's edge, so revealing it and sweeping
    /// along it don't depend on riding the tablet's last fraction of a
    /// millimeter. Applies only while the Dock hides, and only where it can
    /// appear (`dockAtEdge`); reasoned, not measured.
    static let dockEdgePinThreshold: CGFloat = 10.0
    static let dockEdgeRefreshInterval: TimeInterval = 2.0

    enum DockEdge { case bottom, left, right }

    /// The Dock's edge when it hides automatically, nil when it stays shown.
    static func hiddenDockEdge() -> DockEdge? {
        let domain = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(domain)
        guard CFPreferencesGetAppBooleanValue("autohide" as CFString, domain, nil) else { return nil }
        switch CFPreferencesCopyAppValue("orientation" as CFString, domain) as? String {
        case "left": return .left
        case "right": return .right
        default: return .bottom
        }
    }

    /// Pins `p` against the edges of the display it lands on. Across several
    /// displays that's the display under the point (or the closest one, when
    /// the point falls in a gap of the union rect), and only edges with no
    /// member display beyond them pin, so crossing between displays stays free.
    mutating func pinNearEdges(_ p: CGPoint, snapshot: InjectionSnapshot) -> CGPoint {
        let bounds = displayBounds(for: snapshot)
        return Self.pinNearEdges(p, in: bounds, members: cachedMemberRects, dockEdge: refreshDockEdge(),
            desktop: desktopRects())
    }

    /// `pinNearEdges` on one screen, whatever the pen is mapped to.
    mutating func pinNearEdges(_ p: CGPoint, of screen: CGRect) -> CGPoint {
        Self.pinNearEdges(p, in: screen, members: [], dockEdge: refreshDockEdge(), desktop: desktopRects())
    }

    /// `pinNearEdges` across every display rather than the pen's mapping.
    mutating func pinNearDesktopEdges(_ p: CGPoint) -> CGPoint {
        _ = refreshDockEdge()
        let rects = desktopRects()
        guard let union = rects.first.map({ rects.dropFirst().reduce($0) { $0.union($1) } }) else { return p }
        return Self.pinNearEdges(p, in: union, members: rects, dockEdge: cachedDockEdge)
    }

    private mutating func desktopRects() -> [CGRect] {
        if let cachedDesktopRects { return cachedDesktopRects }
        let rects = Self.activeDisplayIDs().map { CGDisplayBounds($0) }
        cachedDesktopRects = rects
        return rects
    }

    private mutating func refreshDockEdge() -> DockEdge? {
        let now = ProcessInfo.processInfo.systemUptime
        if now - dockEdgeCheckedAt >= Self.dockEdgeRefreshInterval {
            cachedDockEdge = Self.hiddenDockEdge()
            dockEdgeCheckedAt = now
        }
        return cachedDockEdge
    }

    static func pinNearEdges(
        _ p: CGPoint, in bounds: CGRect, members: [CGRect], dockEdge: DockEdge? = nil, desktop: [CGRect] = []
    ) -> CGPoint {
        guard members.count > 1 else {
            return pin(p, in: bounds, dockEdge: dockAtEdge(dockEdge, of: bounds, near: p, desktop: desktop)) { _ in true }
        }
        guard let screen = display(for: p, among: members) else { return p }
        return pin(clamp(p, to: screen), in: screen, dockEdge: dockEdge) { beyond in
            !members.contains { $0.contains(beyond) }
        }
    }

    /// `edge` where the hidden Dock could appear beside `p`, else nil. `r` can
    /// end partway across a screen, and its side can border another one.
    /// Whether it can appear between a screen and one below isn't known, so
    /// that edge counts.
    static func dockAtEdge(_ edge: DockEdge?, of r: CGRect, near p: CGPoint, desktop: [CGRect]) -> DockEdge? {
        let blocked: Bool
        switch edge {
        case nil: return nil
        case .left: blocked = desktop.contains { $0.contains(CGPoint(x: r.minX - 1, y: p.y)) }
        case .right: blocked = desktop.contains { $0.contains(CGPoint(x: r.maxX + 1, y: p.y)) }
        case .bottom:
            blocked = desktop.contains {
                $0.contains(CGPoint(x: p.x, y: r.maxY - 1)) && $0.contains(CGPoint(x: p.x, y: r.maxY + 1))
            }
        }
        return blocked ? nil : edge
    }

    /// The display under `p`. In a gap of the union, the one straight above
    /// or below (the tablet's bottom row under a shorter display belongs to
    /// it), then one level with the point, then the nearest.
    static func display(for p: CGPoint, among displays: [CGRect]) -> CGRect? {
        func distance(_ r: CGRect) -> CGFloat {
            hypot(Swift.max(r.minX - p.x, 0, p.x - r.maxX), Swift.max(r.minY - p.y, 0, p.y - r.maxY))
        }
        let column = displays.filter { p.x >= $0.minX && p.x <= $0.maxX }
        let row = displays.filter { p.y >= $0.minY && p.y <= $0.maxY }
        let pool = !column.isEmpty ? column : (!row.isEmpty ? row : displays)
        return pool.min(by: { distance($0) < distance($1) })
    }

    private static func clamp(_ p: CGPoint, to r: CGRect) -> CGPoint {
        CGPoint(x: Swift.min(Swift.max(p.x, r.minX), r.maxX), y: Swift.min(Swift.max(p.y, r.minY), r.maxY))
    }

    /// `isOuter` gets a point just past the candidate edge and says whether
    /// that edge may pin.
    private static func pin(
        _ p: CGPoint, in r: CGRect, dockEdge: DockEdge?, isOuter: (CGPoint) -> Bool
    ) -> CGPoint {
        func band(_ edge: DockEdge) -> CGFloat { dockEdge == edge ? dockEdgePinThreshold : edgePinThreshold }
        var q = p
        if p.x - r.minX < band(.left), isOuter(CGPoint(x: r.minX - 1, y: p.y)) {
            q.x = r.minX + edgePinInset
        } else if r.maxX - p.x < band(.right), isOuter(CGPoint(x: r.maxX + 1, y: p.y)) {
            q.x = r.maxX - edgePinInset
        }
        if p.y - r.minY < edgePinThreshold, isOuter(CGPoint(x: p.x, y: r.minY - 1)) {
            q.y = r.minY + edgePinInset
        } else if r.maxY - p.y < band(.bottom), isOuter(CGPoint(x: p.x, y: r.maxY + 1)) {
            q.y = r.maxY - edgePinInset
        }
        return q
    }

    /// Union bounding rect over the given display IDs. Empty input returns `.null`.
    private static func unionBounds(of ids: [CGDirectDisplayID]) -> CGRect {
        ids.map { CGDisplayBounds($0) }.reduce(CGRect.null) { $0.union($1) }
    }

    /// Active displays in list order; empty when the list can't be read. The
    /// list can shrink between the size query and the fill, so it's trimmed
    /// to the count the fill reports.
    nonisolated static func activeDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    /// The display a single-display mapping targets. A recorded UUID wins;
    /// while that display is unplugged the pen falls back to the main
    /// display. Without a usable UUID, the index picks by list position, as
    /// it does between displays of one model that report the same serial
    /// number or none.
    nonisolated static func specificDisplay(
        index: Int, uuid: String, in ids: [CGDirectDisplayID]
    ) -> CGDirectDisplayID {
        specificDisplay(index: index, uuid: uuid, in: ids, identity: CalibrationKey.uuidString(for:)) ?? CGMainDisplayID()
    }

    /// `specificDisplay` with the displays' identities passed in; nil for the
    /// main display.
    nonisolated static func specificDisplay(
        index: Int, uuid: String, in ids: [CGDirectDisplayID], identity: (CGDirectDisplayID) -> String
    ) -> CGDirectDisplayID? {
        let listed = index > 0 && index <= ids.count ? ids[index - 1] : nil
        guard index > 0, CalibrationKey.isReliable(uuid) else { return listed }
        if let listed, identity(listed) == uuid { return listed }
        return ids.first { identity($0) == uuid }
    }

    /// The connected displays among those chosen for Toggle and Span, by the
    /// UUIDs in `stored`; empty means every display. With none of them
    /// connected, it's the main display, as for a single display that's
    /// unplugged.
    nonisolated static func chosenDisplays(
        stored: String, in ids: [CGDirectDisplayID], main: CGDirectDisplayID,
        identity: (CGDirectDisplayID) -> String
    ) -> Set<CGDirectDisplayID> {
        // Legacy installs stored bare integers (no dash). Skip those rather
        // than misread them as UUIDs; the next choice saves correctly.
        let uuids = Set(
            stored.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains("-") })
        guard !uuids.isEmpty else { return [] }
        let connected = ids.filter {
            let uuid = identity($0)
            return CalibrationKey.isReliable(uuid) && uuids.contains(uuid)
        }
        return connected.isEmpty ? [main] : Set(connected)
    }

    /// The external displays whose physical size matches a pen display's
    /// active area, within 10% on each axis, closest first. Matching on
    /// millimeters rather than pixels survives scaled modes and display-list
    /// reordering.
    static func penDisplayIDs(widthMM: Double, heightMM: Double) -> [CGDirectDisplayID] {
        let ids = activeDisplayIDs()
        func error(_ id: CGDirectDisplayID) -> Double {
            // Either way around, so a display rotated in System Settings still matches.
            let s = CGDisplayScreenSize(id)
            let upright = max(abs(s.width - widthMM) / widthMM, abs(s.height - heightMM) / heightMM)
            let rotated = max(abs(s.height - widthMM) / widthMM, abs(s.width - heightMM) / heightMM)
            return min(upright, rotated)
        }
        return ids
            .filter { CGDisplayIsBuiltin($0) == 0 && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
            .filter { error($0) < 0.1 }
            .sorted { error($0) < error($1) }
    }

    /// Which matching screen, closest first, is a pen display's own: the first
    /// no other unit of its model has. When they all are, its own is off or
    /// shared, so only the one it already has counts.
    nonisolated static func ownScreen(among uuids: [String], recorded: String, taken: Set<String>) -> Int? {
        uuids.firstIndex { !taken.contains($0) } ?? uuids.firstIndex(of: recorded)
    }

    /// Narrows a whole-display rect to the user-configured target sub-region
    /// (fractions of the display's bounds; default 0,0,1,1 = unchanged). Only
    /// called for a single specific display — "All Displays", "Toggle", and
    /// "Span" modes ignore the region fields, since a sub-rect of a
    /// multi-display union or a rotating toggle target has no well-defined
    /// meaning.
    static func applyDisplayRegion(_ bounds: CGRect, snapshot: InjectionSnapshot) -> CGRect {
        CGRect(
            x: bounds.minX + snapshot.displayRegionX * bounds.width,
            y: bounds.minY + snapshot.displayRegionY * bounds.height,
            width: snapshot.displayRegionWidth * bounds.width,
            height: snapshot.displayRegionHeight * bounds.height)
    }

    /// Returns the ordered list of display IDs selected in settings, filtered
    /// from `allIDs` (empty = all included). Used both as the toggle
    /// rotation order (Toggle mode) and the inclusion set to union (Span
    /// mode) — both modes share the same stored `toggleDisplayIDs`.
    private func toggleRotation(
        snapshot: InjectionSnapshot,
        allIDs: [CGDirectDisplayID]
    ) -> [CGDirectDisplayID] {
        let stored = snapshot.toggleDisplayIDs
        if stored.isEmpty { return allIDs }
        return allIDs.filter { stored.contains($0) }
    }

    /// Advances the toggle rotation to the next display in the sequence.
    /// No-op when fewer than two displays are in the rotation.
    /// Called from fireButtonAction (HIDThread) when a `.displayToggle` binding fires.
    mutating func cycleToggleDisplay(snapshot: InjectionSnapshot) {
        let ids = Self.activeDisplayIDs()
        let rotation = toggleRotation(snapshot: snapshot, allIDs: ids)
        guard rotation.count > 1 else { return }
        let index = snapshot.targetDisplayIndex, uuid = snapshot.targetDisplayUUID
        togglePlace = Self.nextTogglePlace(
            after: togglePlace ?? Self.toggleStart(in: rotation, uuid: uuid), in: rotation,
            mappedTo: index >= 0 ? Self.specificDisplay(index: index, uuid: uuid, in: ids) : nil)
        cachedDisplayIndex = Int.min  // force cache miss on next inject
        cachedCalibrationOrientation = -1
    }

    private static func toggleStart(in rotation: [CGDirectDisplayID], uuid: String) -> Int {
        guard CalibrationKey.isReliable(uuid) else { return 0 }
        return rotation.firstIndex { CalibrationKey.uuidString(for: $0) == uuid } ?? 0
    }

    /// The place a press moves to. From a single display (`mapped`), that's
    /// the one after it, or the first when it isn't in the rotation.
    nonisolated static func nextTogglePlace(
        after place: Int, in rotation: [CGDirectDisplayID], mappedTo mapped: CGDirectDisplayID?
    ) -> Int {
        let current = mapped.map { rotation.firstIndex(of: $0) ?? rotation.count - 1 } ?? place
        return (current + 1) % rotation.count
    }
}
