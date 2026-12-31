// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

// The little DeviceRegistry.swift asks of the rest of the app.

enum TabletManager {
    static func deviceName(forProductID id: Int, vendorID: Int = 0, productString: String? = nil) -> String {
        "Tablet \(id)"
    }
}

@MainActor
final class ToolSettings {}

@MainActor
final class TabletSettings {
    func toolSettings(forID id: String, isMouse: Bool) -> ToolSettings { ToolSettings() }
}
