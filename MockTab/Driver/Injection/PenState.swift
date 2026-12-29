// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The pen's state decisions, apart from the events they lead to: the
/// injector asks, then posts. Value fields only, so a pen report never
/// allocates, and free of AppKit and TabletKit so the checks in
/// tools/tests/pen-state-tests can compile it.
///
/// The injector owns the only instance and uses it on the pen thread.
/// Every field is `private(set)`: only these methods change it.
struct PenState {
    /// What a decision needs from one pen report.
    struct Sample {
        var inRange: Bool
        /// A frame from the edge of range (`TabletPoint.weakSignal`).
        var weak: Bool
        var eraser: Bool
        /// Raw pressure, before any curve: hover reads exactly 0.
        var rawPressure: Int
        /// The larger of the two tilts, each -1...1.
        var tilt: Double
        /// Tablet counts.
        var x: Int
        var y: Int
        /// Uptime of the report.
        var time: Double
    }

    // MARK: Range

    /// The pen is in range. The injector's `lastProximity` reads this and
    /// sets it through `setInRange`, mirroring it for main.
    private(set) var inRange = false
    /// The eraser end is in use. The injector's `activeToolIsEraser` reads
    /// this and sets it through `setEraser`, mirroring it for main.
    private(set) var eraser = false

    mutating func setInRange(_ value: Bool) { inRange = value }
    mutating func setEraser(_ value: Bool) { eraser = value }
    /// The end the reports named at entry or the last flip, apart from
    /// `eraser`, which a tool identity or a barrel Eraser can also set.
    private var lastEraserMode = false

    enum RangeChange: Equatable {
        case none
        /// The pen comes into range with this end.
        case enter(eraser: Bool)
        /// The reports say the pen left.
        case leave
        /// The pen turned over in range, to this end.
        case flipEnd(toEraser: Bool)
    }

    /// Range and end changes for one report, and the touch gate. Decides
    /// only: the injector posts, then writes `inRange` and `eraser` through
    /// its accessors. On `.leave`, `leaveRange` follows.
    mutating func applyRange(_ sample: Sample, rawTipDown: Bool, now: Double) -> RangeChange {
        var change = RangeChange.none
        if sample.inRange != inRange {
            guard sample.inRange else { return .leave }
            lastEraserMode = sample.eraser
            proximityConfirmStartTime = now
            change = .enter(eraser: sample.eraser)
        } else if sample.inRange && sample.eraser != lastEraserMode {
            lastEraserMode = sample.eraser
            // The reports name the end now; a held barrel Eraser re-asserts it.
            barrelEraserActive = false
            change = .flipEnd(toEraser: sample.eraser)
        }
        // Checked every report, so a hover that outlasts the hold-off is
        // confirmed then.
        if sample.inRange, !touchPenConfirmedBusy,
            rawTipDown || now - proximityConfirmStartTime >= Self.touchBusyHoldOff
        {
            touchPenConfirmedBusy = true
            touchPenBusyConfirmedAt = now
            touchPenBusyHadTipSinceConfirmed = rawTipDown
        }
        // Any tip contact marks the episode as real pen use; see
        // `InputInjector.staleBusyTimeout`.
        if touchPenConfirmedBusy, rawTipDown {
            touchPenBusyHadTipSinceConfirmed = true
        }
        return change
    }

    /// Clears the end and the touch gate as the pen leaves, and starts touch's
    /// grace window (`InputInjector.touchArbitrationGrace`) if the pen was
    /// busy, so a stray finger as the pen lifts isn't taken as touch input.
    mutating func leaveRange(now: Double) {
        lastEraserMode = false
        barrelEraserActive = false
        if touchPenConfirmedBusy {
            penProximityExitTime = now
        }
        touchPenConfirmedBusy = false
        touchPenBusyConfirmedAt = 0
        touchPenBusyHadTipSinceConfirmed = false
    }

    // MARK: Tip

    /// The tip is down, after the release debounce.
    private(set) var lastTipDown = false
    /// The current contact posted no mouse down, so it posts no drag or
    /// mouse up either: the tip set to None, Click Lock holding or ending,
    /// Pan View, or a Require Contact action firing instead.
    private(set) var tipClickSwallowed = false

    mutating func setTip(down: Bool) { lastTipDown = down }

    /// What the tip's binding does with a contact, as far as these decisions
    /// care.
    enum TipBinding: Equatable { case click, clickLock, none }

    enum TipContact: Equatable {
        /// A held Require Contact button's action fired in place of the click.
        case swallowForContactAction
        /// Pan View grabs the canvas: no click, until the lift, even if the
        /// pan ends first.
        case swallowForPanView
        /// The tip is set to Click Lock and the lock holds: this contact ends it.
        case endClickLock
        /// Click Lock already holds the left button: move without clicking.
        case swallowWhileClickLocked
        /// The tip is set to None: move without clicking.
        case swallowNoClick
        /// A real press; a tip set to Click Lock starts the lock with it.
        case press(startsClickLock: Bool)
    }

    /// Decides a tip contact, in priority order. Each contact decides afresh:
    /// a swallow left from an earlier contact would swallow this one's
    /// release.
    mutating func tipContact(
        _ binding: TipBinding, firedContactAction: Bool, panning: Bool, clickLocked: Bool
    ) -> TipContact {
        let decision: TipContact =
            if firedContactAction { .swallowForContactAction }
            else if panning { .swallowForPanView }
            else if binding == .clickLock && clickLocked { .endClickLock }
            else if clickLocked { .swallowWhileClickLocked }
            else if binding == .none { .swallowNoClick }
            else { .press(startsClickLock: binding == .clickLock) }
        if case .press = decision { tipClickSwallowed = false } else { tipClickSwallowed = true }
        return decision
    }

    enum TipLift: Equatable {
        /// The contact posted no press, so the lift posts no release.
        case swallowed
        /// The tip started Click Lock: the button stays down, and hover drags.
        case keepClickLock
        case release
    }

    /// Decides a tip lift, ending any swallow.
    mutating func tipLift(clickLocked: Bool) -> TipLift {
        if tipClickSwallowed {
            tipClickSwallowed = false
            return .swallowed
        }
        return clickLocked ? .keepClickLock : .release
    }

    /// Click Lock ended: a tip still down from starting the lock must not
    /// post a second up.
    mutating func clickLockReleased() {
        if lastTipDown { tipClickSwallowed = true }
    }

    // MARK: Barrel

    /// A barrel button. Bit 0 of the masks below is button 1.
    enum Slot: CaseIterable {
        case one, two, three
        /// Mice only.
        case four, five

        var bit: UInt8 {
            switch self {
            case .one: 1
            case .two: 2
            case .three: 4
            case .four: 8
            case .five: 16
            }
        }

        /// Counted from 1, as the Buttons pane counts them.
        var number: Int { bit.trailingZeroBitCount + 1 }
    }

    // Named fields, not a collection: cheaper at 133 Hz and readable in a debugger.
    private(set) var lastButton1Down = false
    private(set) var lastButton2Down = false
    private(set) var lastButton3Down = false
    private(set) var lastButton4Down = false
    private(set) var lastButton5Down = false
    /// Require Contact: barrel buttons held with their action deferred until
    /// tip contact.
    private(set) var contactDeferredButtons: UInt8 = 0
    /// The deferred buttons whose action fired on contact; the tip's lift
    /// releases them.
    private(set) var contactFiredButtons: UInt8 = 0
    /// Barrel buttons set to Eraser, held.
    private(set) var barrelEraserButtons: UInt8 = 0
    /// True while those buttons have the pen announced as its eraser end.
    private(set) var barrelEraserActive = false

    var anyButtonDown: Bool {
        lastButton1Down || lastButton2Down || lastButton3Down || lastButton4Down || lastButton5Down
    }

    func isDown(_ slot: Slot) -> Bool {
        switch slot {
        case .one: lastButton1Down
        case .two: lastButton2Down
        case .three: lastButton3Down
        case .four: lastButton4Down
        case .five: lastButton5Down
        }
    }

    mutating func setButton(_ slot: Slot, _ down: Bool) {
        switch slot {
        case .one: lastButton1Down = down
        case .two: lastButton2Down = down
        case .three: lastButton3Down = down
        case .four: lastButton4Down = down
        case .five: lastButton5Down = down
        }
    }

    /// Records a button's state from a report; true if it changed. The
    /// injector dispatches after this, so the quiescence check sees the new
    /// state.
    mutating func updateBarrel(_ slot: Slot, down: Bool) -> Bool {
        guard down != isDown(slot) else { return false }
        setButton(slot, down)
        return true
    }

    enum BarrelRoute: Equatable {
        /// An Eraser binding: switch ends instead of clicking; see `syncBarrelEraser`.
        case eraserSwitch
        /// A Require Contact press while hovering: tip contact fires it.
        case deferUntilContact
        /// The release of a deferred press that contact never fired.
        case nothingToRelease
        /// The release of a deferred press that contact fired: release its contact action.
        case releaseContactAction
        case fire
    }

    /// Routes a barrel edge, given the binding it pressed with. A mouse
    /// tool's buttons never switch ends or wait for contact.
    mutating func route(
        _ slot: Slot, down: Bool, isEraserBinding: Bool, requiresContact: Bool
    ) -> BarrelRoute {
        if !toolIsMouse, down ? isEraserBinding : barrelEraserButtons & slot.bit != 0 {
            if down { barrelEraserButtons |= slot.bit } else { barrelEraserButtons &= ~slot.bit }
            return .eraserSwitch
        }
        if down {
            if !lastTipDown, !toolIsMouse, requiresContact {
                contactDeferredButtons |= slot.bit
                return .deferUntilContact
            }
        } else if contactDeferredButtons & slot.bit != 0 {
            contactDeferredButtons &= ~slot.bit
            guard contactFiredButtons & slot.bit != 0 else { return .nothingToRelease }
            contactFiredButtons &= ~slot.bit
            return .releaseContactAction
        }
        return .fire
    }

    /// Tip contact: the deferred buttons not yet fired, now marked fired.
    mutating func takeContactPending() -> UInt8 {
        let pending = contactDeferredButtons & ~contactFiredButtons
        contactFiredButtons |= pending
        return pending
    }

    /// Tip lift: the buttons contact fired, to release. They stay deferred,
    /// so the next contact fires them again.
    mutating func takeContactFired() -> UInt8 {
        let fired = contactFiredButtons
        contactFiredButtons = 0
        return fired
    }

    enum BarrelEraserSync: Equatable {
        case none
        /// Leave as the current end and re-enter as this one.
        case swap(toEraser: Bool)
    }

    /// The pen is announced as its eraser end while a barrel Eraser is held,
    /// and as the pen once none is. Waits out a stroke so it keeps its tool.
    /// Checked every hovering report, so a late tool identity that resets
    /// the end is switched back. The injector posts, then writes `eraser`.
    mutating func syncBarrelEraser() -> BarrelEraserSync {
        let toEraser = barrelEraserButtons != 0 && !eraser
        let toPen = barrelEraserButtons == 0 && barrelEraserActive
        guard inRange, !lastTipDown, toEraser || toPen else { return .none }
        barrelEraserActive = toEraser
        return .swap(toEraser: toEraser)
    }

    /// Clears the deferrals and the barrel Eraser once exit has released
    /// every button.
    mutating func clearButtonDeferrals() {
        contactDeferredButtons = 0
        contactFiredButtons = 0
        barrelEraserButtons = 0
    }

    // MARK: Tool and front app

    /// The current tool's code, for proximity events and identification.
    private(set) var toolCode: UInt16 = 0x0802
    /// Serial number of the current tool, or 0 if unavailable. Proximity
    /// events carry it so apps key per-tool brush memory on the right
    /// identity.
    private(set) var toolSerial: UInt32 = 0
    /// The current tool is a cordless mouse. Tip contact follows its first
    /// button instead of pressure, while that button is set to Left Click;
    /// it isn't recorded as a barrel button then.
    private(set) var toolIsMouse = false
    /// The front app changed mid-stroke, so the pen's proximity still has to
    /// reach it; sent at tip-up.
    private(set) var proximityOwedToFrontApp = false

    /// The re-announce went out, so nothing is owed.
    mutating func reannounced() { proximityOwedToFrontApp = false }

    /// Whether an identity names another tool than the current one, by code
    /// or serial. A new tool in range leaves as the old one and re-enters:
    /// apps read capabilities such as rotation only from proximity.
    func isNewTool(code: UInt16, serial: UInt32) -> Bool {
        code != toolCode || serial != toolSerial
    }

    /// Whether an identity means another pen took over, so what the last one
    /// held must let go. Over Bluetooth, an Art Pen can be known by its twist
    /// alone, with no serial, until its identity comes and names the same pen.
    func isAnotherPen(code: UInt16, isArtPen: (UInt16) -> Bool) -> Bool {
        guard code != toolCode else { return false }
        return !(toolSerial == 0 && isArtPen(toolCode) && isArtPen(code))
    }

    /// Takes on a tool's identity. The eraser end goes through the injector's
    /// `activeToolIsEraser`, which mirrors it for main.
    mutating func setTool(code: UInt16, serial: UInt32, isMouse: Bool) {
        toolCode = code
        toolSerial = serial
        toolIsMouse = isMouse
    }

    enum FrontAppAction: Equatable {
        case nothing
        /// Leave and re-enter in place, so the new front app sees the pen.
        case reannounce
        /// Mid-stroke: the stroke's own app keeps it, so re-announce at the lift.
        case oweUntilLift
    }

    /// Proximity goes to the frontmost app, so one brought forward with the
    /// pen already in range never saw it arrive, and paints the pen as a
    /// mouse, or with the other end's brush, until it leaves and returns.
    mutating func frontAppChanged(tipDown: Bool) -> FrontAppAction {
        guard inRange, !toolIsMouse else { return .nothing }
        guard tipDown else { return .reannounce }
        proximityOwedToFrontApp = true
        return .oweUntilLift
    }

    // MARK: Exit

    /// The first of the exit's state changes: an exit owes the front app
    /// nothing.
    mutating func beginExit() {
        proximityOwedToFrontApp = false
    }

    enum TipExit: Equatable {
        case none
        /// The contact posted no mouse down, so its up goes unposted too.
        case swallowed
        /// Post the tip's mouse up.
        case release
    }

    /// The tip at exit, which leaves it up.
    mutating func releaseTipForExit() -> TipExit {
        guard lastTipDown else { return .none }
        lastTipDown = false
        guard tipClickSwallowed else { return .release }
        tipClickSwallowed = false
        return .swallowed
    }

    enum ButtonExit: Equatable {
        case none
        /// Release the binding.
        case dispatchUp
    }

    /// A barrel button at exit, which leaves it up.
    mutating func releaseForExit(_ slot: Slot) -> ButtonExit {
        guard isDown(slot) else { return .none }
        setButton(slot, false)
        return .dispatchUp
    }

    // MARK: Touch gate

    /// How long proximity must last before touch treats the pen as in use:
    /// longer than the measured flap bursts, too short to notice. Tip contact
    /// skips it.
    static let touchBusyHoldOff = 0.15

    /// The pen touched down or stayed in range past `touchBusyHoldOff`. Touch
    /// arbitration gates on this, not raw `inRange`: Bluetooth proximity
    /// flaps in 5–45 ms bursts while the pen is just held near the tablet,
    /// which would block touch almost constantly.
    private(set) var touchPenConfirmedBusy = false
    /// When the current proximity session began, for measuring
    /// `touchBusyHoldOff` against.
    private var proximityConfirmStartTime = 0.0
    /// When `touchPenConfirmedBusy` most recently flipped true.
    private(set) var touchPenBusyConfirmedAt = 0.0
    /// The pen has touched down since this busy episode began; see
    /// `InputInjector.staleBusyTimeout`.
    private(set) var touchPenBusyHadTipSinceConfirmed = false
    /// When a busy pen last left range. Touch waits a brief grace window
    /// after, so a finger landing as the pen lifts isn't taken as input.
    private(set) var penProximityExitTime = 0.0

    // MARK: Flat eraser

    /// How far under the flat limit the tilt must fall before the eraser
    /// counts again.
    static let eraserFlatRelease = 0.05

    /// Whether the eraser end is being ignored as flat.
    private(set) var flatEraserIgnored = false

    /// Whether `sample` comes from a hovering eraser end lying flat, held for
    /// typing or turning over rather than erasing. Tilt must reach `limit` to
    /// count, then fall `eraserFlatRelease` under it to count again; contact
    /// always counts. A `limit` of 1 or more turns this off. Weak frames keep
    /// the decision as it stands.
    mutating func isFlatEraser(_ sample: Sample, limit: Double) -> Bool {
        guard limit < 1 else { return false }
        if !sample.weak {
            if sample.inRange && sample.eraser && sample.rawPressure == 0 {
                flatEraserIgnored = sample.tilt >= (flatEraserIgnored ? limit - Self.eraserFlatRelease : limit)
            } else {
                flatEraserIgnored = false
            }
        }
        return flatEraserIgnored
    }

    // MARK: Weak signal

    /// Weak frames alone keep the pen in range this long at most: sparse
    /// ones can trickle in after the pen has gone.
    static let weakSignalLimit = 1.0

    /// A pen without an eraser end that the tablet senses continuously, but
    /// never calls in range, is the pen hovering a little too high: a CTL-x100
    /// kept up such a stream at its full rate for 19 s while the cursor sat
    /// still. Weak frames no more than `weakStreamGap` apart for
    /// `weakStreamSpan`, having moved `weakStreamTravel` tablet counts, bring
    /// that pen in, and keep it in while they last. Pens with an eraser keep
    /// `weakSignalLimit`: a sideways one sends weak streams that lead astray.
    static let weakStreamGap = 0.03
    static let weakStreamSpan = 0.15
    static let weakStreamTravel = 100

    /// Uptime of the last report with the pen fully in range.
    private(set) var lastStrongAt = 0.0
    private var weakStreamSince = 0.0
    private var lastWeakAt = 0.0
    /// Path traveled by the stream, counting only steps a pen could take:
    /// the jump to where a stream resumes doesn't count.
    private var weakStreamLast = (x: 0, y: 0)
    private var weakStreamTraveled = 0

    /// Tracks the run of weak frames, given one; true once the run has lasted
    /// `weakStreamSpan` and moved `weakStreamTravel`. Steps over `maxStep`
    /// add no travel. Whether the pen lacks an eraser end is the caller's
    /// check.
    mutating func noteWeakStream(_ sample: Sample, maxStep: Int) -> Bool {
        if sample.time - lastWeakAt > Self.weakStreamGap {
            weakStreamSince = sample.time
            weakStreamTraveled = 0
        } else {
            let step = Swift.max(abs(sample.x - weakStreamLast.x), abs(sample.y - weakStreamLast.y))
            if step <= maxStep { weakStreamTraveled += step }
        }
        weakStreamLast = (sample.x, sample.y)
        lastWeakAt = sample.time
        return sample.time - weakStreamSince >= Self.weakStreamSpan
            && weakStreamTraveled >= Self.weakStreamTravel
    }

    enum Admission: Equatable {
        /// A weak frame with the pen out: ignore it.
        case outOfRange
        case proceed
        /// Weak frames only, for longer than `weakSignalLimit`: the pen has left.
        case leaveWeakOnly
    }

    /// Whether a report goes on. A weak frame follows a pen already in, for
    /// `weakSignalLimit` at most, unless it's part of a steady stream, which
    /// also brings the pen in.
    mutating func admit(_ sample: Sample, steadyStream: Bool) -> Admission {
        if sample.weak && !steadyStream && !inRange { return .outOfRange }
        if sample.inRange && (!sample.weak || steadyStream) { lastStrongAt = sample.time }
        if sample.weak && sample.time - lastStrongAt > Self.weakSignalLimit { return .leaveWeakOnly }
        return .proceed
    }
}
