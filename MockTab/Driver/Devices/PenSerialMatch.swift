// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

/// Recognizes a misread pen serial as the known pen it came from.
///
/// An Intuos Pro tablet sometimes reports a pen's serial with some 1-bits
/// read as 0 while the tool code stays intact, in frames it still marks as
/// good. Taken at face value, each misread adds another copy of the pen to
/// the Devices pane, with its own settings.
///
/// Free of `DeviceRegistry` so `tools/tests/pen-serial-match-tests/` can
/// run it without the registry's `UserDefaults`.
enum PenSerialMatch {
    typealias Pen<ID> = (id: ID, serial: UInt32?, toolCode: UInt16?)

    /// The known pen `serial` reads as with bits lost, or nil. Matches need
    /// the same tool code, so a tip never matches an eraser end. Misreads
    /// saved earlier contain it too, so only the outermost serials count;
    /// two or more of those match nothing, since the misread can't be
    /// attributed.
    static func pen<ID>(forSerial serial: UInt32, toolCode: UInt16, among known: [Pen<ID>]) -> ID? {
        guard serial != 0 else { return nil }
        let containing = known.compactMap { pen -> (id: ID, serial: UInt32)? in
            guard pen.toolCode == toolCode, let full = pen.serial,
                full != serial, contains(full, serial)
            else { return nil }
            return (pen.id, full)
        }
        let outermost = containing.filter { pen in
            !containing.contains { $0.serial != pen.serial && contains($0.serial, pen.serial) }
        }
        return outermost.count == 1 ? outermost[0].id : nil
    }

    /// Saved pens that are misreads of another saved pen, each mapped to
    /// that pen.
    static func misreads<ID: Hashable>(among known: [Pen<ID>]) -> [ID: ID] {
        var found: [ID: ID] = [:]
        for pen in known {
            guard let serial = pen.serial, let code = pen.toolCode,
                let full = self.pen(forSerial: serial, toolCode: code, among: known)
            else { continue }
            found[pen.id] = full
        }
        return found
    }

    private static func contains(_ full: UInt32, _ part: UInt32) -> Bool { full & part == part }
}
