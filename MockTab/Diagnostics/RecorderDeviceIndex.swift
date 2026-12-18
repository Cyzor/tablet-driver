// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

/// The recording's device numbers, by interface. Each entry holds its
/// interface weakly: an unplugged interface is freed, and a new one at the
/// same address must not inherit the old one's number and name.
struct RecorderDeviceIndex {
    private struct Entry {
        weak var interface: AnyObject?
        let index: UInt8
    }
    private var entries: [ObjectIdentifier: Entry] = [:]

    /// The interface's number, or nil if it has none yet.
    func index(of interface: AnyObject) -> UInt8? {
        guard let entry = entries[ObjectIdentifier(interface)], entry.interface === interface else { return nil }
        return entry.index
    }

    /// Replaces any entry a freed interface left at the same address.
    mutating func set(_ index: UInt8, for interface: AnyObject) {
        entries[ObjectIdentifier(interface)] = Entry(interface: interface, index: index)
    }
}
