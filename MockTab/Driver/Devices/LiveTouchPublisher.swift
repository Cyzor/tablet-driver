// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Combine
import Foundation
import os
import TabletKit

/// Standalone publisher for live touch contacts.  Kept off `TabletManager`
/// so the ~30 Hz touch stream invalidates only views that explicitly observe
/// this object, not every view that observes `TabletManager`.
///
/// `isPublishingEnabled` is on while the Info pane's touch gauge shows.
/// Otherwise, or with the app inactive, the HID-thread closure skips both
/// the throttle bookkeeping and the main-thread dispatch entirely.
final class LiveTouchPublisher: ObservableObject, @unchecked Sendable {  // split as each property notes
    @MainActor @Published var contacts: [TouchContact] = []
    /// The tablet `contacts` came from, set just before them, so a view for
    /// another tablet can ignore them.
    @MainActor var source: ObjectIdentifier?

    /// HID-thread reads, main-thread writes, behind a lock.
    var isPublishingEnabled: Bool {
        get { _isPublishingEnabled.withLock { $0 } }
        set { _isPublishingEnabled.withLock { $0 = newValue } }
    }
    private let _isPublishingEnabled = OSAllocatedUnfairLock(initialState: false)

    /// The views showing touch right now. Publishing runs while there is at
    /// least one, so a view that leaves can't switch the stream off under
    /// another that has just appeared.
    @MainActor private var viewers: Set<UUID> = []

    @MainActor func setShowing(_ showing: Bool, for viewer: UUID) {
        if showing { viewers.insert(viewer) } else { viewers.remove(viewer) }
        // Clear lingering contacts on the way out so no view paints a stale
        // snapshot when one shows again.
        if viewers.isEmpty && isPublishingEnabled { contacts = [] }
        isPublishingEnabled = !viewers.isEmpty
    }

    /// HID-thread-only.  Last time the throttle let a publish through.
    /// Lives here (rather than on `TabletManager`, which is `@MainActor`)
    /// so the cross-thread read/write is no longer a concurrency violation.
    /// 8-byte loads/stores are atomic on aarch64; a torn read is impossible.
    nonisolated(unsafe) var lastPublishTime: TimeInterval = 0

    /// Throttle target: ~30 Hz.  HID delivers touch at ~100 Hz under load,
    /// and even after `isPublishingEnabled` gates inactive consumers, the
    /// active scratchpad doesn't benefit from canvas redraws faster than this.
    static let publishInterval: TimeInterval = 1.0 / 30.0
}

/// Manages IOHIDManager lifecycle, per-device contexts, and proximity-based
/// activation for multi-tablet support.
///
/// Each connected tablet gets its own `DeviceContext` (settings, injector,
/// driver).  Only the *active* context posts CGEvents — activation happens
/// automatically when a pen enters proximity on a given tablet.
///
/// `@MainActor` for this class's own observable state. Injection is **not**
/// main-thread work: IOHIDManager runs on HIDThread, and the active injector's
/// `inject()` is called inline there, reading only `injectionSnapshot`. Main
/// owns device lifecycle and UI, reached via a gated `Task { @MainActor }` so
/// ordinary in-proximity reports allocate none. When main needs an injector
/// to act, as on a context switch, it sends the work to HIDThread. See "Two
/// Threads" in `Architecture.md`.
