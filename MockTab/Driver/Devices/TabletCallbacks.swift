// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// One tablet session's callbacks. Each method runs on HIDThread, where
/// `SessionDriver` delivers the tablet's reports, and hops to main only for
/// the panes' state.
final class TabletCallbacks: @unchecked Sendable {  // HIDThread-confined, like the handle
    private let contextHandle: DriverContextHandle

    init(contextHandle: DriverContextHandle) {
        self.contextHandle = contextHandle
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
