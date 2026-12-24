// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Combine
import Foundation

extension TabletSettings {
    /// Sends before each change to these settings, or to those of the pen in use.
    var changesIncludingPen: some Publisher<Void, Never> {
        objectWillChange.merge(with: $activeTool.map(\.objectWillChange).switchToLatest())
    }
}

extension Publisher where Failure == Never {
    /// Sends once on the main run loop's next turn in its default mode, however
    /// many values arrive before it. A profile or app switch sets about 80
    /// settings, and each announces itself before its new value is in place. It
    /// sends nothing while a slider or a menu tracks the mouse, or while an
    /// alert is open.
    ///
    /// Every value still queues a delivery, and the first one to run stands for
    /// them all, so a delivery that never runs can't block later changes.
    func oncePerRunLoopTurn() -> some Publisher<Void, Never> {
        Deferred {
            var hasChanged = false
            return map { _ in hasChanged = true }
                .receive(on: RunLoop.main)
                .filter { hasChanged }
                .map { hasChanged = false }
        }
    }
}
