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

    init(contextHandle: DriverContextHandle, manager: TabletManager, device: IOHIDDevice) {
        self.contextHandle = contextHandle
        self.manager = manager
        self.device = device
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
