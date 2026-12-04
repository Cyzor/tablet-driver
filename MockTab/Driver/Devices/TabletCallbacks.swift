// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import os

/// One tablet session's callbacks. Each method runs on HIDThread, where
/// `SessionDriver` delivers the tablet's reports, and hops to main only for
/// the panes' state.
final class TabletCallbacks: @unchecked Sendable {  // HIDThread-confined, like the handle
    private let contextHandle: DriverContextHandle
    private weak var manager: TabletManager?

    init(contextHandle: DriverContextHandle, manager: TabletManager) {
        self.contextHandle = contextHandle
        self.manager = manager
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
}
