// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

// What the settings sources take from the driver.

import Foundation
import TabletKit

@MainActor final class DeviceRegistry {
    static let shared = DeviceRegistry()
    func settingsPrefix(for key: DeviceInstanceKey) -> String { DeviceInstanceClaims.prefix(productID: key.productID) }
    func reloadKnownTablets() {}
}

extension TabletSpec {
    var hasStripToggles: Bool { false }
}
