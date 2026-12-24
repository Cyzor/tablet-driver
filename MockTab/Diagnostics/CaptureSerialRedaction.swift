// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation
import os

/// Swaps hardware serials in captured reports for stand-ins.
///
/// Captures get attached to public issues. Free of the capture types so the
/// checks can compile it.
enum CaptureSerialRedaction {

    /// Bytes that always hold a serial, little-endian, for one device and
    /// report ID.
    ///
    /// The ExpressKey Remote puts its serial on the wire twice: report 0x11
    /// carries the sending remote's at bytes 3–5, and report 0x10 — the
    /// receiver's pairing table — repeats one per 6-byte slot at j+4...6.
    /// Both are 24-bit LE. See `ExpressKeyRemoteDecoder` for the layout.
    ///
    /// Over Bluetooth, the Intuos Pro (2017) and the wireless Intuos repeat
    /// the last pen's in every report, with no pen near too, so a decoder may
    /// never announce it. See `IntuosV2Decoder+BT` for the layouts.
    ///
    /// Wacom's wireless kit names its tablet module in the receiver's status
    /// report and in the tablet's own over USB. A Quick Keys on a dongle or a
    /// Pen Display names itself at byte 10 of a status report and 12 of the rest.
    /// Both are 24-bit pieces here; `kind` is a report's byte 1, nil for any.
    private static func serialFields(productID: Int, reportID: UInt8, kind: UInt8?) -> [Range<Int>] {
        switch reportID {
        case 0x11 where productID == expressKeyRemoteProductID:
            return [3..<6]
        case 0x10 where productID == expressKeyRemoteProductID:
            return (0..<pairingSlotCount).map { slot in
                let base = slot * pairingSlotStride
                return base + 4..<base + 7
            }
        case 0x80 where intuosProProductIDs.contains(productID):
            return [99..<103]
        case 0x81 where wirelessIntuosProductIDs.contains(productID):
            return [33..<37]
        case 0x80 where productID == wirelessReceiverProductID:
            return [2..<5]
        case 0xC0 where wirelessKitProductIDs.contains(productID):
            return [5..<8]
        case 0x02 where productID == quickKeysDongleProductID && kind == nil:
            return [10..<18]
        case 0x02 where productID == quickKeysDongleProductID || (productID == penDisplay24ProductID && kind ?? 0 >= 0xF0):
            return kind == 0xF8 ? [10..<13, 13..<16] : [12..<15, 15..<18]
        default:
            return []
        }
    }

    /// Those bytes one by one, so the summary withholds their values.
    static func serialByteOffsets(productID: Int, reportID: UInt8) -> [Int] {
        serialFields(productID: productID, reportID: reportID, kind: nil).flatMap { Array($0) }
    }

    // MARK: - Stand-in serials

    /// A report's bytes with every hardware serial swapped for a stand-in.
    /// One device keeps one stand-in, matching across captures from the
    /// same Mac.
    static func redacted(_ bytes: [UInt8], productID: Int) -> [UInt8] {
        guard let reportID = bytes.first else { return bytes }
        var out = bytes
        let kind = out.count > 1 ? out[1] : 0
        for field in serialFields(productID: productID, reportID: reportID, kind: kind) where field.upperBound <= out.count {
            let serial = field.reversed().reduce(UInt32(0)) { $0 << 8 | UInt32(out[$1]) }
            // Keep empty slots readable as empty.
            guard serial != 0, !field.allSatisfy({ out[$0] == 0xFF }) else { continue }
            let decoy = field.count == 4 ? standIn(forPenSerial: serial) : standIn(for: serial, bits: 24)
            for (i, idx) in field.enumerated() {
                out[idx] = UInt8(truncatingIfNeeded: decoy >> (i * 8))
            }
        }
        let key = PositionKey(productID: productID, reportID: reportID)
        let (serials, known) = seen.withLock { ($0.penSerials, $0.positions[key] ?? []) }
        guard !serials.isEmpty else { return out }
        // A pen already in range when the capture starts never announces
        // itself, so look for it too, in whole bytes only: a short serial
        // matched anywhere rewrote ordinary fields.
        var positions = known
        for serial in serials.keys where serial > distinctiveSerialFloor {
            for offset in littleEndianOffsets(of: serial, in: out) {
                positions.insert(.littleEndian(offset))
            }
        }
        if positions != known {
            seen.withLock { [positions] in $0.positions[key, default: []].formUnion(positions) }
        }
        for position in positions {
            switch position {
            case .littleEndian(let offset):
                guard offset + 4 <= out.count, let decoy = serials[littleEndian(out, at: offset)]
                else { continue }
                for i in 0..<4 { out[offset + i] = UInt8(truncatingIfNeeded: decoy >> (i * 8)) }
            case .bigEndianBit(let bit):
                guard bit + 32 <= out.count * 8, let decoy = serials[readBits(out, at: bit)]
                else { continue }
                writeBits(&out, decoy, at: bit)
            }
        }
        return out
    }

    /// Note a pen's serial so `redacted` can swap it. A serial known before
    /// the capture starts has no report to place it; see `redacted`.
    static func noteToolEnter(serial: UInt32) {
        guard serial != 0, seen.withLock({ $0.penSerials[serial] }) == nil else { return }
        let decoy = standIn(for: serial, bits: 32)
        seen.withLock { $0.penSerials[serial] = decoy }
    }

    /// Note a pen's serial and where `report`, which announced it, carries
    /// it: whole bytes little-endian, or else big-endian from a bit offset.
    /// Later reports with this ID get swapped only there.
    static func noteToolEnter(serial: UInt32, in report: [UInt8], productID: Int) {
        guard serial != 0, let reportID = report.first else { return }
        noteToolEnter(serial: serial)
        var found = Set(littleEndianOffsets(of: serial, in: report).map { SerialPosition.littleEndian($0) })
        if found.isEmpty, serial > distinctiveSerialFloor {
            found = Set(bigEndianBitOffsets(of: serial, in: report).map { SerialPosition.bigEndianBit($0) })
        }
        guard !found.isEmpty else { return }
        let key = PositionKey(productID: productID, reportID: reportID)
        seen.withLock { [found] in $0.positions[key, default: []].formUnion(found) }
    }

    /// Bytes where a pen serial turned up in this device's reports with this
    /// ID, so the summary withholds their values.
    static func penSerialByteOffsets(productID: Int, reportID: UInt8) -> [Int] {
        let key = PositionKey(productID: productID, reportID: reportID)
        let positions = seen.withLock { $0.positions[key] ?? [] }
        return Set(positions.flatMap { position -> ClosedRange<Int> in
            switch position {
            case .littleEndian(let offset): return offset...(offset + 3)
            case .bigEndianBit(let bit): return (bit / 8)...((bit + 31) / 8)
            }
        }).sorted()
    }

    /// The stand-in a decoded log line prints for a pen serial.
    static func standIn(forPenSerial serial: UInt32) -> UInt32 {
        guard serial != 0 else { return 0 }
        return seen.withLock { $0.penSerials[serial] } ?? standIn(for: serial, bits: 32)
    }

    /// The stand-in a decoded log line prints for an ExpressKey Remote
    /// serial: the same one `redacted` puts in the report's bytes.
    static func standIn(forRemoteSerial serial: UInt32) -> UInt32 {
        guard serial != 0, serial != 0xFF_FFFF else { return serial }
        return standIn(for: serial, bits: 24)
    }

    /// Serials at or below this are too short to search for: they match
    /// ordinary fields, such as a hover distance of 63.
    private static let distinctiveSerialFloor: UInt32 = 0xFFFF

    /// Where a report carries a pen serial.
    private enum SerialPosition: Hashable {
        /// Four whole bytes from this offset, little-endian.
        case littleEndian(Int)
        /// 32 bits from this bit offset, big-endian.
        case bigEndianBit(Int)
    }

    private struct PositionKey: Hashable {
        let productID: Int
        let reportID: UInt8
    }

    private static func littleEndian(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }

    private static func littleEndianOffsets(of serial: UInt32, in bytes: [UInt8]) -> [Int] {
        guard bytes.count >= 5 else { return [] }
        return (1...(bytes.count - 4)).filter { littleEndian(bytes, at: $0) == serial }
    }

    private static func bigEndianBitOffsets(of serial: UInt32, in bytes: [UInt8]) -> [Int] {
        guard bytes.count >= 5 else { return [] }
        return (8...(bytes.count * 8 - 32)).filter { readBits(bytes, at: $0) == serial }
    }

    /// The 32 bits starting at `bit`, big-endian.
    private static func readBits(_ bytes: [UInt8], at bit: Int) -> UInt32 {
        let first = bit / 8
        var window: UInt64 = 0
        var i = 0
        while i < 5 {
            let index = first + i
            window = window << 8 | UInt64(index < bytes.count ? bytes[index] : 0)
            i += 1
        }
        return UInt32(truncatingIfNeeded: window >> (8 - bit % 8))
    }

    private static func writeBits(_ bytes: inout [UInt8], _ value: UInt32, at bit: Int) {
        for i in 0..<32 {
            let b = bit + i
            let mask = UInt8(1 << (7 - b % 8))
            if value >> (31 - i) & 1 == 1 { bytes[b / 8] |= mask } else { bytes[b / 8] &= ~mask }
        }
    }

    /// Never 0 or all-ones, which read as an empty slot.
    private static func standIn(for serial: UInt32, bits: Int) -> UInt32 {
        let mask: UInt32 = bits == 32 ? .max : (1 << bits) - 1
        let input = (0..<4).map { UInt8(truncatingIfNeeded: serial >> ($0 * 8)) } + [UInt8(bits)]
        let digest = Array(SHA256.hash(data: installSalt + Data(input)))
        var value = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } & mask
        if value == 0 || value == mask { value = 1 }
        return value
    }

    /// Created on first use.
    private static let installSalt: Data = {
        let key = "_captureFingerprintSalt"
        if let salt = UserDefaults.standard.data(forKey: key) { return salt }
        let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        UserDefaults.standard.set(salt, forKey: key)
        return salt
    }()

    private struct Seen {
        /// Each serial with its stand-in, hashed once.
        var penSerials: [UInt32: UInt32] = [:]
        /// Where each device's reports carry a pen serial, by report ID.
        var positions: [PositionKey: Set<SerialPosition>] = [:]
    }

    private static let seen = OSAllocatedUnfairLock(initialState: Seen())

    private static let expressKeyRemoteProductID = 0x0331
    /// PTH-460, 660, and 860. A capture may file a tablet under its USB or its
    /// Bluetooth ID.
    private static let intuosProProductIDs: Set<Int> = [
        0x0392, 0x0393, 0x03DC, 0x03DD, 0x0357, 0x0360, 0x0358, 0x0361,
    ]
    /// CTL-4100WL and 6100WL, likewise.
    private static let wirelessIntuosProductIDs: Set<Int> = [
        0x0376, 0x0377, 0x03C5, 0x03C6, 0x0378, 0x0379, 0x03C7, 0x03C8,
    ]
    private static let wirelessReceiverProductID = 0x0084
    /// Tablets that take the kit: Intuos5, Intuos Pro gen 1, the Bamboos after
    /// 2010, and the 2013 and 2015 Intuos.
    private static let wirelessKitProductIDs: Set<Int> = [
        0x0026, 0x0027, 0x0028, 0x0029, 0x002A, 0x0314, 0x0315, 0x0317, 0x00DD, 0x00DE, 0x00DF,
        0x0302, 0x0303, 0x030E, 0x0323, 0x033B, 0x033C, 0x033D, 0x033E,
    ]
    private static let quickKeysDongleProductID = 0x5203
    private static let penDisplay24ProductID = 0x520D
    private static let pairingSlotCount = 5
    private static let pairingSlotStride = 6
}
