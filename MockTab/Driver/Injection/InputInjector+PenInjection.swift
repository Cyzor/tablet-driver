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
        defer { PipelineSignposts.end("Inject", signpost) }
        rearmWatchdog()
        lastPenInjectCallAt = ProcessInfo.processInfo.systemUptime
        TouchPipelineProbe.note { $0.framesPenDelivered += 1 }
        if ignoresFlatEraser(point) { return }
        // A weak frame follows a pen already in, for `weakSignalLimit` at most,
        // unless it's part of a steady stream from a pen without an eraser,
        // which also brings that pen in.
        let steadyStream = point.weakSignal && noteWeakStream(point)
        if point.weakSignal && !steadyStream && !lastProximity { return }
        if point.inProximity && (!point.weakSignal || steadyStream) { lastStrongPenAt = lastPenInjectCallAt }
        armWeakSignalExit(point.inProximity && point.weakSignal)
        // Seeded before any report arrives; the guard is a backstop.
        guard let snap = injectionSnapshot else { return }
        if point.weakSignal, lastPenInjectCallAt - lastStrongPenAt > Self.weakSignalLimit {
            FlightRecorder.shared.note(String(format: "pen leaves range: weak signal only for %.1f s (0x%04X)", Self.weakSignalLimit, deviceProductID))
            commitProximityExit(snap: snap)
            return
        }
        let tool = snap.activeTool
        var point = point
        if snap.invertRotation && point.rotation != 0.0 {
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
        // Mouse tools click with button1. Over USB the KC-100's left button
        // arrives separately via injectMouseButtons(), so don't fire it again.
        let rawTipDown =
            activeToolIsMouse
            ? (usbMouseLeftHeld ? false : point.penButton1)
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
                rawPressure: rawPressure, strokeStarting: !lastTipDown, dt: smoothingDt)
        } else {
            pressure = rawPressure
            pressureSmoother.reset()
        }

        if deferXencelabsProximityExit(point: point, snap: snap) { return }

        let enteringProximity = applyProximityChanges(
            point: point, rawPoint: rawPoint, rawTipDown: rawTipDown, snap: snap, tool: tool)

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
        lastTipDown = tipDown
        if !tipDown { syncBarrelEraser(at: screenPoint) }
        if !tipDown, proximityOwedToFrontApp { reannounceProximity() }

        dispatchPenButtons(point: point, at: screenPoint, snap: snap, settings: settings, tool: tool)

        postMouseToolExtras(point: point, at: screenPoint)
    }

    /// Maps the pen to the screen, or returns nil (after clearing the
    /// relative anchor) when the active area is degenerate.
    private func resolveRawPoint(_ point: TabletPoint, snap: InjectionSnapshot) -> CGPoint? {
        let rawPoint: CGPoint
        if snap.relativeCursorMovement {
            if point.inProximity {
                rawPoint = displayMapper.resolveRelativePoint(
                    point, snapshot: snap, currentCursorPosition: currentCursorPosition(),
                    deviceProductID: deviceProductID)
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
                }
            } else if lastProximity && proximityExitDebounceTimer == nil {
                // A held button gets the long safety-net delay instead.
                let anyButtonHeld =
                    lastTipDown || lastButton1Down || lastButton2Down || lastButton3Down
                    || lastMiddleDown || usbMouseLeftHeld || lastUSBMouseMask != 0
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

    /// Proximity enter and exit, the touch-arbitration gate, and the eraser
    /// flip. Returns whether this report brings the pen into range.
    private func applyProximityChanges(
        point: TabletPoint, rawPoint: CGPoint, rawTipDown: Bool,
        snap: InjectionSnapshot, tool: InjectionSnapshot.Tool
    ) -> Bool {
        let enteringProximity = point.inProximity && !lastProximity
        let eraserFlipped = point.inProximity && lastProximity && (point.eraser != lastEraserMode)

        // ── Proximity transitions (always immediate) ───────────────────────────
        if point.inProximity != lastProximity {
            if point.inProximity {
                FlightRecorder.shared.penEntering()
                // Hover distance as the tablet reports it: where in its range the
                // pen was first noticed.
                FlightRecorder.shared.note(String(
                    format: "pen enters range (0x%04X): %@ (0x%04X), hover %d", deviceProductID,
                    ToolCatalog.name(forToolCode: activeToolCode), activeToolCode, point.hoverDistance))
                postProximityEvent(entering: true, at: rawPoint, eraser: point.eraser)
                TouchPipelineProbe.note { $0.penProximityEnters += 1 }
                logModifierCacheMismatch()
                activeToolIsEraser = point.eraser
                lastEraserMode = point.eraser
                smoother.smoothingStrength = tool.smoothingStrength
                pressureSmoother.smoothingStrength = tool.pressureSmoothingStrength
                lastProximity = true
                proximityConfirmStartTime = ProcessInfo.processInfo.systemUptime
            } else {
                FlightRecorder.shared.note(String(format: "pen leaves range by report (0x%04X)", deviceProductID))
                commitProximityExit(snap: snap)
            }
        }

        // ── Touch-arbitration confirmation gate ────────────────────────────
        // See `touchPenConfirmedBusy`. Checked every report, so a hover that
        // outlasts the hold-off is confirmed then.
        if point.inProximity, !touchPenConfirmedBusy,
            rawTipDown || ProcessInfo.processInfo.systemUptime - proximityConfirmStartTime >= Self.touchBusyHoldOff
        {
            touchPenConfirmedBusy = true
            touchPenBusyConfirmedAt = ProcessInfo.processInfo.systemUptime
            touchPenBusyHadTipSinceConfirmed = rawTipDown
        }
        // Any tip contact marks the episode as real pen use; see `staleBusyTimeout`.
        if touchPenConfirmedBusy, rawTipDown {
            touchPenBusyHadTipSinceConfirmed = true
        }

        // ── Eraser/tip flip (while in proximity) ───────────────────────────────
        if eraserFlipped {
            // Re-announce proximity so apps pick up the new pointer type.
            postProximityEvent(entering: false, at: rawPoint, eraser: !point.eraser)
            activeToolIsEraser = point.eraser
            lastEraserMode = point.eraser
            barrelEraserActive = false
            postProximityEvent(entering: true, at: rawPoint, eraser: point.eraser)
        }
        return enteringProximity
    }

    /// Tip press and release, then cursor movement: Scroll Drag bookkeeping or
    /// the delta-gated hover and drag posts.
    private func postTipOrMovement(
        tipDown: Bool, at screenPoint: CGPoint, pressure: Double, point: TabletPoint,
        pose: (tiltX: Double, tiltY: Double, rotation: Double), snap: InjectionSnapshot,
        settings: TabletSettings?, tool: InjectionSnapshot.Tool
    ) {
        // ── Tip press transitions (always immediate) ───────────────────────────
        if tipDown != lastTipDown {
            if !activeToolIsMouse && activeAppNeedsTabletPointerEvents {
                postTabletPointerEvent(
                    at: screenPoint, pressure: pressure, point: point, pose: pose,
                    snapshot: snap)
            }
            let tipKind = (activeToolIsEraser ? tool.eraserBinding : tool.tipBinding).kind
            if tipDown {
                flushPendingMouseUp()
                // Each contact decides afresh; a flag left from an earlier
                // contact would swallow this one's release.
                tipClickSwallowed = false
                touchdownHeld = false
                touchdownWithheld.removeAll(keepingCapacity: true)
                if fireContactDeferredButtons(at: screenPoint, snap: snap, settings: settings) {
                    // Require Contact: contact performs the held button's
                    // action in place of the tip's click.
                    tipClickSwallowed = true
                    noteTipForCapture(down: true, kind: tipKind, skipped: "side button acts instead")
                } else if panScroll.isActive {
                    // Pan View: contact grabs the canvas, so no click. Swallowed
                    // until lift, even if the pan ends first.
                    tipClickSwallowed = true
                    noteTipForCapture(down: true, kind: tipKind, skipped: "Pan View")
                } else if tipKind == .clickLock && clickLocked {
                    // Tip set to Click Lock: the next contact ends the lock.
                    releaseClickLock(at: screenPoint, snapshot: snap)
                    tipClickSwallowed = true
                    noteTipForCapture(down: true, kind: tipKind, skipped: "ends Click Lock")
                } else if clickLocked || tipKind == .none {
                    // Tip set to None, or Click Lock already holds the left
                    // button: contact moves the cursor without clicking.
                    tipClickSwallowed = true
                    noteTipForCapture(
                        down: true, kind: tipKind, skipped: clickLocked ? "Click Lock holds" : "no click")
                } else {
                    noteTipForCapture(down: true, kind: tipKind)
                    // Tip set to Click Lock starts the lock with a normal
                    // press; `releaseTip` keeps the button held on lift.
                    if tipKind == .clickLock { clickLocked = true }
                    let tipAction = activeToolIsEraser ? tool.eraserBinding : tool.tipBinding
                    activeButton = tipAction.mouseButton ?? .left
                    let (clickPt, count) = resolveClick(screenPoint, pen: point, snapshot: snap)
                    activeClickCount = count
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
        let dragging = (tipDown && !tipClickSwallowed) || (activeToolIsMouse && usbMouseLeftHeld)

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
            if !activeToolIsMouse && activeAppNeedsTabletPointerEvents && !isStale {
                postTabletPointerEvent(
                    at: screenPoint, pressure: pressure, point: point, pose: pose,
                    snapshot: snap)
            }
            if dragging {
                updateTouchdownGuard(at: screenPoint, snap: snap)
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
                        pose: pose, snapshot: snap)
                }
            } else if panScroll.isActive {
                // Panning: motion became scrolling above; the cursor stays put.
            } else if let dragBtn = hoverDragButton {
                // A button binding (or Click Lock) holds a mouse button while
                // hovering; send drags, as SketchUp expects.
                postMouseDrag(
                    button: dragBtn, at: screenPoint, pressure: 0, point: point,
                    pose: pose, snapshot: snap)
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
                    at: screenPoint, point: point, pose: pose,
                    snapshot: snap)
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
        guard !activeToolIsMouse, snap.dragThreshold > 0 else { return }
        touchdownHeld = true
        touchdownTime = ProcessInfo.processInfo.systemUptime
        touchdownMaxTravel = 0
    }

    /// Lets the drags go once the pen travels past the guard's radius or the
    /// hold time runs out.
    private func updateTouchdownGuard(at screenPoint: CGPoint, snap: InjectionSnapshot) {
        guard touchdownHeld else { return }
        let travel = Double(hypot(screenPoint.x - tipDownOrigin.x, screenPoint.y - tipDownOrigin.y))
        touchdownMaxTravel = Swift.max(touchdownMaxTravel, travel)
        let elapsed = ProcessInfo.processInfo.systemUptime - touchdownTime
        guard !TouchdownGuard(radius: snap.dragThreshold).holds(elapsed: elapsed, travel: travel)
        else { return }
        touchdownHeld = false
        noteTouchdownGuardForCapture("lets go after \(Int(elapsed * 1000)) ms, \(Self.ptText(travel)) pt")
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
                point: sample.point, pose: sample.pose, snapshot: snap)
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
                point: sample.point, pose: sample.pose, snapshot: snap)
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
        // ── Pen button transitions (always immediate) ───────────────────────────
        let btn1 = tool.penButton1Binding
        let btn2 = tool.penButton2Binding
        let btn3 = tool.penButton3Binding

        if deviceVendorID == 0x28BD {
            if !activeToolIsMouse {
                handleXencelabsBarrelButton(
                    slot: .one, down: point.penButton1, binding: btn1,
                    at: screenPoint, snap: snap, settings: settings)
                // The 3-button pen's lower button, with the same debounce.
                handleXencelabsBarrelButton(
                    slot: .three, down: point.penButton3, binding: btn3,
                    at: screenPoint, snap: snap, settings: settings)
            } else {
                lastButton1Down = point.penButton1
            }
            handleXencelabsBarrelButton(
                slot: .two, down: point.penButton2, binding: btn2,
                at: screenPoint, snap: snap, settings: settings)
        } else {
            if point.penButton1 != lastButton1Down {
                // Update first so fireButtonAction's quiescent check sees the new state.
                lastButton1Down = point.penButton1
                // A mouse tool's button1 already clicked as the tip.
                if !activeToolIsMouse {
                    noteButtonForCapture(1, down: point.penButton1, binding: btn1)
                    dispatchBarrelButton(.one, btn1, down: point.penButton1, at: screenPoint,
                                     snap: snap, settings: settings)
                }
            }
            if point.penButton2 != lastButton2Down {
                lastButton2Down = point.penButton2
                noteButtonForCapture(2, down: point.penButton2, binding: btn2)
                dispatchBarrelButton(.two, btn2, down: point.penButton2, at: screenPoint,
                                 snap: snap, settings: settings)
            }
            if point.penButton3 != lastButton3Down {
                lastButton3Down = point.penButton3
                noteButtonForCapture(3, down: point.penButton3, binding: btn3)
                dispatchBarrelButton(.three, btn3, down: point.penButton3, at: screenPoint,
                                 snap: snap, settings: settings)
            }
        }
    }

    /// The mouse tool's middle button and wheel.
    private func postMouseToolExtras(point: TabletPoint, at screenPoint: CGPoint) {
        // ── Middle button (mouse tool only, always immediate) ──────────────────
        if point.mouseMiddleButton != lastMiddleDown {
            let type: CGEventType = point.mouseMiddleButton ? .otherMouseDown : .otherMouseUp
            if let e = CGEvent(
                mouseEventSource: sessionSource, mouseType: type,
                mouseCursorPosition: screenPoint, mouseButton: .center)
            {
                e.flags = currentEventFlags
                finalizeAndPost(e)
            }
            lastMiddleDown = point.mouseMiddleButton
        }

        // ── Scroll wheel (mouse tool only, always immediate) ───────────────────
        if point.mouseWheelDelta != 0 {
            postScrollWheelEvent(delta: point.mouseWheelDelta, at: screenPoint)
        }
    }

    /// The current report is stale backlog (see `staleReportThresholdMs`), so
    /// its hover move should be skipped. Skipped outright, not throttled: a
    /// throttled sample still visibly replayed old positions.
    /// Names the action a pen-button change fired in the capture log, so a
    /// button that decodes but does nothing shows where it stopped.
    private func noteButtonForCapture(_ n: Int, down: Bool, binding: ButtonBinding) {
        guard HIDCapture.shared.isCapturing else { return }
        HIDCapture.shared.recordNote(
            tag: "MockTab",
            "pen button \(n) \(down ? "down" : "up") → \(binding.kind.rawValue), tool 0x\(String(format: "%04X", activeToolCode))")
    }

    /// Names the tip's action in the capture log, and why a contact posted
    /// no click when it didn't.
    private func noteTipForCapture(down: Bool, kind: ButtonBinding.Kind, skipped: String? = nil) {
        guard HIDCapture.shared.isCapturing else { return }
        let end = activeToolIsEraser ? "eraser" : "pen tip"
        HIDCapture.shared.recordNote(
            tag: "MockTab",
            "\(end) \(down ? "down" : "up") → \(kind.rawValue)\(skipped.map { " (\($0))" } ?? ""), tool 0x\(String(format: "%04X", activeToolCode))")
    }

    private func isStaleHoverMove() -> Bool {
        guard InputInjector.currentReportTimestampNs != 0 else { return false }
        let nowNs = UInt64(Double(mach_absolute_time()) * LatencyProbe.timebaseFactor)
        guard nowNs > InputInjector.currentReportTimestampNs else { return false }
        let staleMs = Double(nowNs - InputInjector.currentReportTimestampNs) / 1_000_000.0
        return staleMs > Self.staleReportThresholdMs
    }

    /// Release every held USB mouse or middle button, posting the ups so the
    /// system's buttons come up too. Called on proximity exit and tool change.
    /// The idle watchdog can't do this: a held button is normally legitimate.
    func releaseHeldPointerButtons(at location: CGPoint, snapshot: InjectionSnapshot) {
        // E.g. a KC-100 lifted mid-drag.
        if lastUSBMouseMask != 0 {
            if usbMouseLeftHeld {
                postMouseUp(
                    button: .left, at: location,
                    clickCount: activeClickCount,
                    snapshot: snapshot)
                usbMouseLeftHeld = false
            }
            if (lastUSBMouseMask & 0x02) != 0 {
                postMouseUp(
                    button: .right, at: location, clickCount: 1,
                    snapshot: snapshot)
            }
            if (lastUSBMouseMask & 0x04) != 0 {
                if let e = CGEvent(
                    mouseEventSource: sessionSource, mouseType: .otherMouseUp,
                    mouseCursorPosition: location, mouseButton: .center)
                {
                    e.flags = currentEventFlags
                    finalizeAndPost(e)
                }
            }
            lastUSBMouseMask = 0
        }
        if lastMiddleDown {
            if let e = CGEvent(
                mouseEventSource: sessionSource, mouseType: .otherMouseUp,
                mouseCursorPosition: location, mouseButton: .center)
            {
                e.flags = currentEventFlags
                finalizeAndPost(e)
            }
            lastMiddleDown = false
        }
    }

    /// End Click Lock, posting the left button's up. No-op when not locked.
    func releaseClickLock(at location: CGPoint, snapshot: InjectionSnapshot) {
        guard clickLocked else { return }
        clickLocked = false
        hoverDragButton = nil
        // A tip still down from starting the lock must not post a second up.
        if lastTipDown { tipClickSwallowed = true }
        postMouseUp(button: .left, at: location, clickCount: 1, snapshot: snapshot)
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
                button: .left, at: location, clickCount: activeClickCount,
                snapshot: snapshot)
        case .right:
            postMouseUp(button: .right, at: location, clickCount: 1, snapshot: snapshot)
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
    func releaseHeldStateForToolChange() {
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
        if lastProximity { FlightRecorder.shared.note(String(format: "pen leaves range: tablet disconnected (0x%04X)", deviceProductID)) }
        commitProximityExit(snap: snap)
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
        releaseTouchDrag(snapshot: snap)
        // The exit suspended a pan to survive a blip; end it for good.
        if panScroll.isActive {
            cancelPanScrollSafetyNet()
            panScrollSafetyNetFired()
        }
        closeRingGestureEnvelopes()
        releaseSharedAuxModifiers()
    }

    /// True for a hovering eraser end lying flat, which leaves range if it
    /// was in. Weak frames keep the decision as it stands.
    private func ignoresFlatEraser(_ point: TabletPoint) -> Bool {
        let limit = Self.eraserFlatTilt
        guard limit < 1 else { return false }
        if !point.weakSignal {
            if point.inProximity && point.eraser && point.pressure == 0 {
                let tilt = Swift.max(abs(point.tiltX), abs(point.tiltY))
                flatEraserIgnored = tilt >= (flatEraserIgnored ? limit - Self.eraserFlatRelease : limit)
            } else {
                flatEraserIgnored = false
            }
        }
        guard flatEraserIgnored else { return false }
        if lastProximity, let snap = injectionSnapshot {
            FlightRecorder.shared.note(String(format: "pen leaves range: eraser end lying flat (0x%04X)", deviceProductID))
            commitProximityExit(snap: snap)
        }
        return true
    }

    /// Tracks the run of weak frames; true once it's a steady, moving stream
    /// from a pen without an eraser end. See `weakStreamGap`.
    private func noteWeakStream(_ point: TabletPoint) -> Bool {
        let now = lastPenInjectCallAt
        if now - lastWeakAt > Self.weakStreamGap {
            weakStreamSince = now
            weakStreamTraveled = 0
        } else {
            let step = Swift.max(abs(point.x - weakStreamLast.x), abs(point.y - weakStreamLast.y))
            if step <= EdgeOfRange.senseBandMaxStep { weakStreamTraveled += step }
        }
        weakStreamLast = (point.x, point.y)
        lastWeakAt = now
        guard now - weakStreamSince >= Self.weakStreamSpan, weakStreamTraveled >= Self.weakStreamTravel,
              ToolCatalog.spec(forToolCode: activeToolCode)?.hasEraserVariant == false
        else { return false }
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
    /// `proximityExitDebounceTimer`.
    func commitProximityExit(snap: InjectionSnapshot) {
        ThreadContract.expectPenThread()
        if let timer = weakSignalExitTimer { CFRunLoopTimerSetNextFireDate(timer, .greatestFiniteMagnitude) }
        // Posted here, not by the caller, so every exit tells apps, including
        // the Xencelabs debounce, the stuck-proximity watchdog, and disconnect. Exit reports carry no tool, so a leaving eraser
        // takes the identity it entered with.
        if lastProximity {
            postProximityEvent(
                entering: false, at: smoother.smoothedPoint, eraser: activeToolIsEraser)
        }
        activeToolIsEraser = false
        lastEraserMode = false
        barrelEraserActive = false
        proximityOwedToFrontApp = false
        // The release below supersedes it.
        tipUpDebounceTimer.map { CFRunLoopTimerInvalidate($0) }
        tipUpDebounceTimer = nil
        let exitPoint = smoother.smoothedPoint
        // Lifting the pen away ends Click Lock.
        releaseClickLock(at: exitPoint, snapshot: snap)
        if lastTipDown && tipClickSwallowed {
            tipClickSwallowed = false
            lastTipDown = false
        } else if lastTipDown {
            // A held tap releases where it touched down, as on a lift. What
            // it withheld is discarded: the pen has already left.
            postMouseUp(
                button: activeButton, at: touchdownHeld ? tipDownOrigin : exitPoint,
                clickCount: activeClickCount,
                snapshot: snap)
            lastTipDown = false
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
        hoverDragButton = nil
        // Pan View survives the exit: its button owns the gesture. Suspend so
        // re-entry doesn't jump; the release (or the safety net) ends it.
        if panScroll.isActive {
            panScroll.suspend()
            schedulePanScrollSafetyNet(snap: snap)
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

        // Starts touch's grace window (touchArbitrationGrace), so a stray
        // finger as the pen lifts isn't taken as touch input.
        if touchPenConfirmedBusy {
            penProximityExitTime = ProcessInfo.processInfo.systemUptime
        }
        touchPenConfirmedBusy = false
        touchPenBusyConfirmedAt = 0
        touchPenBusyHadTipSinceConfirmed = false
        // Counted here so every exit path is included, once.
        if lastProximity {
            TouchPipelineProbe.note { $0.penProximityExits += 1 }
        }
        lastProximity = false

        // Release barrel buttons now, cancelling pending debounce timers.
        let exitScreenPoint = smoother.smoothedPoint
        button1UpDebounceTimer.map { CFRunLoopTimerInvalidate($0) }
        button1UpDebounceTimer = nil
        if lastButton1Down {
            lastButton1Down = false
            if !activeToolIsMouse {
                dispatchBarrelButton(
                    .one, snap.activeTool.penButton1Binding, down: false, at: exitScreenPoint,
                    snap: snap, settings: nil)
            }
        }
        button2UpDebounceTimer.map { CFRunLoopTimerInvalidate($0) }
        button2UpDebounceTimer = nil
        if lastButton2Down {
            lastButton2Down = false
            dispatchBarrelButton(
                .two, snap.activeTool.penButton2Binding, down: false, at: exitScreenPoint,
                snap: snap, settings: nil)
        }
        button3UpDebounceTimer.map { CFRunLoopTimerInvalidate($0) }
        button3UpDebounceTimer = nil
        // Unlike button 1, a mouse tool's button 3 presses like a pen's, so
        // it releases the same way.
        if lastButton3Down {
            lastButton3Down = false
            dispatchBarrelButton(
                .three, snap.activeTool.penButton3Binding, down: false, at: exitScreenPoint,
                snap: snap, settings: nil)
        }
        contactDeferredButtons = 0
        contactFiredButtons = 0
        barrelEraserButtons = 0
    }

    /// Force-close a pan whose button release was lost.
    private func panScrollSafetyNetFired() {
        panScrollSafetyNetTimer = nil
        FlightRecorder.shared.note("Pan View ended by its safety net; its release never came")
        postPanScroll(panScroll.disengage())
        if SharedPanScrollState.shared.driver === self {
            SharedPanScrollState.shared.driver = nil
        }
    }

    /// Arm the lost-release backstop for a pan open at proximity exit.
    func schedulePanScrollSafetyNet(snap: InjectionSnapshot) {
        panScrollSafetyNetTimer.map { CFRunLoopTimerInvalidate($0) }
        let timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault,
            CFAbsoluteTimeGetCurrent() + panScrollSafetyNetInterval,
            0, 0, 0
        ) { [weak self] _ in
            self?.panScrollSafetyNetFired()
        }
        CFRunLoopAddTimer(HIDThread.shared.runLoop, timer, .commonModes)
        panScrollSafetyNetTimer = timer
    }

    /// The release arrived; no backstop needed.
    func cancelPanScrollSafetyNet() {
        panScrollSafetyNetTimer.map { CFRunLoopTimerInvalidate($0) }
        panScrollSafetyNetTimer = nil
    }

    /// Steadiness (0-1) scaled to `buttonUpDebounceInterval`'s 50ms ceiling.
    private func tipUpDebounceInterval(for tool: InjectionSnapshot.Tool) -> TimeInterval {
        tool.smoothingStrength * buttonUpDebounceInterval
    }

    /// Press is immediate; release waits out the window. Same shape as
    /// `handleXencelabsBarrelButton`.
    private func resolveDebouncedTipDown(rawTipDown: Bool, tool: InjectionSnapshot.Tool) -> Bool {
        if rawTipDown {
            if let t = tipUpDebounceTimer {
                CFRunLoopTimerInvalidate(t)
                tipUpDebounceTimer = nil
            }
            return true
        }
        let window = tipUpDebounceInterval(for: tool)
        guard lastTipDown, window > 0 else {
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
            guard self.lastTipDown, let snap = self.injectionSnapshot else { return }
            self.commitDebouncedTipUp(snap: snap)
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
        if tipClickSwallowed {
            tipClickSwallowed = false
            return
        }
        if clickLocked {
            // The tip started Click Lock: the button stays down, and hover drags.
            hoverDragButton = .left
            return
        }
        let btn = activeButton
        let count = activeClickCount

        if snap.tipUpAssistDelay > 0
            && smoother.recentVelocity > Self.tipUpAssistVelocityThreshold {
            // Defer the release so fast strokes aren't cut short. HIDThread
            // timer: on time under main-thread load, and no race on cancel.
            let capturedSnap = snap
            let timer = CFRunLoopTimerCreateWithHandler(
                kCFAllocatorDefault,
                CFAbsoluteTimeGetCurrent() + snap.tipUpAssistDelay / 1000.0,
                0,  // interval — one-shot
                0, 0
            ) { [weak self] _ in self?.flushPendingMouseUp() }
            pendingMouseUpPost = { [weak self] in
                guard let self else { return }
                // Release where the stroke ended, not where the tip lifted.
                self.postMouseUp(
                    button: btn, at: self.lastPostedPoint, clickCount: count,
                    point: point, snapshot: capturedSnap)
            }
            pendingMouseUp = timer
            if let timer {
                CFRunLoopAddTimer(HIDThread.shared.runLoop, timer, .commonModes)
            }
        } else {
            postMouseUp(
                button: btn, at: screenPoint, clickCount: count, point: point, snapshot: snap)
        }
        lastPostedPoint = screenPoint
        lastPostedPressure = pressure
        hasPostedPoint = true
    }

    /// Timer-fired debounced release, at the last known point.
    private func commitDebouncedTipUp(snap: InjectionSnapshot) {
        lastTipDown = false
        guard let pt = shimLastPoint else { return }
        if !activeToolIsMouse && activeAppNeedsTabletPointerEvents {
            postTabletPointerEvent(
                at: lastPostedPoint, pressure: lastPostedPressure, point: pt,
                pose: resolveEffectivePose(point: pt, snapshot: snap), snapshot: snap)
        }
        releaseContactFiredButtons(at: lastPostedPoint, snap: snap, settings: nil)
        releaseTip(at: lastPostedPoint, pressure: lastPostedPressure, point: pt, snap: snap)
    }

    /// Names a barrel button for timer handlers, which can't capture `inout`.
    private enum BarrelButtonSlot: CaseIterable {
        case one, two, three

        var bit: UInt8 {
            switch self {
            case .one: 1
            case .two: 2
            case .three: 4
            }
        }

        func binding(in snap: InjectionSnapshot) -> ButtonBinding {
            switch self {
            case .one: snap.activeTool.penButton1Binding
            case .two: snap.activeTool.penButton2Binding
            case .three: snap.activeTool.penButton3Binding
            }
        }
    }

    /// The binding a held button pressed with; the current one if it isn't held.
    private func pressBinding(_ slot: BarrelButtonSlot, _ snap: InjectionSnapshot) -> ButtonBinding {
        barrelPressBindings[slot.bit] ?? slot.binding(in: snap)
    }

    /// Xencelabs barrel buttons: presses fire at once; releases wait
    /// `buttonUpDebounceInterval` so a flicker never reads as a re-press.
    private func handleXencelabsBarrelButton(
        slot: BarrelButtonSlot, down: Bool,
        binding: ButtonBinding, at location: CGPoint,
        snap: InjectionSnapshot, settings: TabletSettings?
    ) {
        let wasDown: Bool
        let pendingTimer: CFRunLoopTimer?
        switch slot {
        case .one: wasDown = lastButton1Down; pendingTimer = button1UpDebounceTimer
        case .two: wasDown = lastButton2Down; pendingTimer = button2UpDebounceTimer
        case .three: wasDown = lastButton3Down; pendingTimer = button3UpDebounceTimer
        }

        if down {
            // Still down: cancel any pending release.
            if let t = pendingTimer {
                CFRunLoopTimerInvalidate(t)
                setBarrelButtonTimer(slot, nil)
            }
            if !wasDown {
                setBarrelButtonDown(slot, true)
                dispatchBarrelButton(slot, binding, down: true, at: location, snap: snap, settings: settings)
            }
            return
        }
        guard wasDown, pendingTimer == nil else { return }
        // Right-click and eraser get a longer window, so a held context menu
        // survives a pen lift.
        let window: TimeInterval
        switch binding.kind {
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
            let stillDown: Bool
            switch slot {
            case .one: stillDown = self.lastButton1Down
            case .two: stillDown = self.lastButton2Down
            case .three: stillDown = self.lastButton3Down
            }
            guard stillDown else { return }
            self.setBarrelButtonDown(slot, false)
            // Tell Pan View's momentum how late this release is.
            self.pendingButtonUpBackdate = ProcessInfo.processInfo.systemUptime - physicalReleaseTime
            self.dispatchBarrelButton(slot, binding, down: false, at: location, snap: snap, settings: settings)
            self.pendingButtonUpBackdate = 0
        }
        CFRunLoopAddTimer(HIDThread.shared.runLoop, timer, .commonModes)
        setBarrelButtonTimer(slot, timer)
    }

    private func setBarrelButtonDown(_ slot: BarrelButtonSlot, _ down: Bool) {
        switch slot {
        case .one: lastButton1Down = down
        case .two: lastButton2Down = down
        case .three: lastButton3Down = down
        }
    }

    private func setBarrelButtonTimer(_ slot: BarrelButtonSlot, _ timer: CFRunLoopTimer?) {
        switch slot {
        case .one: button1UpDebounceTimer = timer
        case .two: button2UpDebounceTimer = timer
        case .three: button3UpDebounceTimer = timer
        }
    }

    // MARK: - Require Contact

    /// Fires a barrel-button edge. Eraser switches the pen to its eraser end
    /// instead of clicking. An action checked under Require Contact, pressed
    /// while hovering, waits for tip contact; its release fires only if
    /// contact fired the press.
    private func dispatchBarrelButton(
        _ slot: BarrelButtonSlot, _ current: ButtonBinding, down: Bool,
        at location: CGPoint, snap: InjectionSnapshot, settings: TabletSettings?
    ) {
        let binding: ButtonBinding
        if down {
            binding = current
            barrelPressBindings[slot.bit] = current
        } else {
            binding = pressBinding(slot, snap)
            barrelPressBindings[slot.bit] = nil
        }
        if !activeToolIsMouse,
            down ? binding.kind == .eraser : barrelEraserButtons & slot.bit != 0
        {
            if down { barrelEraserButtons |= slot.bit } else { barrelEraserButtons &= ~slot.bit }
            syncBarrelEraser(at: location)
            return
        }
        if down {
            if !lastTipDown, !activeToolIsMouse, snap.requireContact.includes(binding.kind) {
                contactDeferredButtons |= slot.bit
                return
            }
        } else if contactDeferredButtons & slot.bit != 0 {
            contactDeferredButtons &= ~slot.bit
            guard contactFiredButtons & slot.bit != 0 else { return }
            contactFiredButtons &= ~slot.bit
            fireButtonAction(
                Self.contactAction(binding), down: false, at: location, snapshot: snap,
                settings: settings)
            return
        }
        fireButtonAction(binding, down: down, at: location, snapshot: snap, settings: settings)
    }

    /// Tip contact fires every deferred button still held. True if any fired.
    private func fireContactDeferredButtons(
        at location: CGPoint, snap: InjectionSnapshot, settings: TabletSettings?
    ) -> Bool {
        let pending = contactDeferredButtons & ~contactFiredButtons
        guard pending != 0 else { return false }
        for slot in BarrelButtonSlot.allCases where pending & slot.bit != 0 {
            contactFiredButtons |= slot.bit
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
        guard contactFiredButtons != 0 else { return }
        let fired = contactFiredButtons
        contactFiredButtons = 0
        for slot in BarrelButtonSlot.allCases where fired & slot.bit != 0 {
            fireButtonAction(
                Self.contactAction(pressBinding(slot, snap)), down: false, at: location,
                snapshot: snap, settings: settings)
        }
    }

    /// Announces the pen as its eraser end while a barrel button set to Eraser
    /// is held, and as the pen again once none is. Waits out a stroke so it
    /// keeps its tool. Runs every hovering report, so a late tool identity
    /// that resets the pen is switched back.
    private func syncBarrelEraser(at location: CGPoint) {
        let toEraser = barrelEraserButtons != 0 && !activeToolIsEraser
        let toPen = barrelEraserButtons == 0 && barrelEraserActive
        guard lastProximity, !lastTipDown, toEraser || toPen else { return }
        postProximityEvent(entering: false, at: location, eraser: activeToolIsEraser)
        barrelEraserActive = toEraser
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
