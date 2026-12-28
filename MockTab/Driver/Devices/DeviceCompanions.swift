// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import TabletKit

/// Accessories folded into a pen tablet's window while both are connected:
/// the vendor companions `VendorDeviceRegistry` knows (Quick Keys), plus the
/// ExpressKey Remote, which works with any Wacom pen tablet. With several,
/// the remote joins the tablet sharing its USB hub (the Cintiq 27QHD's
/// built-in receiver), else the lowest product ID so its home doesn't move.
@MainActor
enum DeviceCompanions {
    nonisolated static let expressKeyRemoteProductID = 0x0331

    static func connectedCompanion(forProductID productID: Int, connectedProductIDs: [Int]) -> Int? {
        if let vendor = VendorDeviceRegistry.connectedCompanion(
            forProductID: productID, connectedProductIDs: connectedProductIDs) {
            return vendor
        }
        guard connectedProductIDs.contains(expressKeyRemoteProductID),
              remoteOwner(connectedProductIDs) == productID
        else { return nil }
        return expressKeyRemoteProductID
    }

    /// Whether a tablet can be used with `companionID`, connected or not.
    nonisolated static func canPair(_ companionID: Int, withTablet productID: Int) -> Bool {
        companionID == expressKeyRemoteProductID
            ? (WacomDeviceRegistry.spec(for: productID)?.maxX ?? 0) > 0
            : VendorDeviceRegistry.profile(forProductID: productID)?.companions.contains(companionID) == true
    }

    static func isConnectedCompanion(productID: Int, connectedProductIDs: [Int]) -> Bool {
        connectedCompanionOwner(forProductID: productID, connectedProductIDs: connectedProductIDs) != nil
    }

    static func connectedCompanionOwner(forProductID productID: Int, connectedProductIDs: [Int]) -> Int? {
        if productID == expressKeyRemoteProductID {
            // Away, a remembered remote keeps a window of its own.
            return connectedProductIDs.contains(productID) ? remoteOwner(connectedProductIDs) : nil
        }
        return VendorDeviceRegistry.connectedCompanionOwner(
            forProductID: productID, connectedProductIDs: connectedProductIDs)
    }

    private static func remoteOwner(_ connectedProductIDs: [Int]) -> Int? {
        let tablets = connectedProductIDs
            .filter { (WacomDeviceRegistry.spec(for: $0)?.maxX ?? 0) > 0 }
        let contexts = TabletManager.shared.contexts
        if let hub = contexts[expressKeyRemoteProductID].flatMap({ parentHub($0.locationID) }),
           let owner = tablets
               .filter({ contexts[$0].flatMap { parentHub($0.locationID) } == hub })
               .min()
        {
            return owner
        }
        return tablets.min()
    }

    /// The hub a USB location ID hangs off, or nil on a root port. Each
    /// nibble below the bus byte is one tier; the deepest nonzero one is the
    /// device's own port.
    nonisolated static func parentHub(_ locationID: Int) -> Int? {
        var shift = 0
        while shift < 24, (locationID >> shift) & 0xF == 0 { shift += 4 }
        guard shift < 20 else { return nil }
        return locationID & ~(0xF << shift)
    }
}
