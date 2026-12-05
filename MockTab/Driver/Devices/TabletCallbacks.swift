// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import IOKit.hid
import os
import TabletKit

/// One tablet session's callbacks. Each method runs on HIDThread, where
/// `SessionDriver` delivers the tablet's reports, and hops to main only for
/// the panes' state.
final class TabletCallbacks: @unchecked Sendable {  // HIDThread-confined, like the handle
    private let contextHandle: DriverContextHandle
    private weak var manager: TabletManager?
    /// The interface the session reads, for the capture engine.
    private let device: IOHIDDevice

    init(contextHandle: DriverContextHandle, manager: TabletManager, device: IOHIDDevice, productID: Int) {
        self.contextHandle = contextHandle
        self.manager = manager
        self.device = device
        touchMMPerUnit = WacomDeviceRegistry.spec(for: productID)
            .flatMap { spec in
                guard let w = spec.activeWidthMM, let h = spec.activeHeightMM,
                    spec.touchMaxX > 0, spec.touchMaxY > 0
                else { return nil }
                return (w / Double(spec.touchMaxX), h / Double(spec.touchMaxY))
            }
    }

    /// The closures `SessionDriver` calls for one connecting interface.
    /// Each holds this object, so it lives as long as the session.
    func makeCallbacks() -> SessionDriver.Callbacks {
        SessionDriver.Callbacks(
            onTablet: { self.tabletPoint($0) }, onAux: { self.pad($0) },
            onToolEnter: { self.toolEntered($0) }, onMouseButton: { self.mouseButtons($0) },
            onBattery: { self.battery(percent: $0, charging: $1) },
            onWirelessLink: { self.wirelessLink($0) },
            onWheel: { self.wheel(index: $0, delta: $1) }, onTouch: { self.touch($0) })
    }

    private let uiThrottle = UIUpdateThrottle()
    /// Reports from a pen entering range on a tablet that isn't active,
    /// kept until main makes it active, then injected in order. Capped
    /// in case the switch never comes.
    private let awaitingSwitch = OSAllocatedUnfairLock<[TabletPoint]>(initialState: [])

    /// A pen or mouse report.
    ///
    /// Fast path: when this device's injector is the active one, inject() runs
    /// inline on HIDThread — no Task @MainActor hop, no scheduler wait. Inject
    /// reads everything it needs from `injectionSnapshot`, which the main side
    /// pushes onto HIDThread whenever settings change.
    ///
    /// Slow path: active-context switching (proximity-enter from a non-active
    /// device) and per-report UI updates still hop to main. Throughput-critical
    /// CGEvent posting never waits on either.
    func tabletPoint(_ point: TabletPoint) {
        ThreadContract.expectPenThread()
        guard let context = contextHandle.context else { return }
        let injector = context.injector

        // ── Fast path: inject inline on HIDThread ─────────────────────────
        let isActive = injector.isActive
        // Snapshot before inject() — inject() sets lastProximity = point.inProximity
        // at its tail, so reading after would always equal point.inProximity.
        let wasInProximity = injector.lastProximity
        if isActive {
            // Reports held for the switch go first, if the switch's own
            // injection hasn't run yet.
            for held in awaitingSwitch.withLock({ a in defer { a = [] }; return a }) {
                injector.inject(point: held, settings: context.settings)
            }
            injector.inject(point: point, settings: context.settings)
        }

        // ── HID-thread gate: skip the Task hop when nothing needs to run.
        // At 200 Hz, a Task per report with nothing to do would allocate on
        // the most common path.
        // The UI throttle counts here, not on main, so the reports it
        // skips never wake main. Wheel steps always go: one skipped
        // would never light the wheel.
        if !point.inProximity { uiThrottle.reset() }
        let uiDue = point.inProximity
            && manager?.appIsFrontmost == true && manager?.infoViewVisible == true
            && (uiThrottle.isDue() || point.mouseWheelDelta != 0)
        let needsHop: Bool
        if isActive {
            needsHop = !point.inProximity  // proximity-exit cleanup
                || (point.inProximity && !wasInProximity)  // proximity-enter: re-arm assertion
                || uiDue  // UI update
                || manager?.calibrationActive == true  // calibration sample
        } else {
            // Held until the switch. An exit joins them, so the pen
            // that enters through them also leaves.
            let held = awaitingSwitch.withLock { a -> Bool in
                guard point.inProximity || !a.isEmpty else { return false }
                if a.count == 512 { a.removeFirst() }
                a.append(point)
                return true
            }
            // A device that isn't driving the cursor still owes apps the
            // exit for a pen it brought into range. Here, not on main:
            // the injector's state belongs to this thread.
            if !held && !point.inProximity && injector.lastProximity {
                injector.inject(point: point, settings: context.settings)
            }
            needsHop = point.inProximity  // proximity-enter → context switch
        }
        guard needsHop else { return }

        // ── UI / context-switch path: throttled hop to main ───────────────
        Task { @MainActor [weak manager, weak context, awaitingSwitch] in
            guard let manager, let context else { return }
            Self.tabletPointOnMain(
                point, uiDue: uiDue, manager: manager, context: context, awaitingSwitch: awaitingSwitch)
        }
    }

    @MainActor
    private static func tabletPointOnMain(
        _ point: TabletPoint, uiDue: Bool, manager: TabletManager, context: DeviceContext,
        awaitingSwitch: OSAllocatedUnfairLock<[TabletPoint]>
    ) {
        let injector = context.injector

        // Proximity-enter activates this device's context.
        // Note: `activeContext`'s `didSet` flips `injector.isActive` for both
        // the outgoing and incoming contexts, so we don't touch it here.
        if point.inProximity && manager.activeContext !== context {
            let outgoing = manager.activeContext
            manager.activeContext = context
            manager.penEnteredProximity()
            // Both injects run on HIDThread, which owns injector state:
            // from main they raced that thread's own injects of the same
            // injectors. The outgoing pen leaves first.
            let outgoingInjector = outgoing?.injector
            let outgoingSettings = outgoing?.settings
            let settings = context.settings
            HIDThread.shared.perform {
                if let outgoingInjector, outgoingInjector.lastProximity {
                    let exitPoint = TabletPoint(
                        x: 0, y: 0, maxX: 1, maxY: 1,
                        pressure: 0, maxPressure: 1,
                        tiltX: 0, tiltY: 0,
                        penButton1: false, penButton2: false,
                        eraser: false, inProximity: false, hoverDistance: 0)
                    outgoingInjector.inject(point: exitPoint, settings: outgoingSettings)
                }
                // The reports that arrived before the switch, unless the
                // fast path already injected them.
                for held in awaitingSwitch.withLock({ a in defer { a = [] }; return a }) {
                    injector.inject(point: held, settings: settings)
                }
            }
        }

        // Only the active context updates UI.
        guard manager.activeContext === context else { return }

        // Forward raw data to calibration session if active.
        manager.calibrationPointHandler?(point)

        // ── UI state — gated + throttled ─────────────────────────────────
        if !point.inProximity {
            manager.penExitedProximity()
            // Clearing livePoint/liveButtons/activeToolID while hidden made
            // Info flash on every proximity change instead of staying put —
            // worse than a stale frame. Leave the fields as they were; they
            // get reconciled by resyncLiveStateForVisibility() the moment
            // Info becomes visible again, or by the next real report.
            guard manager.appIsFrontmost && manager.infoViewVisible else { return }
            context.activeToolID = nil
            context.activeToolCode = 0
            context.liveButtons = context.liveButtons.withPenReleased()
            context.mouseWheelTurning = false
            context.livePoint = nil
            return
        }

        // Pen is in proximity. Re-arm the latency assertion if it was dropped during
        // an idle period (covers the same-context re-entry path not caught by the
        // context-switch block above).
        manager.penEnteredProximity()

        // Skip UI updates when MockTab is in the background or the Info/Buttons
        // tab isn't visible. This eliminates every @Published write during
        // normal drawing use, including when MockTab is backgrounded.
        guard manager.appIsFrontmost && manager.infoViewVisible else { return }

        let now = ProcessInfo.processInfo.systemUptime
        if point.mouseWheelDelta != 0 { context.mouseWheelLastStep = now }

        // About 16 Hz: the pen thread marked this report due.
        guard uiDue else { return }

        let toolIsMouse = context.activeToolIsMouse
        // Must match the injection path exactly — run the raw reading
        // through the same tool LUT (dead zone + curve) before testing the
        // floor. Comparing the raw value here would light the Info pane's
        // tip indicator inside a user-configured Click Threshold, where no
        // click is actually being injected.
        let tipDown =
            toolIsMouse
            ? point.penButton1
            : InputInjector.curvedPressure(
                point.normalizedPressure, lut: context.settings.activeTool.pressureLUT)
                > InputInjector.tipPressureThreshold
        let newButtons = LiveButtonState(
            tipDown: tipDown && !point.eraser,
            eraserDown: tipDown && point.eraser,
            button1Down: point.penButton1,
            button2Down: point.penButton2,
            // A mouse's middle button stands in the third slot, which mice leave empty.
            button3Down: point.penButton3 || (toolIsMouse && point.mouseMiddleButton),
            button4Down: point.penButton4,
            button5Down: point.penButton5,
            expressKeys: context.liveButtons.expressKeys,
            bezelButtons: context.liveButtons.bezelButtons,
            touchRingActive: context.liveButtons.touchRingActive,
            touchRingButtonDown: context.liveButtons.touchRingButtonDown,
            touchRing2Active: context.liveButtons.touchRing2Active,
            touchRing2ButtonDown: context.liveButtons.touchRing2ButtonDown,
            touchStrip1Active: context.liveButtons.touchStrip1Active,
            touchStrip2Active: context.liveButtons.touchStrip2Active
        )
        // Only assign when values changed — avoids spurious objectWillChange.
        if newButtons != context.liveButtons { context.liveButtons = newButtons }
        // Lit from a step until the wheel has been still a moment; a mouse
        // in range keeps reporting, so the next update turns it off.
        let wheelTurning = toolIsMouse && now - context.mouseWheelLastStep < 0.35
        if wheelTurning != context.mouseWheelTurning { context.mouseWheelTurning = wheelTurning }
        context.livePoint = point
    }

    /// A tool came into range, or its identity arrived after it did. The
    /// injector's tool fields change here; the panes' copy hops to main.
    func toolEntered(_ identity: ToolIdentity) {
        ThreadContract.expectPenThread()
        let context = contextHandle.context
        // Set synchronously: pen points inject inline on this thread, so
        // the main-actor Task below loses the race by ~6 ms.
        // `postProximityEvent` derives `vendorPointerType` from
        // `activeToolCode`, so losing it reported the Art Pen as a Grip
        // Pen and apps ignored its rotation. `previousToolCode` is read
        // first — the main-actor block needs the code this one replaced.
        let previousToolCode = context?.injector.activeToolCode
        if let injector = context?.injector {
            // Identity can arrive after the pen entered range: the PTK-x70
            // sends none in its first frame, and the identity left over is
            // the previous pen's. Apps read capabilities such as rotation
            // only from proximity, so leave as the old tool and re-enter.
            let changed = identity.toolCode != injector.activeToolCode
                || identity.serial != injector.activeToolSerial
            let reannounce = changed && injector.lastProximity
            if reannounce {
                FlightRecorder.shared.note(String(
                    format: "pen in range changed to %@ (0x%04X)",
                    ToolCatalog.name(forToolCode: identity.toolCode), identity.toolCode))
                injector.postProximityEvent(
                    entering: false, at: injector.shimLastScreen,
                    eraser: injector.activeToolIsEraser)
            }
            injector.activeToolCode = identity.toolCode
            injector.activeToolSerial = identity.serial
            injector.activeToolIsMouse = identity.isMouse
            injector.activeToolIsEraser = identity.isEraser
            if reannounce {
                injector.postProximityEvent(
                    entering: true, at: injector.shimLastScreen,
                    eraser: injector.activeToolIsEraser)
            }
        }
        // Only handed back to main.
        nonisolated(unsafe) let device = device
        Task { @MainActor [weak manager, weak context] in
            guard manager != nil, let context else { return }
            Self.toolEnteredOnMain(identity, previousToolCode: previousToolCode, context: context, device: device)
        }
    }

    @MainActor
    private static func toolEnteredOnMain(
        _ identity: ToolIdentity, previousToolCode: UInt16?, context: DeviceContext, device: IOHIDDevice
    ) {
        // A different tool just came into range, so the previous one is off
        // the tablet and anything it was holding must come up. Hop to
        // HIDThread: the held-button state is confined there, same as
        // `releaseOnAppSwitch`. See `releaseBindingHeldButton` for why a
        // tool change is the right trigger and proximity exit is not.
        //
        // Compares the pre-overwrite value: the injector already holds
        // this tool's code, so reading it here would make every swap look
        // like "same tool" and strand the outgoing tool's held buttons.
        if identity.toolCode != previousToolCode {
            let injector = context.injector
            HIDThread.shared.perform {
                injector.releaseHeldStateForToolChange()
            }
        }
        // Each published value changes only when the tool's differs, so a
        // repeated enter from the same tool doesn't redraw the panes.
        if context.activeToolSerial != identity.serial { context.activeToolSerial = identity.serial }
        if context.activeToolIsMouse != identity.isMouse { context.activeToolIsMouse = identity.isMouse }
        if context.activeToolCode != identity.toolCode { context.activeToolCode = identity.toolCode }
        if context.lastKnownToolCode != identity.toolCode { context.lastKnownToolCode = identity.toolCode }
        // Propagate tool code to calibration session so tool changes are tracked.
        CaptureEngine.updateToolCode(identity.toolCode, device: device)
        let toolID = DeviceRegistry.shared.recordTool(
            identity: identity, forDevice: context.instanceKey)
        // An eraser end uses its pen's settings, so flipping the pen over
        // doesn't swap the settings panes to a second copy of the pen.
        let settingsID = DeviceRegistry.tipSiblingID(of: toolID) ?? toolID
        let toolSets = context.settings.toolSettings(forID: settingsID, isMouse: identity.isMouse)
        context.settings.noteLastTool(id: settingsID, toolCode: identity.toolCode)
        // Reassigning the same tool would reload all its settings.
        if context.activeTool !== toolSets { context.activeTool = toolSets }
        if context.settings.activeTool !== toolSets { context.settings.activeTool = toolSets }
        // Settings must resolve here — the lookup needs the registry and
        // settings store, neither reachable from HIDThread. Arriving late
        // affects only tuning, not tool recognition. The injector takes
        // them on HIDThread, where its `didSet` reconciles the modifier
        // state it owns.
        // The identity fields aren't re-set here; `toolEntered` always
        // sets them, and a late copy could overwrite a newer pen's.
        let injector = context.injector
        HIDThread.shared.perform {
            injector.activeToolSettings = toolSets
        }
        if context.activeToolID != toolID { context.activeToolID = toolID }
    }

    /// A contact alive this many frames or fewer when it disappears counts
    /// as "short-lived" for `CaptureTouchPipeline.shortLivedContacts` — at
    /// ~100 Hz touch reporting, roughly 30 ms, well under any deliberate tap.
    private static let shortLivedContactFrames = 3

    /// Per-contact-id position, area, and lifetime, purely to derive the
    /// erratic-touch diagnostics in `touch` (`maxContactJump`/
    /// `shortLivedContacts`/`maxStallBeforeLift`), not used by injection.
    private var touchContactTrack: [Int: (x: Int, y: Int, area: Int?, framesAlive: Int, stalledFrames: Int)] = [:]

    /// mm per touch unit, for the contact-spacing diagnostic; nil when the
    /// registry has no physical size for this tablet.
    private let touchMMPerUnit: (x: Double, y: Double)?

    /// Finger contacts on a touch tablet. When touch is off in settings,
    /// this returns early: the hardware switch on PTH-660/860 streams 0x21
    /// reports at ~100 Hz, and publishing them would redraw panes and burn
    /// CPU with no input injected.
    func touch(_ contacts: [TouchContact]) {
        ThreadContract.expectPenThread()
        // Erratic-touch diagnostics: a same-id jump far larger than a
        // finger can move in one ~10ms report period, a contact that
        // flickers away again within a couple of frames, or a contact
        // whose position stops advancing while still reported "down" are
        // each a distinct signature a noisy/wet/dirty/marginal
        // capacitive surface can produce — see the probe fields' doc
        // comments.
        var frameMaxJump: Int?
        let currentIDs = Set(contacts.map(\.id))
        for contact in contacts {
            if let prev = touchContactTrack[contact.id] {
                let dx = contact.x - prev.x, dy = contact.y - prev.y
                let stalledFrames = (dx == 0 && dy == 0) ? prev.stalledFrames + 1 : 0
                let jump = Int(sqrt(Double(dx * dx + dy * dy)))
                frameMaxJump = Swift.max(frameMaxJump ?? 0, jump)
                touchContactTrack[contact.id] =
                    (contact.x, contact.y, contact.contactArea, prev.framesAlive + 1, stalledFrames)
            } else {
                touchContactTrack[contact.id] = (contact.x, contact.y, contact.contactArea, 1, 0)
            }
        }
        var newlyShortLived = 0
        var longestDepartingStall: (frames: Int, area: Int?, x: Int, y: Int)?
        for id in touchContactTrack.keys where !currentIDs.contains(id) {
            let departed = touchContactTrack[id]!
            if departed.framesAlive <= Self.shortLivedContactFrames {
                newlyShortLived += 1
            }
            if departed.stalledFrames > (longestDepartingStall?.frames ?? -1) {
                longestDepartingStall = (departed.stalledFrames, departed.area, departed.x, departed.y)
            }
            touchContactTrack.removeValue(forKey: id)
        }

        // First stage of the pipeline probe: everything the decoder
        // produced, counted before any gate can discard it. See
        // TouchPipelineProbe.
        TouchPipelineProbe.note {
            $0.framesDecoded += 1
            $0.contactsDecoded += contacts.count
            $0.noteFrameContacts(
                contacts.count, withSize: contacts.filter { $0.contactArea != nil }.count)
            if let mm = touchMMPerUnit, contacts.count >= 2 {
                var closest = Double.infinity
                for i in contacts.indices {
                    for j in contacts.indices where j > i {
                        let dx = Double(contacts[i].x - contacts[j].x) * mm.x
                        let dy = Double(contacts[i].y - contacts[j].y) * mm.y
                        closest = Swift.min(closest, (dx * dx + dy * dy).squareRoot())
                    }
                }
                $0.noteContactSpacing(mm: closest)
            }
            for contact in contacts { $0.noteExtent(x: contact.x, y: contact.y) }
            if let frameMaxJump {
                $0.maxContactJump = Swift.max($0.maxContactJump ?? 0, frameMaxJump)
            }
            $0.shortLivedContacts += newlyShortLived
            if let stall = longestDepartingStall, stall.frames > ($0.maxStallBeforeLift ?? -1) {
                $0.maxStallBeforeLift = stall.frames
                $0.stallAreaAtLift = stall.area
                $0.stallX = stall.x
                $0.stallY = stall.y
            }
        }
        // The snapshot, not `settings`: this runs on HIDThread.
        guard let context = contextHandle.context,
            context.injector.injectionSnapshot?.touchEnabled == true
        else {
            TouchPipelineProbe.note { $0.framesTouchDisabled += 1 }
            return
        }
        context.injector.injectTouch(contacts: contacts, settings: context.settings)
        // Skip the publish path entirely when no UI is observing — the
        // scratchpad sets `isPublishingEnabled` only while it is the
        // active tab and the app is frontmost.
        guard let manager else { return }
        let publisher = manager.liveTouch
        guard publisher.isPublishingEnabled else { return }
        // Throttle the live-contacts publish to ~30 Hz.  Always let the
        // "empty" frame through so a finger lift updates the UI promptly.
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - publisher.lastPublishTime
        if !contacts.isEmpty && elapsed < LiveTouchPublisher.publishInterval { return }
        publisher.lastPublishTime = now
        let source = ObjectIdentifier(context)
        DispatchQueue.main.async {
            publisher.source = source
            publisher.contacts = contacts
        }
    }

    private let padUI = PadUISentState()

    /// ExpressKeys, rings, and strips. `injectAux` runs inline: it reads
    /// `injectionSnapshot` and posts CGEvents, both safe here. The panes'
    /// state hops to main.
    func pad(_ aux: PadState) {
        ThreadContract.expectPenThread()
        guard let context = contextHandle.context else { return }
        context.injector.injectAux(pad: aux, settings: context.settings)
        // HID-thread gate: hop only when the keys or the touch flags
        // change. Ring scrubbing streams aux reports at ~100 Hz, but the
        // panes show only touch and release. Changes go to main even with
        // no pane watching, so a key released meanwhile never stays lit.
        let shown = PadUISummary(aux)
        guard padUI.changes(to: shown) else { return }
        Task { @MainActor [weak context] in
            guard let context else { return }
            Self.padOnMain(context: context, shown: shown)
        }
    }

    @MainActor
    private static func padOnMain(context: DeviceContext, shown: PadUISummary) {
        var buttons = context.liveButtons
        shown.apply(to: &buttons)
        if buttons != context.liveButtons { context.liveButtons = buttons }
    }

    private struct BatteryReading: Equatable {
        let context: ObjectIdentifier
        let percent: Int?
        let charging: Bool
    }
    private let lastBattery = OSAllocatedUnfairLock<BatteryReading?>(initialState: nil)

    /// A Bluetooth tablet or the wireless kit reported its battery. Some
    /// decoders report it with every report, so this hops to main only when
    /// the reading or the context changes. A nil percentage while charging
    /// means the level is unknown.
    func battery(percent: Int?, charging: Bool) {
        ThreadContract.expectPenThread()
        guard let context = contextHandle.context else { return }
        let reading = BatteryReading(
            context: ObjectIdentifier(context), percent: percent, charging: charging)
        let changed = lastBattery.withLock { last -> Bool in
            guard last != reading else { return false }
            last = reading
            return true
        }
        guard changed else { return }
        Task { @MainActor [weak manager, weak context] in
            guard let manager, let context else { return }
            Self.batteryOnMain(manager: manager, context: context, percent: percent, charging: charging)
        }
    }

    @MainActor
    private static func batteryOnMain(manager: TabletManager, context: DeviceContext, percent: Int?, charging: Bool) {
        context.applyBatteryReading(percent: percent, charging: charging)
        manager.updateDockBadge()
    }

    /// A wireless kit's tablet linked or slept.
    func wirelessLink(_ linked: Bool) {
        ThreadContract.expectPenThread()
        let context = contextHandle.context
        Task { @MainActor [weak context] in context?.wirelessLinked = linked }
    }

    /// Buttons on the KC-100 cordless mouse: a 4-byte report 0x01 from the
    /// mouse interface (usage page 0x01, seized). They go straight to the
    /// injector, so they click at the cursor without a position remap.
    func mouseButtons(_ mask: UInt8) {
        ThreadContract.expectPenThread()
        guard let context = contextHandle.context else { return }
        context.injector.injectMouseButtons(mask: mask, settings: context.settings)
    }

    private typealias DialActivity = (lastStep: [Double], lit: [Bool])
    /// When each dial last stepped, and whether the pane shows it turning.
    /// Written here, read by `watchDial` on main.
    private let dialActivity = OSAllocatedUnfairLock<DialActivity>(
        initialState: (lastStep: [0.0, 0.0], lit: [false, false]))

    /// A PTK-x70 dial stepped. `injectWheel` runs inline, like `injectAux`.
    func wheel(index: Int, delta: Int) {
        ThreadContract.expectPenThread()
        guard let context = contextHandle.context else { return }
        context.injector.injectWheel(index: index, delta: delta, settings: context.settings)
        // No hop while no pane is watching. Only the step that starts a
        // turn hops; later steps just move the time.
        guard index < 2, manager?.appIsFrontmost == true && manager?.infoViewVisible == true else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let starts = dialActivity.withLock { a -> Bool in
            a.lastStep[index] = now
            guard !a.lit[index] else { return false }
            a.lit[index] = true
            return true
        }
        guard starts else { return }
        Task { @MainActor [weak context, dialActivity] in
            guard let context else { return }
            await Self.watchDial(index, context: context, activity: dialActivity)
        }
    }

    /// Shows the dial turning until it has been still for a third of a second.
    @MainActor
    private static func watchDial(
        _ index: Int, context: DeviceContext, activity: OSAllocatedUnfairLock<DialActivity>
    ) async {
        context.dialsTurning[index] = true
        while true {
            try? await Task.sleep(for: .milliseconds(150))
            let still = activity.withLock { a -> Bool in
                guard ProcessInfo.processInfo.systemUptime - a.lastStep[index] > 0.35 else { return false }
                a.lit[index] = false
                return true
            }
            if still { break }
        }
        context.dialsTurning[index] = false
    }
}

/// What the Info and Buttons panes show from one pad report: keys, and
/// whether each ring and strip is touched, not where. Bits, so comparing
/// one per report allocates nothing.
private struct PadUISummary: Equatable, Sendable {
    /// Express keys in bits 0–15, bezel buttons from bit 16.
    let keys: UInt32
    /// Ring 1 and 2 touched, ring 1 and 2 buttons, strip 1 and 2 touched.
    let touch: UInt8

    init(_ aux: PadState) {
        var keys: UInt32 = 0
        for i in 0..<(16 + ControlTarget.bezelSlotCount) where aux.button(i) { keys |= 1 << i }
        self.keys = keys
        let ring1 = aux.rings.first, ring2 = aux.rings.dropFirst().first
        var touch: UInt8 = 0
        if ring1?.position != nil { touch |= 1 }
        if ring2?.position != nil { touch |= 2 }
        if ring1?.buttonDown == true { touch |= 4 }
        if ring2?.buttonDown == true { touch |= 8 }
        if aux.strips.first?.position != nil { touch |= 16 }
        if aux.strips.dropFirst().first?.position != nil { touch |= 32 }
        self.touch = touch
    }

    func apply(to buttons: inout LiveButtonState) {
        buttons.expressKeys = (0..<16).map { keys & (1 << $0) != 0 }
        buttons.bezelButtons = (16..<(16 + ControlTarget.bezelSlotCount)).map { keys & (1 << $0) != 0 }
        buttons.touchRingActive = touch & 1 != 0
        buttons.touchRing2Active = touch & 2 != 0
        buttons.touchRingButtonDown = touch & 4 != 0
        buttons.touchRing2ButtonDown = touch & 8 != 0
        buttons.touchStrip1Active = touch & 16 != 0
        buttons.touchStrip2Active = touch & 32 != 0
    }
}

/// The pad summary last sent to main, so unchanged reports aren't.
/// HIDThread-confined.
private final class PadUISentState: @unchecked Sendable {
    private var sent: PadUISummary?

    /// Whether `summary` differs from what was sent, recording it if so.
    func changes(to summary: PadUISummary) -> Bool {
        guard summary != sent else { return false }
        sent = summary
        return true
    }
}

/// Counts one tablet's reports on HIDThread, so live UI state updates about
/// 16 times a second without waking main for the reports in between.
/// HIDThread-confined.
private final class UIUpdateThrottle: @unchecked Sendable {
    /// Every 8th report: about 16 Hz at 133 Hz.
    private static let interval = 8
    private var count = 0

    func isDue() -> Bool {
        count += 1
        guard count >= Self.interval else { return false }
        count = 0
        return true
    }

    func reset() { count = 0 }
}
