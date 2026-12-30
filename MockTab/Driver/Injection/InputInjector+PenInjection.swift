// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CoreGraphics
import os
@_spi(TabletKitInternals) import TabletKit

// The pen hot path: inject(), proximity-exit cleanup, and the Xencelabs
// barrel-button debounce. State lives on the main class body, HIDThread-confined.
extension InputInjector {

    // MARK: - Pen injection

    func inject(point: TabletPoint, settings: TabletSettings?) {
        ThreadContract.expectPenThread()
        let signpost = PipelineSignposts.begin("Inject")
        defer { PipelineSignposts.end("Inject", signpost); checkPenMirrors() }
        rearmWatchdog()
        lastPenInjectCallAt = ProcessInfo.processInfo.systemUptime
        TouchPipelineProbe.note { $0.framesPenDelivered += 1 }
        if !point.inProximity { toolIsNamed = false }
        let sample = PenState.Sample(
            inRange: point.inProximity, weak: point.weakSignal, eraser: point.eraser,
            rawPressure: point.pressure, tilt: Swift.max(abs(point.tiltX), abs(point.tiltY)),
            x: point.x, y: point.y, time: lastPenInjectCallAt)
        if ignoresFlatEraser(sample) { return }
        let steadyStream = point.weakSignal
            && pen.noteWeakStream(sample, maxStep: EdgeOfRange.senseBandMaxStep)
            && ToolCatalog.spec(forToolCode: pen.toolCode)?.hasEraserVariant == false
        let admission = pen.admit(sample, steadyStream: steadyStream)
        if admission == .outOfRange { return }
        armWeakSignalExit(point.inProximity && point.weakSignal)
        // Seeded before any report arrives; the guard is a backstop.
        guard let snap = injectionSnapshot else { return }
        if admission == .leaveWeakOnly {
            if deferLift() { return }
            FlightRecorder.shared.note(String(format: "pen leaves range: weak signal only for %.1f s (0x%04X)", PenState.weakSignalLimit, deviceProductID))
            commitProximityExit(snap: snap)
            return
        }
        if awaitsPen(point, snap: snap) { return }
        // A report that repeats a mouse's buttons starts the lifted mouse's
        // hold. Nothing else in it is news: after the hold, a button it names
        // is long released, and must not press again.
        if pen.toolIsMouse, point.weakSignalHeld {
            _ = deferLift()
            return
        }
        if liftTimer != nil, point.inProximity { resumeLift(point, snap: snap) }
        let tool = snap.activeTool
        var point = point
        if snap.activeTool.invertRotation && point.rotation != 0.0 {
            point.rotation = (360.0 - point.rotation).truncatingRemainder(dividingBy: 360.0)
        }
        if point.inProximity {
            positionDeadBand.width = penDeadBandWidth(snap: snap)
            (point.x, point.y) = positionDeadBand.apply(
                x: point.x, y: point.y, maxX: point.maxX, maxY: point.maxY)
        } else {
            positionDeadBand.reset()
        }
        guard let rawPoint = resolveRawPoint(point, snap: snap) else { return }
        let rawPressure = InputInjector.curvedPressure(
            point.normalizedPressure, lut: tool.pressureLUT)
        // Over USB the KC-100's left button arrives separately via
        // injectMouseButtons(), so don't fire it again.
        let rawTipDown =
            pen.toolIsMouse
            ? (!usbMouseLeftHeld && point.penButton1 && mouseClicksAsTip(snap))
            : rawPressure > InputInjector.tipPressureThreshold

        // ── Smoothing dt (real elapsed time since the previous pen frame) ──────
        let smoothingNow = ProcessInfo.processInfo.systemUptime
        let smoothingDt = lastSmoothingFrameTime > 0 ? smoothingNow - lastSmoothingFrameTime : 0
        lastSmoothingFrameTime = smoothingNow

        // ── Pressure smoothing (contact only) ──────────────────────────────────
        // Damps noise near the activation threshold (splotchy light strokes).
        // Contact detection above uses raw pressure, so latency is unchanged.
        let pressure: Double
        if rawTipDown {
            pressure = pressureSmoother.applySmoothing(
                rawPressure: rawPressure, strokeStarting: !pen.lastTipDown, dt: smoothingDt)
        } else {
            pressure = rawPressure
            pressureSmoother.reset()
        }

        if deferXencelabsProximityExit(point: point, snap: snap) { return }
        if !point.inProximity, deferLift() { return }

        let enteringProximity = applyProximityChanges(
            point: point, sample: sample, rawPoint: rawPoint, rawTipDown: rawTipDown, snap: snap, tool: tool)

        guard point.inProximity else { return }

        // ── Position smoothing (every report) ─────────────────────────────────
        let screenPoint = smoother.applySmoothing(
            rawPoint: rawPoint, enteringProximity: enteringProximity, dt: smoothingDt)

        // ── Scroll Drag: convert this frame's motion to a scroll delta ──────
        // Runs before the movement code, which skips cursor motion while
        // panning. dt must be real seconds: the damping is tuned in them.
        let panNow = ProcessInfo.processInfo.systemUptime
        let panDt = lastPanScrollFrameTime > 0 ? panNow - lastPanScrollFrameTime : 0
        lastPanScrollFrameTime = panNow
        if panScroll.isActive {
            FlightRecorder.shared.mark(.panHeld)
            if panScroll.awaitsFirstScroll {
                panScroll.adopt(reverse: tool.panScrollReverse, speed: tool.panScrollSpeed)
                panScrollCoasts = tool.panScrollMomentum
            }
            postPanScroll(panScroll.process(screen: screenPoint, dt: panDt))
        }
        // Computed once per report for every post below.
        let pose = resolveEffectivePose(point: point, snapshot: snap)
        shimLastPoint = point
        shimLastScreen = screenPoint

        // ── Jitter tracking (hover only, every report) ─────────────────────────
        if !rawTipDown {
            smoother.observeHoverRaw(rawPoint)
        } else {
            smoother.endHover()
        }

        // Holds a release briefly to absorb chatter. No-op at Steadiness 0.
        let tipDown = resolveDebouncedTipDown(rawTipDown: rawTipDown, tool: tool)

        postTipOrMovement(
            tipDown: tipDown, at: screenPoint, pressure: pressure, point: point, pose: pose,
            snap: snap, settings: settings, tool: tool)
        pen.setTip(down: tipDown)
        if !tipDown { syncBarrelEraser(at: screenPoint) }
        if !tipDown, pen.proximityOwedToFrontApp { reannounceProximity() }

        dispatchPenButtons(point: point, at: screenPoint, snap: snap, settings: settings, tool: tool)

        postMouseWheel(point: point, at: screenPoint)
    }

    /// Maps the pen to the screen, or returns nil (after clearing the
    /// relative anchor) when the active area is degenerate.
    private func resolveRawPoint(_ point: TabletPoint, snap: InjectionSnapshot) -> CGPoint? {
        let rawPoint: CGPoint
        let isMouse = pen.toolIsMouse
        if isMouse ? snap.activeTool.mouseRelativeMovement : snap.activeTool.relativeCursorMovement {
            if point.inProximity {
                let cursor = currentCursorPosition()
                adoptPointerMovedElsewhere(cursor)
                rawPoint = displayMapper.resolveRelativePoint(
                    point, snapshot: snap, currentCursorPosition: cursor,
                    deviceProductID: deviceProductID,
                    lifted: isMouse && isMouseLifted(point, snap: snap),
                    mouseSpeed: isMouse ? snap.activeTool.mouseSpeed : nil)
            } else {
                // An out-of-range report's position is unreliable and would
                // corrupt the relative anchor into a jump. Keep the cursor put.
                rawPoint = currentCursorPosition()
            }
        } else if let absPoint = displayMapper.mapToScreen(
            point, snapshot: snap, deviceProductID: deviceProductID)
        {
            // Points past the active area clamp to its edge. `nil` only means
            // a degenerate area, not "pen out of range".
            rawPoint = displayMapper.pinNearEdges(absPoint, snapshot: snap)
        } else {
            displayMapper.clearRelativeAnchor()
            return nil
        }
        return rawPoint
    }

    /// Relative mode starts over from `cursor` when another device moved the
    /// pointer while the pen rested. Posts nothing, so a resting pen doesn't
    /// tug at a pointer still on the move.
    private func adoptPointerMovedElsewhere(_ cursor: CGPoint) {
        guard lastProximity, !anyButtonHeld, hoverDragButton == nil, !panScroll.isActive,
            DisplayMapper.pointerMovedElsewhere(
                cursor, lastSent: lastDeltaOrigin,
                sinceSent: ProcessInfo.processInfo.systemUptime - lastDeltaOriginAt)
        else { return }
        displayMapper.clearRelativeAnchor()
        lastDeltaOrigin = cursor
        lastPostedPoint = cursor
        // The smoother then takes the new point as is instead of gliding there.
        lastSmoothingFrameTime = 0
    }

    var anyButtonHeld: Bool {
        pen.lastTipDown || pen.anyButtonDown
            || usbMouseLeftHeld || lastUSBMouseMask != 0
    }

    /// Xencelabs pens drop out of range for single reports. Returns true when
    /// this report's exit was deferred and `inject` should stop here.
    private func deferXencelabsProximityExit(point: TabletPoint, snap: InjectionSnapshot) -> Bool {
        // ── Xencelabs proximity-dropout debounce ────────────────────────────────
        // A lone out-of-range report defers the exit; a report back in range
        // before the timer fires cancels it. See proximityExitDebounceTimer.
        if deviceVendorID == 0x28BD {
            if point.inProximity {
                if let timer = proximityExitDebounceTimer {
                    CFRunLoopTimerInvalidate(timer)
                    proximityExitDebounceTimer = nil
                    // Away longer than a dropout, as after a lift.
                    if ProcessInfo.processInfo.systemUptime - liftedAt > proximityExitDebounceInterval { noteLiftedSlots() }
                }
            } else if lastProximity && proximityExitDebounceTimer == nil {
                liftedAt = ProcessInfo.processInfo.systemUptime
                // A held button gets the long safety-net delay instead.
                let delay = anyButtonHeld
                    ? proximityExitHeldButtonSafetyInterval : proximityExitDebounceInterval
                if anyButtonHeld {
                    // Cancel any pending barrel-button release so it can't fire
                    // during this longer wait; the exit alone decides now.
                    button1UpDebounceTimer.map { CFRunLoopTimerInvalidate($0) }
                    button1UpDebounceTimer = nil
                    button2UpDebounceTimer.map { CFRunLoopTimerInvalidate($0) }
                    button2UpDebounceTimer = nil
                    button3UpDebounceTimer.map { CFRunLoopTimerInvalidate($0) }
                    button3UpDebounceTimer = nil
                }
                let timer = CFRunLoopTimerCreateWithHandler(
                    kCFAllocatorDefault,
                    CFAbsoluteTimeGetCurrent() + delay,
                    0, 0, 0
                ) { [weak self] _ in
                    guard let self else { return }
                    self.proximityExitDebounceTimer = nil
                    FlightRecorder.shared.note("pen leaves range after the Xencelabs debounce")
                    self.commitProximityExit(snap: snap)
                }
                CFRunLoopAddTimer(HIDThread.shared.runLoop, timer, .commonModes)
                proximityExitDebounceTimer = timer
                return true
            }
        }
        return false
    }

    /// A mouse lifted mid-drag keeps its buttons for `liftHoldInterval`, and
    /// so does a pen holding a menu open with Right Click. Returns true when
    /// this report's exit was deferred and `inject` should stop here. A
    /// tablet that no longer drives the cursor holds nothing.
    private func deferLift() -> Bool {
        if liftTimer != nil {
            if !isActive { endLift() }
            return true
        }
        guard isActive else { return false }
        guard lastProximity, pen.toolIsMouse ? anyButtonHeld : penHoldsMenu else { return false }
        FlightRecorder.shared.note("\(pen.toolIsMouse ? "mouse" : "pen") leaves range with a button held; its release waits")
        // It comes down somewhere else, and other devices may move the
        // pointer meanwhile, as at an exit.
        displayMapper.clearRelativeAnchor()
        lastDeltaOrigin = nil
        if panScroll.isActive { panScroll.suspend() }
        liftedAt = ProcessInfo.processInfo.systemUptime
        liftTimer = oneShotTimer(after: liftHoldInterval) { [weak self] in self?.endLift() }
        return true
    }

    /// A pen's side buttons hold Right Click and nothing else is down.
    private var holdsOnlyRightClick: Bool {
        let held = PenState.Slot.allCases.filter { pen.isDown($0) }
        return !pen.toolIsMouse && !pen.lastTipDown && !held.isEmpty && pen.contactDeferredButtons == 0
            && held.allSatisfy { barrelPressBindings[$0.bit]?.kind == .rightClick }
    }

    /// A Right Click let go at `point` now is quick and still, so its menu
    /// stays open by itself. Releases closed the menu from between 0.5 and
    /// 0.6 s, and chose an item between 4 and 14 points away.
    private func menuOutlastsRelease(at point: CGPoint) -> Bool {
        let (time, press) = rightClickPress
        return ProcessInfo.processInfo.systemUptime - time < 0.55
            && hypot(point.x - press.x, point.y - press.y) <= 5
    }

    /// Only Right Click is held, and letting go would close its menu or
    /// choose the item under the pointer. Keys and other actions still end
    /// as the pen leaves, and Xencelabs pens have
    /// `deferXencelabsProximityExit`.
    private var penHoldsMenu: Bool {
        deviceVendorID != 0x28BD && holdsOnlyRightClick && !menuOutlastsRelease(at: lastPostedPoint)
    }

    /// Where Right Click lets go after its pen left, unless something else
    /// has moved the pointer.
    private var menuReleasePoint: CGPoint {
        let cursor = currentCursorPosition()
        let moved = hypot(cursor.x - lastPostedPoint.x, cursor.y - lastPostedPoint.y) >= 2
        return moved ? cursor : menuClosingPoint
    }

    /// A release here closes a menu without choosing: where the button was
    /// pressed, or beside the menu when that was on an item of one already
    /// open. Asks the window server, so only for a release after a lift.
    private var menuClosingPoint: CGPoint {
        let press = rightClickPress.location
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let menus = windows.compactMap { window -> CGRect? in
            guard window[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)),
                let bounds = window[kCGWindowBounds as String] as? NSDictionary
            else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
        guard let menu = menus.first(where: { $0.contains(press) }) else { return press }
        let beside = [
            CGPoint(x: menu.minX - 4, y: press.y), CGPoint(x: menu.maxX + 4, y: press.y),
            CGPoint(x: press.x, y: menu.minY - 4), CGPoint(x: press.x, y: menu.maxY + 4),
        ]
        return beside.first { point in
            var displays: UInt32 = 0
            CGGetDisplaysWithPoint(point, 0, nil, &displays)
            return displays > 0 && !menus.contains { $0.contains(point) }
        } ?? press
    }

    /// The buttons a pen held as it left, until it reports them again.
    private func noteLiftedSlots() {
        liftedSlots = PenState.Slot.allCases.reduce(0) { pen.isDown($1) ? $0 | $1.bit : $0 }
    }

    /// The mouse is back and reports its buttons again. The ones let go
    /// meanwhile release where the pointer is, before it moves, with no wait.
    private func resumeLift(_ point: TabletPoint, snap: InjectionSnapshot) {
        cancelTimer(&liftTimer)
        guard pen.toolIsMouse else {
            // The first reports back can lack the button that's still held.
            noteLiftedSlots()
            lastSmoothingFrameTime = 0  // no glide from where the pen left
            return
        }
        lastPostedPoint = currentCursorPosition()
        pendingButtonUpBackdate = ProcessInfo.processInfo.systemUptime - liftedAt
        defer { pendingButtonUpBackdate = 0 }
        if pen.lastTipDown, !point.penButton1 {
            cancelTimer(&tipUpDebounceTimer)
            commitDebouncedTipUp(snap: snap)
            // Tip-up Assist would hold it until the pointer has moved.
            flushPendingMouseUp()
        }
        for (slot, down) in [
            (PenState.Slot.one, point.penButton1), (.two, point.penButton2), (.three, point.mouseMiddleButton),
            (.four, point.penButton4), (.five, point.penButton5),
        ] where pen.isDown(slot) && !down {
            barrelButtonTimer(slot).map { CFRunLoopTimerInvalidate($0) }
            setBarrelButtonTimer(slot, nil)
            pen.setButton(slot, false)
            dispatchBarrelButton(
                slot, binding(slot, snap), down: false, at: lastPostedPoint, snap: snap, settings: nil)
        }
    }

    /// Runs the exit a lifted mouse's held button put off, where the pointer
    /// is now.
    private func endLift() {
        guard liftTimer != nil, let snap = injectionSnapshot else { return }
        cancelTimer(&liftTimer)
        FlightRecorder.shared.note("\(pen.toolIsMouse ? "mouse" : "pen") leaves range after its hold")
        pendingButtonUpBackdate = ProcessInfo.processInfo.systemUptime - liftedAt
        defer { pendingButtonUpBackdate = 0 }
        commitProximityExit(snap: snap, at: pen.toolIsMouse ? currentCursorPosition() : nil)
    }

    /// A release still waiting at the lift was the last thing held.
    func endLiftIfReleased() {
        if liftTimer != nil, !anyButtonHeld { endLift() }
    }

    func cancelTimer(_ timer: inout CFRunLoopTimer?) {
        timer.map { CFRunLoopTimerInvalidate($0) }
        timer = nil
    }

    func oneShotTimer(after delay: TimeInterval, _ body: @escaping () -> Void) -> CFRunLoopTimer? {
        let timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + delay, 0, 0, 0
        ) { _ in body() }
        CFRunLoopAddTimer(HIDThread.shared.runLoop, timer, .commonModes)
        return timer
    }

    /// Proximity enter and exit, the touch-arbitration gate, and the eraser
    /// flip. Returns whether this report brings the pen into range.
    private func applyProximityChanges(
        point: TabletPoint, sample: PenState.Sample, rawPoint: CGPoint, rawTipDown: Bool,
        snap: InjectionSnapshot, tool: InjectionSnapshot.Tool
    ) -> Bool {
        let change = pen.applyRange(
            sample, rawTipDown: rawTipDown, now: ProcessInfo.processInfo.systemUptime)
        switch change {
        case .none:
            break
        case .enter(let eraser):
            FlightRecorder.shared.penEntering()
            // Hover distance as the tablet reports it: where in its range the
            // pen was first noticed.
            FlightRecorder.shared.note(String(
                format: "pen enters range (0x%04X): %@ (0x%04X), hover %d", deviceProductID,
                ToolCatalog.name(forToolCode: pen.toolCode), pen.toolCode, point.hoverDistance))
            postProximityEvent(entering: true, at: rawPoint, eraser: eraser)
            TouchPipelineProbe.note { $0.penProximityEnters += 1 }
            activeToolIsEraser = eraser
            smoother.smoothingStrength = tool.smoothingStrength
            pressureSmoother.smoothingStrength = tool.pressureSmoothingStrength
            lastProximity = true
        case .leave:
            FlightRecorder.shared.note(String(format: "pen leaves range by report (0x%04X)", deviceProductID))
            commitProximityExit(snap: snap)
        case .flipEnd(let toEraser):
            // Re-announce proximity so apps pick up the new pointer type.
            postProximityEvent(entering: false, at: rawPoint, eraser: !toEraser)
            activeToolIsEraser = toEraser
            postProximityEvent(entering: true, at: rawPoint, eraser: toEraser)
        }
        if case .enter = change { return true }
        return false
    }

    /// Tip press and release, then cursor movement: Scroll Drag bookkeeping or
    /// the delta-gated hover and drag posts.
    private func postTipOrMovement(
        tipDown: Bool, at screenPoint: CGPoint, pressure: Double, point: TabletPoint,
        pose: (tiltX: Double, tiltY: Double, rotation: Double), snap: InjectionSnapshot,
        settings: TabletSettings?, tool: InjectionSnapshot.Tool
    ) {
        // ── Tip press transitions (always immediate) ───────────────────────────
        if tipDown != pen.lastTipDown {
            if !pen.toolIsMouse && activeAppNeedsTabletPointerEvents {
                postTabletPointerEvent(
                    at: screenPoint, pressure: pressure, point: point, pose: pose)
            }
            let tipAction: ButtonBinding =
                pen.toolIsMouse ? .leftClick : activeToolIsEraser ? tool.eraserBinding : tool.tipBinding
            let tipKind = tipAction.kind
            if tipDown {
                flushPendingMouseUp()
                touchdownHeld = false
                touchdownWithheld.removeAll(keepingCapacity: true)
                // Require Contact: contact performs a held button's action in
                // place of the tip's click.
                let fired = fireContactDeferredButtons(at: screenPoint, snap: snap, settings: settings)
                let binding: PenState.TipBinding =
                    tipKind == .clickLock ? .clickLock : tipKind == .none ? .none : .click
                switch pen.tipContact(
                    binding, firedContactAction: fired, panning: panScroll.isActive, clickLocked: clickLocked)
                {
                case .swallowForContactAction:
                    noteTipForCapture(down: true, kind: tipKind, skipped: "side button acts instead")
                case .swallowForPanView:
                    noteTipForCapture(down: true, kind: tipKind, skipped: "Pan View")
                case .endClickLock:
                    releaseClickLock(at: screenPoint, snapshot: snap)
                    noteTipForCapture(down: true, kind: tipKind, skipped: "ends Click Lock")
                case .swallowWhileClickLocked:
                    noteTipForCapture(down: true, kind: tipKind, skipped: "Click Lock holds")
                case .swallowNoClick:
                    noteTipForCapture(down: true, kind: tipKind, skipped: "no click")
                case .press(let startsClickLock):
                    noteTipForCapture(down: true, kind: tipKind)
                    // `releaseTip` keeps the button held on lift.
                    if startsClickLock { clickLocked = true }
                    activeButton = tipAction.mouseButton ?? .left
                    let (clickPt, count) = resolveClick(screenPoint, pen: point, snapshot: snap)
                    tipDownOrigin = clickPt
                    armTouchdownGuard(snap: snap)
                    postMouseDown(
                        button: activeButton, at: clickPt,
                        pressure: pressure, clickCount: count,
                        point: point,
                        snapshot: snap)
                }
            } else {
                noteTipForCapture(down: false, kind: tipKind)
                releaseContactFiredButtons(at: screenPoint, snap: snap, settings: settings)
                // Releases only what the press posted, whether or not a pan
                // started or ended since. A held tap releases where it
                // touched down, so it stays a clean click.
                releaseTip(
                    at: touchdownHeld ? tipDownOrigin : screenPoint, pressure: pressure,
                    point: point, snap: snap)
            }
            lastPostedPoint = screenPoint
            lastPostedPressure = pressure
            lastPostedRotation = pose.rotation
            hasPostedPoint = true

        } else if panScroll.isActive {
            // ── Scroll Drag: ungated movement ──────────────────────────────
            // Scrolling skips the delta gate. Only bookkeeping happens here.
            if hasPostedPoint {
                let delta = hypot(
                    screenPoint.x - lastPostedPoint.x,
                    screenPoint.y - lastPostedPoint.y)
                smoother.recordMoveDelta(delta)
            }
            lastPostedPoint = screenPoint
            lastPostedPressure = pressure
            lastPostedRotation = pose.rotation
            hasPostedPoint = true

        } else {
            postContinuousMovement(
                tipDown: tipDown, at: screenPoint, pressure: pressure, point: point, pose: pose,
                snap: snap)
        }
    }

    /// Hover and drag motion, posted when position, pressure, or twist moved
    /// past their thresholds.
    private func postContinuousMovement(
        tipDown: Bool, at screenPoint: CGPoint, pressure: Double, point: TabletPoint,
        pose: (tiltX: Double, tiltY: Double, rotation: Double), snap: InjectionSnapshot
    ) {
        // ── Continuous movement: delta gate ────────────────────────────────
        // Pressure and twist count as movement, so a still pen still
        // updates apps (airbrush buildup; Rebelle and Krita orient the
        // brush while hovering).
        let rotated =
            rotationDelta(pose.rotation, lastPostedRotation) > Self.rotationEpsilon

        let moved =
            !hasPostedPoint
            || (screenPoint.x - lastPostedPoint.x).magnitude > Self.positionEpsilon
            || (screenPoint.y - lastPostedPoint.y).magnitude > Self.positionEpsilon
            || rotated
            || (tipDown
                && (pressure - lastPostedPressure).magnitude > Self.pressureEpsilon)

        // A KC-100's USB left button already posted its own mouseDown.
        let dragging = (tipDown && !pen.tipClickSwallowed) || (pen.toolIsMouse && usbMouseLeftHeld)

        // Backlogged hover reports are dropped from both post streams.
        // Never while dragging: stroke data stays intact.
        let isStale = !dragging && isStaleHoverMove()

        if moved {
            // Track velocity for tip-up assist.
            if hasPostedPoint {
                let delta = hypot(
                    screenPoint.x - lastPostedPoint.x,
                    screenPoint.y - lastPostedPoint.y)
                smoother.recordMoveDelta(delta)
            }
            if !pen.toolIsMouse && activeAppNeedsTabletPointerEvents && !isStale {
                postTabletPointerEvent(
                    at: screenPoint, pressure: pressure, point: point, pose: pose)
            }
            if dragging {
                updateTouchdownGuard(at: screenPoint)
                if touchdownHeld, touchdownWithheld.count >= Self.touchdownWithheldCapacity {
                    touchdownHeld = false
                    noteTouchdownGuardForCapture("lets go with no room to hold more")
                }
                if touchdownHeld {
                    // Tap or stroke isn't known yet, so the sample waits.
                    FlightRecorder.shared.mark(.guardHeld)
                    withholdForTouchdown(screenPoint, pressure: pressure, point: point, pose: pose)
                } else {
                    replayWithheld(snap: snap)
                    postMouseDrag(
                        button: activeButton, at: screenPoint, pressure: pressure, point: point,
                        pose: pose)
                }
            } else if panScroll.isActive {
                // Panning: motion became scrolling above; the cursor stays put.
            } else if let dragBtn = hoverDragButton {
                // A button binding (or Click Lock) holds a mouse button while
                // hovering; send drags, as SketchUp expects.
                postMouseDrag(
                    button: dragBtn, at: screenPoint, pressure: 0, point: point,
                    pose: pose)
            } else if isStale {
                // Backlog: skip the post, so the cursor jumps once when live
                // data resumes instead of replaying history. Logged because it
                // freezes the cursor with nothing else to show for it.
                FlightRecorder.shared.mark(.staleSkipped)
                if staleHoverSuppressCount == 0 { FlightRecorder.shared.note("hover moves start being skipped as backlog") }
                staleHoverSuppressCount += 1
                let now = ProcessInfo.processInfo.systemUptime
                if now - lastStaleHoverLogAt > 1.0 {
                    injectLog.info(
                        "hover move suppressed as stale backlog (\(self.staleHoverSuppressCount) in a row)"
                    )
                    lastStaleHoverLogAt = now
                }
            } else {
                if staleHoverSuppressCount > 0 {
                    FlightRecorder.shared.note("hover moves resume after \(staleHoverSuppressCount) skipped")
                    injectLog.info(
                        "hover resumed after \(self.staleHoverSuppressCount) suppressed stale report(s)"
                    )
                    staleHoverSuppressCount = 0
                }
                postMouseMoved(
                    at: screenPoint, point: point, pose: pose)
            }
            if dragging && touchdownHeld {
                // Deferred and debounced releases post here, so they land on
                // the touchdown point too.
                lastPostedPoint = tipDownOrigin
            } else {
                lastPostedPoint = screenPoint
                lastPostedPressure = pressure
            }
            lastPostedRotation = pose.rotation
            hasPostedPoint = true
        }
    }

    // MARK: - Touchdown guard

    /// Starts holding a contact's drags while Drag Threshold is on. Mice click
    /// with a button, so the guard leaves them alone.
    private func armTouchdownGuard(snap: InjectionSnapshot) {
        guard !pen.toolIsMouse, snap.activeTool.dragThreshold > 0 else { return }
        touchdownHeld = true
        touchdownTime = ProcessInfo.processInfo.systemUptime
        touchdownMaxTravel = 0
        touchdownRadius = TouchdownGuard.radius(
            setting: snap.activeTool.dragThreshold,
            screenPointsPerMM: displayMapper.screenPointsPerMM(deviceProductID: deviceProductID))
    }

    /// Lets the drags go once the pen travels past the guard's radius or the
    /// hold time runs out.
    private func updateTouchdownGuard(at screenPoint: CGPoint) {
        guard touchdownHeld else { return }
        let travel = Double(hypot(screenPoint.x - tipDownOrigin.x, screenPoint.y - tipDownOrigin.y))
        touchdownMaxTravel = Swift.max(touchdownMaxTravel, travel)
        let elapsed = ProcessInfo.processInfo.systemUptime - touchdownTime
        guard !TouchdownGuard(radius: touchdownRadius).holds(elapsed: elapsed, travel: travel)
        else { return }
        touchdownHeld = false
        noteTouchdownGuardForCapture(
            "lets go after \(Int(elapsed * 1000)) ms, \(Self.ptText(travel)) of \(Self.ptText(touchdownRadius)) pt")
    }

    private static func ptText(_ pt: Double) -> String { String(format: "%.1f", pt) }

    private func noteTouchdownGuardForCapture(_ what: @autoclosure () -> String) {
        guard HIDCapture.shared.isCapturing else { return }
        HIDCapture.shared.recordNote(tag: "MockTab", "touchdown guard \(what())")
    }

    /// Keeps a sample the held contact doesn't post, with its report time.
    private func withholdForTouchdown(
        _ screenPoint: CGPoint, pressure: Double, point: TabletPoint,
        pose: (tiltX: Double, tiltY: Double, rotation: Double)
    ) {
        touchdownWithheld.append(WithheldPenSample(
            screen: screenPoint, pressure: pressure, point: point, pose: pose,
            timestampNs: Self.currentReportTimestampNs))
    }

    /// A stroke: posts each withheld sample where and when it happened,
    /// oldest first, so the stroke keeps the start the guard held back.
    /// Report times keep brush engines' speeds right and never run backward,
    /// since nothing posted after the press.
    private func replayWithheld(snap: InjectionSnapshot) {
        guard !touchdownWithheld.isEmpty else { return }
        let reportTime = Self.currentReportTimestampNs
        for sample in touchdownWithheld {
            Self.currentReportTimestampNs = sample.timestampNs
            postMouseDrag(
                button: activeButton, at: sample.screen, pressure: sample.pressure,
                point: sample.point, pose: sample.pose)
            lastPostedPoint = sample.screen
            lastPostedPressure = sample.pressure
        }
        Self.currentReportTimestampNs = reportTime
        noteTouchdownGuardForCapture("replays \(touchdownWithheld.count) samples")
        touchdownWithheld.removeAll(keepingCapacity: true)
    }

    /// A tap: posts the withheld pressure at the touchdown point, at each
    /// sample's report time. The pointer stays put, and a dab still gets its
    /// pressure.
    private func postWithheldAtTouchdown(snap: InjectionSnapshot) {
        guard !touchdownWithheld.isEmpty else { return }
        let reportTime = Self.currentReportTimestampNs
        for sample in touchdownWithheld
        where (sample.pressure - lastPostedPressure).magnitude > Self.pressureEpsilon {
            Self.currentReportTimestampNs = sample.timestampNs
            postMouseDrag(
                button: activeButton, at: tipDownOrigin, pressure: sample.pressure,
                point: sample.point, pose: sample.pose)
            lastPostedPressure = sample.pressure
        }
        Self.currentReportTimestampNs = reportTime
        touchdownWithheld.removeAll(keepingCapacity: true)
    }

    /// Barrel-button changes, through the Xencelabs debounce or directly.
    private func dispatchPenButtons(
        point: TabletPoint, at screenPoint: CGPoint, snap: InjectionSnapshot,
        settings: TabletSettings?, tool: InjectionSnapshot.Tool
    ) {
        // ── Pen button transitions (presses always immediate) ───────────────────
        let btn1 = tool.penButton1Binding
        let btn2 = tool.penButton2Binding
        let btn3 = tool.penButton3Binding
        let down3 = point.penButton3 || (pen.toolIsMouse && point.mouseMiddleButton)

        if deviceVendorID == 0x28BD {
            handleDebouncedBarrelButton(
                slot: .one, down: point.penButton1, binding: btn1,
                at: screenPoint, snap: snap, settings: settings)
            // The 3-button pen's lower button, with the same debounce.
            handleDebouncedBarrelButton(
                slot: .three, down: down3, binding: btn3,
                at: screenPoint, snap: snap, settings: settings)
            handleDebouncedBarrelButton(
                slot: .two, down: point.penButton2, binding: btn2,
                at: screenPoint, snap: snap, settings: settings)
        } else {
            let down1 = point.penButton1 && !(pen.toolIsMouse && mouseClicksAsTip(snap))
            dispatchMouseOrPenButton(.one, down: down1, binding: btn1, at: screenPoint,
                                     snap: snap, settings: settings)
            dispatchMouseOrPenButton(.two, down: point.penButton2, binding: btn2, at: screenPoint,
                                     snap: snap, settings: settings)
            dispatchMouseOrPenButton(.three, down: down3, binding: btn3, at: screenPoint,
                                     snap: snap, settings: settings)
            // A pen has neither, but one that follows a mouse releases them.
            dispatchMouseOrPenButton(.four, down: point.penButton4, binding: tool.penButton4Binding, at: screenPoint,
                                     snap: snap, settings: settings)
            dispatchMouseOrPenButton(.five, down: point.penButton5, binding: tool.penButton5Binding, at: screenPoint,
                                     snap: snap, settings: settings)
        }
    }

    /// A mouse's button 1 set to Left Click presses as the tip, so it drags
    /// as a stroke does; any other action fires as its other buttons' do. A
    /// button already held finishes the way it pressed, and one pressed
    /// before the mouse's settings arrive clicks.
    private func mouseClicksAsTip(_ snap: InjectionSnapshot) -> Bool {
        pen.lastTipDown || (!pen.isDown(.one) && (toolSettingsPending || binding(.one, snap).kind == .leftClick))
    }

    /// A mouse's button releases are debounced; a pen's go out at once,
    /// except one held through a lift.
    private func dispatchMouseOrPenButton(
        _ slot: PenState.Slot, down: Bool, binding: ButtonBinding, at screenPoint: CGPoint,
        snap: InjectionSnapshot, settings: TabletSettings?
    ) {
        // A release already waiting is still debounced, so a press ends it.
        if pen.toolIsMouse || liftedSlots & slot.bit != 0 || barrelButtonTimer(slot) != nil {
            handleDebouncedBarrelButton(
                slot: slot, down: down, binding: binding, at: screenPoint, snap: snap, settings: settings)
        } else if pen.updateBarrel(slot, down: down) {
            noteButtonForCapture(slot.number, down: down, binding: binding)
            dispatchBarrelButton(slot, binding, down: down, at: screenPoint, snap: snap, settings: settings)
        }
    }

    private func postMouseWheel(point: TabletPoint, at screenPoint: CGPoint) {
        guard point.mouseWheelDelta != 0 else { return }
        // macOS turns only real mice's wheels to its scroll direction.
        let steps = Self.naturalScrollingEnabled ? -point.mouseWheelDelta : point.mouseWheelDelta
        postScrollWheelEvent(delta: steps, at: screenPoint, speed: Self.mouseWheelSpeed)
    }

    /// Names the action a pen-button change fired in the capture log, so a
    /// button that decodes but does nothing shows where it stopped.
    private func noteButtonForCapture(_ n: Int, down: Bool, binding: ButtonBinding) {
        guard HIDCapture.shared.isCapturing else { return }
        HIDCapture.shared.recordNote(
            tag: "MockTab",
            "pen button \(n) \(down ? "down" : "up") → \(binding.kind.rawValue), tool 0x\(String(format: "%04X", pen.toolCode))")
    }

    /// Names the tip's action in the capture log, and why a contact posted
    /// no click when it didn't.
    private func noteTipForCapture(down: Bool, kind: ButtonBinding.Kind, skipped: String? = nil) {
        guard HIDCapture.shared.isCapturing else { return }
        let end = activeToolIsEraser ? "eraser" : "pen tip"
        HIDCapture.shared.recordNote(
            tag: "MockTab",
            "\(end) \(down ? "down" : "up") → \(kind.rawValue)\(skipped.map { " (\($0))" } ?? ""), tool 0x\(String(format: "%04X", pen.toolCode))")
    }

    /// The current report is stale backlog (see `staleReportThresholdMs`), so
    /// its hover move is skipped outright. A throttled sample still visibly
    /// replayed old positions.
    private func isStaleHoverMove() -> Bool {
        guard InputInjector.currentReportTimestampNs != 0 else { return false }
        let nowNs = UInt64(Double(mach_absolute_time()) * LatencyProbe.timebaseFactor)
        guard nowNs > InputInjector.currentReportTimestampNs else { return false }
        let staleMs = Double(nowNs - InputInjector.currentReportTimestampNs) / 1_000_000.0
        return staleMs > Self.staleReportThresholdMs
    }

    /// Release every held USB mouse button, posting the ups so the
    /// system's buttons come up too. Called on proximity exit and tool change.
    /// The idle watchdog can't do this: a held button is normally legitimate.
    func releaseHeldPointerButtons(at location: CGPoint, snapshot: InjectionSnapshot) {
        // E.g. a KC-100 lifted mid-drag and not set down again.
        if lastUSBMouseMask != 0 {
            if usbMouseLeftHeld {
                postMouseUp(
                    button: .left, at: location,
                    snapshot: snapshot)
                usbMouseLeftHeld = false
            }
            if (lastUSBMouseMask & 0x02) != 0 {
                postMouseUp(
                    button: .right, at: location,
                    snapshot: snapshot)
            }
            // The rest release the action they pressed. Cleared first, so
            // the quiescence check sees them up.
            let held = lastUSBMouseMask
            lastUSBMouseMask = 0
            let tool = snapshot.activeTool
            for (bit, binding) in [
                (UInt8(0x04), tool.penButton3Binding), (0x08, tool.penButton4Binding), (0x10, tool.penButton5Binding),
            ] where held & bit != 0 {
                fireButtonAction(binding, down: false, at: location, snapshot: snapshot)
            }
        }
    }

    /// End Click Lock, posting the left button's up. No-op when not locked.
    func releaseClickLock(at location: CGPoint, snapshot: InjectionSnapshot) {
        guard clickLocked else { return }
        clickLocked = false
        hoverDragButton = nil
        pen.clickLockReleased()
        postMouseUp(button: .left, at: location, snapshot: snapshot)
    }

    /// Release a button held by a click binding or Click Lock, posting the up.
    /// Called on tool change and disconnect, not proximity exit: holding a
    /// button, lifting the pen, and carrying on is legitimate.
    func releaseBindingHeldButton(at location: CGPoint, snapshot: InjectionSnapshot) {
        clickLocked = false
        guard let held = hoverDragButton else { return }
        switch held {
        case .left:
            postMouseUp(
                button: .left, at: location,
                snapshot: snapshot)
        case .right:
            postMouseUp(button: .right, at: location, snapshot: snapshot)
        default:
            if let e = CGEvent(
                mouseEventSource: sessionSource, mouseType: .otherMouseUp,
                mouseCursorPosition: location, mouseButton: .center)
            {
                e.flags = currentEventFlags
                finalizeAndPost(e)
            }
        }
        hoverDragButton = nil
        injectLog.notice("released a binding-held pointer button")
    }

    /// The previous tool is off the tablet, so release what it held.
    private func releaseHeldStateForToolChange() {
        ThreadContract.expectPenThread()
        guard let snap = injectionSnapshot else { return }
        let loc = currentCursorPosition()
        releaseHeldPointerButtons(at: loc, snapshot: snap)
        // Before the binding release, so a contact-fired click posts one up.
        releaseContactFiredButtons(at: loc, snap: snap, settings: nil)
        releaseBindingHeldButton(at: loc, snapshot: snap)
        releaseTouchDrag(snapshot: snap)
        // End momentum tails explicitly: macOS 27 force-cancels a gesture
        // left open after input stops.
        if panMomentumTail.isRunning || touchMomentumTail.isRunning {
            TouchPipelineProbe.note { $0.momentumTailsStoppedOnToolChange += 1 }
        }
        panMomentumTail.stop()
        touchMomentumTail.stop()
    }

    /// The device disconnected: run the full proximity exit. Binding-held
    /// buttons go first, since the exit clears them without posting an up.
    func releaseHeldStateForDisconnect() {
        ThreadContract.expectPenThread()
        guard let snap = injectionSnapshot else { return }
        releaseBindingHeldButton(at: currentCursorPosition(), snapshot: snap)
        releaseAuxButtons(at: currentCursorPosition(), snapshot: snap)
        releaseRotaryControls()
        releaseTouch(snapshot: snap)
        if lastProximity { FlightRecorder.shared.note(String(format: "pen leaves range: tablet disconnected (0x%04X)", deviceProductID)) }
        commitProximityExit(snap: snap)
        // A new connection names its pen again.
        toolIsNamed = false
        // See releaseHeldStateForToolChange.
        if panMomentumTail.isRunning || touchMomentumTail.isRunning {
            TouchPipelineProbe.note { $0.momentumTailsStoppedOnDisconnect += 1 }
        }
        panMomentumTail.stop()
        touchMomentumTail.stop()
    }

    /// The app is quitting: release everything held and tell apps the pen
    /// left. Nothing runs afterward, so no timer or watchdog can finish the
    /// job, and anything left down stays down system-wide.
    func releaseHeldStateForQuit() {
        ThreadContract.expectPenThread()
        guard let snap = injectionSnapshot else { return }
        let loc = currentCursorPosition()
        releaseContactFiredButtons(at: loc, snap: snap, settings: nil)
        releaseHeldStateForDisconnect()
        // The exit suspended a pan to survive a blip; end it for good.
        if panScroll.isActive {
            cancelPanScrollSafetyNet()
            panScrollSafetyNetFired()
        }
        releaseSharedAuxModifiers()
    }

    /// Whether an arriving pen, only hovering, should wait for its settings;
    /// see `penWait`. A press never waits.
    private func awaitsPen(_ point: TabletPoint, snap: InjectionSnapshot) -> Bool {
        guard snap.pensDifferInMovement, point.inProximity, !lastProximity,
            toolSettingsPending || (namesPenLate && !toolIsNamed),
            point.pressure == 0, !point.penButton1, !point.penButton2, !point.penButton3, !point.mouseMiddleButton,
            !point.penButton4, !point.penButton5
        else {
            penWaitBegan = 0
            return false
        }
        // After a silence it's another approach, whose wait starts over.
        if penWaitBegan == 0 || lastPenInjectCallAt - penWaitLastReport > Self.weakSignalSilence {
            penWaitBegan = lastPenInjectCallAt
        }
        penWaitLastReport = lastPenInjectCallAt
        return lastPenInjectCallAt - penWaitBegan < Self.penWait
    }

    /// Main looked up the settings of the tool that entered.
    func takeToolSettings(_ tool: InjectionSnapshot.Tool, for identity: ToolIdentity) {
        ThreadContract.expectPenThread()
        guard !pen.isNewTool(code: identity.toolCode, serial: identity.serial) else { return }
        injectionSnapshot?.activeTool = tool
        toolSettingsPending = false
    }

    /// A tool came into range, or its identity arrived after it did. Set
    /// synchronously, since pen points inject inline on this thread, and
    /// `postProximityEvent` reads the tool code.
    func enterTool(_ identity: ToolIdentity) {
        ThreadContract.expectPenThread()
        // Another tool ends the drag of a mouse lifted off the tablet.
        if pen.isNewTool(code: identity.toolCode, serial: identity.serial) {
            endLift()
            toolSettingsPending = true
        }
        toolIsNamed = true
        // Before the new tool's first point, which can press a button.
        if pen.isAnotherPen(
            code: identity.toolCode, isArtPen: { ToolCatalog.toolType(forToolCode: $0) == .artPen })
        {
            releaseHeldStateForToolChange()
        }
        // Identity can arrive after the pen entered range: the PTK-x70 sends
        // none in its first frame, and the identity left over is the previous
        // pen's. Leave as the old tool, then re-enter as the new one.
        let reenter = lastProximity && pen.isNewTool(code: identity.toolCode, serial: identity.serial)
        if reenter {
            FlightRecorder.shared.note(String(
                format: "pen in range changed to %@ (0x%04X)",
                ToolCatalog.name(forToolCode: identity.toolCode), identity.toolCode))
            postProximityEvent(entering: false, at: shimLastScreen, eraser: activeToolIsEraser)
        }
        pen.setTool(code: identity.toolCode, serial: identity.serial, isMouse: identity.isMouse)
        activeToolIsEraser = identity.isEraser
        if reenter {
            postProximityEvent(entering: true, at: shimLastScreen, eraser: activeToolIsEraser)
        }
    }

    /// True for a hovering eraser end lying flat, which leaves range if it
    /// was in. Weak frames keep the decision as it stands.
    private func ignoresFlatEraser(_ sample: PenState.Sample) -> Bool {
        guard pen.isFlatEraser(sample, limit: Self.eraserFlatTilt) else { return false }
        if lastProximity, let snap = injectionSnapshot {
            FlightRecorder.shared.note(String(format: "pen leaves range: eraser end lying flat (0x%04X)", deviceProductID))
            commitProximityExit(snap: snap)
        }
        return true
    }

    /// Parks the weak-signal exit, and moves it out after a weak frame.
    private func armWeakSignalExit(_ weak: Bool) {
        guard weak else {
            if let timer = weakSignalExitTimer { CFRunLoopTimerSetNextFireDate(timer, .greatestFiniteMagnitude) }
            return
        }
        if weakSignalExitTimer == nil {
            // Repeating with an interval that never comes due, so a firing
            // leaves it valid for the next move.
            let timer = CFRunLoopTimerCreateWithHandler(nil, .greatestFiniteMagnitude, 1e9, 0, 0) { [weak self] timer in
                CFRunLoopTimerSetNextFireDate(timer, .greatestFiniteMagnitude)
                guard let self, self.lastProximity, let snap = self.injectionSnapshot else { return }
                if self.deferLift() { return }
                FlightRecorder.shared.note(String(format: "pen leaves range: weak signal, then no report (0x%04X)", self.deviceProductID))
                self.commitProximityExit(snap: snap)
            }
            CFRunLoopAddTimer(HIDThread.shared.runLoop, timer, .commonModes)
            weakSignalExitTimer = timer
        }
        if let timer = weakSignalExitTimer {
            CFRunLoopTimerSetNextFireDate(timer, CFAbsoluteTimeGetCurrent() + Self.weakSignalSilence)
        }
    }

    /// Proximity-exit cleanup: release the tip, held buttons, and modifiers,
    /// then reset per-proximity state. Xencelabs reaches this through
    /// `proximityExitDebounceTimer`. Releases post at `location`, or where
    /// the tool last was; a held Right Click's at `menuReleasePoint`.
    func commitProximityExit(snap: InjectionSnapshot, at location: CGPoint? = nil) {
        ThreadContract.expectPenThread()
        if let timer = weakSignalExitTimer { CFRunLoopTimerSetNextFireDate(timer, .greatestFiniteMagnitude) }
        cancelTimer(&liftTimer)
        let releasePoint = location ?? (holdsOnlyRightClick ? menuReleasePoint : nil)
        let exitPoint = releasePoint ?? smoother.smoothedPoint
        // Posted here, not by the caller, so every exit tells apps, including
        // the Xencelabs debounce, the stuck-proximity watchdog, and
        // disconnect. Exit reports carry no tool, so a leaving eraser takes
        // the identity it entered with.
        if lastProximity {
            postProximityEvent(
                entering: false, at: exitPoint, eraser: activeToolIsEraser)
        }
        activeToolIsEraser = false
        pen.beginExit()
        // The release below supersedes it.
        tipUpDebounceTimer.map { CFRunLoopTimerInvalidate($0) }
        tipUpDebounceTimer = nil
        // Lifting the pen away ends Click Lock.
        releaseClickLock(at: exitPoint, snapshot: snap)
        if pen.releaseTipForExit() == .release {
            // A held tap releases where it touched down, as on a lift. What
            // it withheld is discarded: the pen has already left.
            postMouseUp(
                button: activeButton, at: touchdownHeld ? tipDownOrigin : exitPoint,
                snapshot: snap)
        }
        touchdownHeld = false
        touchdownWithheld.removeAll(keepingCapacity: true)
        releaseHeldPointerButtons(at: exitPoint, snapshot: snap)
        // Safety valve for modifiers stranded by a lost release report.
        releaseAllSyntheticModifiers()
        releaseAllHeldKeyComboKeys()

        // Don't post flagsChanged for physical modifiers here: it would show a
        // held key as stuck in Keyboard Viewer. moveSafeEventFlags already
        // carries the physical state on the last move.

        // Aux buttons have their own reports and outlive pen proximity. Keep
        // their press bindings and modifier contributions until the real up.
        flushPendingMouseUp()
        // A click held by a pad key keeps dragging when the pen returns. Side
        // buttons clear theirs as they release below.
        if !auxButtons.hasHeldControls { hoverDragButton = nil }
        // Pan View survives the exit: its button owns the gesture. Suspend so
        // re-entry doesn't jump; the release (or the safety net) ends it.
        if panScroll.isActive {
            panScroll.suspend()
            panSuspendedAt = ProcessInfo.processInfo.systemUptime
            schedulePanScrollSafetyNet()
        }
        hasPostedPoint = false
        // Other devices may move the pointer meanwhile; see `stampMouseDelta`.
        lastDeltaOrigin = nil
        displayMapper.clearRelativeAnchor()
        // End momentum tails; see releaseHeldStateForToolChange.
        if panMomentumTail.isRunning || touchMomentumTail.isRunning {
            TouchPipelineProbe.note { $0.momentumTailsStoppedOnProximityExit += 1 }
        }
        panMomentumTail.stop()
        touchMomentumTail.stop()
        lastPostedPressure = -1.0
        lastPostedRotation = 0.0
        smoother.resetOnProximityExit()
        pressureSmoother.reset()

        pen.leaveRange(now: ProcessInfo.processInfo.systemUptime)
        // Counted here so every exit path is included, once.
        let left = lastProximity
        if left {
            TouchPipelineProbe.note { $0.penProximityExits += 1 }
        }
        lastProximity = false
        if left { leftRangeHandler?() }

        // Release barrel buttons now, cancelling pending debounce timers.
        let exitScreenPoint = releasePoint ?? smoother.smoothedPoint
        for slot in PenState.Slot.allCases {
            barrelButtonTimer(slot).map { CFRunLoopTimerInvalidate($0) }
            setBarrelButtonTimer(slot, nil)
            guard pen.releaseForExit(slot) == .dispatchUp else { continue }
            dispatchBarrelButton(
                slot, binding(slot, snap), down: false, at: exitScreenPoint, snap: snap, settings: nil)
        }
        pen.clearButtonDeferrals()
        flickeringSlots = 0
        checkPenMirrors()
    }

    /// Force-close a pan whose button release was lost.
    private func panScrollSafetyNetFired() {
        panScrollSafetyNetTimer = nil
        FlightRecorder.shared.note("Pan View ended by its safety net; its release never came")
        postPanScroll(panScroll.disengage())
        panAnchor = nil
        if SharedPanScrollState.shared.driver === self {
            SharedPanScrollState.shared.driver = nil
        }
    }

    /// Arm the lost-release backstop for a pan open at proximity exit. It
    /// waits while any device holds a pad key, which may own the pan.
    func schedulePanScrollSafetyNet() {
        panScrollSafetyNetTimer.map { CFRunLoopTimerInvalidate($0) }
        let timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault,
            CFAbsoluteTimeGetCurrent() + panScrollSafetyNetInterval,
            0, 0, 0
        ) { [weak self] _ in
            if Self.anyAuxControlHeld {
                self?.schedulePanScrollSafetyNet()
            } else {
                self?.panScrollSafetyNetFired()
            }
        }
        CFRunLoopAddTimer(HIDThread.shared.runLoop, timer, .commonModes)
        panScrollSafetyNetTimer = timer
    }

    /// The release arrived; no backstop needed.
    func cancelPanScrollSafetyNet() {
        panScrollSafetyNetTimer.map { CFRunLoopTimerInvalidate($0) }
        panScrollSafetyNetTimer = nil
    }

    /// Steadiness (0-1) scaled to `buttonUpDebounceInterval`'s 50ms ceiling;
    /// at least `mouseUpDebounceInterval` for a mouse's left button.
    private func tipUpDebounceInterval(for tool: InjectionSnapshot.Tool) -> TimeInterval {
        Swift.max(tool.smoothingStrength * buttonUpDebounceInterval, pen.toolIsMouse ? mouseUpDebounceInterval : 0)
    }

    /// Press is immediate; release waits out the window. Same shape as
    /// `handleDebouncedBarrelButton`.
    private func resolveDebouncedTipDown(rawTipDown: Bool, tool: InjectionSnapshot.Tool) -> Bool {
        if rawTipDown {
            if let t = tipUpDebounceTimer {
                CFRunLoopTimerInvalidate(t)
                tipUpDebounceTimer = nil
            }
            return true
        }
        let window = tipUpDebounceInterval(for: tool)
        guard pen.lastTipDown, window > 0 else {
            tipUpDebounceTimer.map { CFRunLoopTimerInvalidate($0) }
            tipUpDebounceTimer = nil
            return false
        }
        guard tipUpDebounceTimer == nil else {
            return true
        }
        let timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault,
            CFAbsoluteTimeGetCurrent() + window,
            0, 0, 0
        ) { [weak self] _ in
            guard let self else { return }
            self.tipUpDebounceTimer = nil
            guard self.pen.lastTipDown, let snap = self.injectionSnapshot else { return }
            self.commitDebouncedTipUp(snap: snap)
            self.endLiftIfReleased()
        }
        CFRunLoopAddTimer(HIDThread.shared.runLoop, timer, .commonModes)
        tipUpDebounceTimer = timer
        return true
    }

    /// Tip-up: posts the release, or defers it for a fast stroke
    /// (`tipUpAssistDelay`). Callers post their own pointer event.
    private func releaseTip(
        at screenPoint: CGPoint, pressure: Double, point: TabletPoint, snap: InjectionSnapshot
    ) {
        if touchdownHeld {
            touchdownHeld = false
            postWithheldAtTouchdown(snap: snap)
            noteTouchdownGuardForCapture("held the tap, \(Self.ptText(touchdownMaxTravel)) pt at most")
        }
        touchdownWithheld.removeAll(keepingCapacity: true)
        switch pen.tipLift(clickLocked: clickLocked) {
        case .swallowed: return
        case .keepClickLock:
            hoverDragButton = .left
            return
        case .release: break
        }
        let btn = activeButton

        // Pen Feel doesn't offer it for a mouse, which can still inherit a value.
        if !pen.toolIsMouse && snap.activeTool.tipUpAssistDelay > 0
            && smoother.recentVelocity > Self.tipUpAssistVelocityThreshold {
            // Defer the release so fast strokes aren't cut short. HIDThread
            // timer: on time under main-thread load, and no race on cancel.
            let capturedSnap = snap
            let timer = CFRunLoopTimerCreateWithHandler(
                kCFAllocatorDefault,
                CFAbsoluteTimeGetCurrent() + snap.activeTool.tipUpAssistDelay / 1000.0,
                0,  // interval — one-shot
                0, 0
            ) { [weak self] _ in self?.flushPendingMouseUp() }
            pendingMouseUpPost = { [weak self] in
                guard let self else { return }
                // Release where the stroke ended, not where the tip lifted.
                self.postMouseUp(
                    button: btn, at: self.lastPostedPoint,
                    point: point, snapshot: capturedSnap)
            }
            pendingMouseUp = timer
            if let timer {
                CFRunLoopAddTimer(HIDThread.shared.runLoop, timer, .commonModes)
            }
        } else {
            postMouseUp(
                button: btn, at: screenPoint, point: point, snapshot: snap)
        }
        lastPostedPoint = screenPoint
        lastPostedPressure = pressure
        hasPostedPoint = true
    }

    /// Timer-fired debounced release, at the last known point.
    private func commitDebouncedTipUp(snap: InjectionSnapshot) {
        // Tip state changes only with the release it describes.
        guard let pt = shimLastPoint else { return }
        pen.setTip(down: false)
        if !pen.toolIsMouse && activeAppNeedsTabletPointerEvents {
            postTabletPointerEvent(
                at: lastPostedPoint, pressure: lastPostedPressure, point: pt,
                pose: resolveEffectivePose(point: pt, snapshot: snap))
        }
        releaseContactFiredButtons(at: lastPostedPoint, snap: snap, settings: nil)
        releaseTip(at: lastPostedPoint, pressure: lastPostedPressure, point: pt, snap: snap)
    }

    /// The binding a held button pressed with; the current one if it isn't held.
    private func pressBinding(_ slot: PenState.Slot, _ snap: InjectionSnapshot) -> ButtonBinding {
        barrelPressBindings[slot.bit] ?? binding(slot, snap)
    }

    private func binding(_ slot: PenState.Slot, _ snap: InjectionSnapshot) -> ButtonBinding {
        switch slot {
        case .one: return snap.activeTool.penButton1Binding
        case .two: return snap.activeTool.penButton2Binding
        case .three: return snap.activeTool.penButton3Binding
        case .four: return snap.activeTool.penButton4Binding
        case .five: return snap.activeTool.penButton5Binding
        }
    }

    /// Xencelabs barrel buttons and a mouse's buttons: presses fire at once;
    /// releases wait so a flicker never reads as a re-press.
    private func handleDebouncedBarrelButton(
        slot: PenState.Slot, down: Bool,
        binding: ButtonBinding, at location: CGPoint,
        snap: InjectionSnapshot, settings: TabletSettings?
    ) {
        let wasDown = pen.isDown(slot)
        let pendingTimer = barrelButtonTimer(slot)

        if down {
            if !wasDown, quickRelease.slot == slot.bit,
                ProcessInfo.processInfo.systemUptime - quickRelease.time < buttonUpDebounceInterval
            {
                flickeringSlots |= slot.bit
            }
            if flickeringSlots & slot.bit != 0 { return }
            liftedSlots &= ~slot.bit
            // Still down: cancel any pending release.
            if let t = pendingTimer {
                CFRunLoopTimerInvalidate(t)
                setBarrelButtonTimer(slot, nil)
            }
            if !wasDown {
                pen.setButton(slot, true)
                if pen.toolIsMouse { noteButtonForCapture(slot.number, down: true, binding: binding) }
                dispatchBarrelButton(slot, binding, down: true, at: location, snap: snap, settings: settings)
            }
            return
        }
        flickeringSlots &= ~slot.bit
        guard wasDown, pendingTimer == nil else { return }
        // A quick click's menu stays open by itself, but a late release
        // closes it once the pointer has moved on.
        if !pen.toolIsMouse, liftedSlots & slot.bit == 0, pressBinding(slot, snap).kind == .rightClick,
            menuOutlastsRelease(at: location)
        {
            pen.setButton(slot, false)
            quickRelease = (ProcessInfo.processInfo.systemUptime, slot.bit)
            dispatchBarrelButton(slot, binding, down: false, at: location, snap: snap, settings: settings)
            return
        }
        // Right-click and eraser get a longer window, so a held context menu
        // survives a pen lift.
        let window: TimeInterval
        let isMouse = pen.toolIsMouse
        switch binding.kind {
        case _ where isMouse: window = mouseUpDebounceInterval
        case .rightClick, .eraser: window = buttonUpDebounceMenuInterval
        default: window = buttonUpDebounceInterval
        }
        let physicalReleaseTime = ProcessInfo.processInfo.systemUptime
        let timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault,
            CFAbsoluteTimeGetCurrent() + window,
            0, 0, 0
        ) { [weak self] _ in
            guard let self else { return }
            self.setBarrelButtonTimer(slot, nil)
            guard self.pen.isDown(slot) else { return }
            self.pen.setButton(slot, false)
            if isMouse { self.noteButtonForCapture(slot.number, down: false, binding: binding) }
            // Tell Pan View's momentum how late this release is.
            self.pendingButtonUpBackdate = ProcessInfo.processInfo.systemUptime - physicalReleaseTime
            // Let go while the pen was away: not a choice from the menu.
            let closesMenu = self.liftedSlots & slot.bit != 0 && self.pressBinding(slot, snap).kind == .rightClick
            self.dispatchBarrelButton(
                slot, binding, down: false,
                at: closesMenu ? self.menuClosingPoint : isMouse ? self.lastPostedPoint : location,
                snap: snap, settings: settings)
            self.liftedSlots &= ~slot.bit
            self.pendingButtonUpBackdate = 0
            self.endLiftIfReleased()
        }
        CFRunLoopAddTimer(HIDThread.shared.runLoop, timer, .commonModes)
        setBarrelButtonTimer(slot, timer)
    }

    private func barrelButtonTimer(_ slot: PenState.Slot) -> CFRunLoopTimer? {
        switch slot {
        case .one: button1UpDebounceTimer
        case .two: button2UpDebounceTimer
        case .three: button3UpDebounceTimer
        case .four: button4UpDebounceTimer
        case .five: button5UpDebounceTimer
        }
    }

    private func setBarrelButtonTimer(_ slot: PenState.Slot, _ timer: CFRunLoopTimer?) {
        switch slot {
        case .one: button1UpDebounceTimer = timer
        case .two: button2UpDebounceTimer = timer
        case .three: button3UpDebounceTimer = timer
        case .four: button4UpDebounceTimer = timer
        case .five: button5UpDebounceTimer = timer
        }
    }

    // MARK: - Require Contact

    /// Fires a barrel-button edge. Eraser switches the pen to its eraser end
    /// instead of clicking. An action checked under Require Contact, pressed
    /// while hovering, waits for tip contact; its release fires only if
    /// contact fired the press.
    private func dispatchBarrelButton(
        _ slot: PenState.Slot, _ current: ButtonBinding, down: Bool,
        at location: CGPoint, snap: InjectionSnapshot, settings: TabletSettings?
    ) {
        let binding: ButtonBinding
        if down {
            binding = current
            barrelPressBindings[slot.bit] = current
            if current.kind == .rightClick { rightClickPress = (ProcessInfo.processInfo.systemUptime, location) }
        } else {
            binding = pressBinding(slot, snap)
            barrelPressBindings[slot.bit] = nil
        }
        switch pen.route(
            slot, down: down, isEraserBinding: binding.kind == .eraser,
            requiresContact: down && snap.activeTool.requireContact.includes(binding.kind))
        {
        case .eraserSwitch:
            syncBarrelEraser(at: location)
        case .deferUntilContact, .nothingToRelease:
            break
        case .releaseContactAction:
            fireButtonAction(
                Self.contactAction(binding), down: false, at: location, snapshot: snap,
                settings: settings)
        case .fire:
            fireButtonAction(binding, down: down, at: location, snapshot: snap, settings: settings)
        }
    }

    /// Tip contact fires every deferred button still held. True if any fired.
    private func fireContactDeferredButtons(
        at location: CGPoint, snap: InjectionSnapshot, settings: TabletSettings?
    ) -> Bool {
        let pending = pen.takeContactPending()
        guard pending != 0 else { return false }
        for slot in PenState.Slot.allCases where pending & slot.bit != 0 {
            fireButtonAction(
                Self.contactAction(pressBinding(slot, snap)), down: true, at: location,
                snapshot: snap, settings: settings)
        }
        return true
    }

    /// Tip lift ends what contact fired. The buttons stay deferred, so the
    /// next contact fires them again.
    private func releaseContactFiredButtons(
        at location: CGPoint, snap: InjectionSnapshot, settings: TabletSettings?
    ) {
        let fired = pen.takeContactFired()
        guard fired != 0 else { return }
        for slot in PenState.Slot.allCases where fired & slot.bit != 0 {
            fireButtonAction(
                Self.contactAction(pressBinding(slot, snap)), down: false, at: location,
                snapshot: snap, settings: settings)
        }
    }

    /// Switches ends for a barrel Eraser; see `PenState.syncBarrelEraser`.
    private func syncBarrelEraser(at location: CGPoint) {
        guard case .swap(let toEraser) = pen.syncBarrelEraser() else { return }
        postProximityEvent(entering: false, at: location, eraser: activeToolIsEraser)
        activeToolIsEraser = toEraser
        postProximityEvent(entering: true, at: location, eraser: toEraser)
    }

    /// A middle click that tip contact fires reports the contact, so apps
    /// that want the tip down for a middle drag (SketchUp) accept it.
    private static func contactAction(_ binding: ButtonBinding) -> ButtonBinding {
        binding.kind == .middleClick ? ButtonBinding(kind: .middleClickWithTip) : binding
    }

    /// Shortest angular distance between two barrel angles, in degrees.
    /// Rotation wraps at 360, so plain subtraction reads one step across the
    /// seam (359.8° to 0.2°) as a 359.6° sweep. Never more than 180.
    func rotationDelta(_ a: Double, _ b: Double) -> Double {
        let d = (a - b).magnitude.truncatingRemainder(dividingBy: 360.0)
        return d > 180.0 ? 360.0 - d : d
    }
}
