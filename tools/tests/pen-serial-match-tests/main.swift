// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// Misread serials from a PTH-860 report: the real Pro Pen 2 serial with
// some 1-bits read as 0, tool code intact.

let proPen2: UInt16 = 0x0842
let proPen2Eraser: UInt16 = 0x084A
let real: UInt32 = 0x7180_BD4C

func match(_ serial: UInt32, _ code: UInt16, _ known: [(id: String, serial: UInt32?, toolCode: UInt16?)]) -> String? {
    PenSerialMatch.pen(forSerial: serial, toolCode: code, among: known)
}

let onePen: [(id: String, serial: UInt32?, toolCode: UInt16?)] = [
    ("0x7180BD4C", real, proPen2),
    ("eraser-0x7180BD4C", real, proPen2Eraser),
]

for misread: UInt32 in [0x7180_BD0C, 0x4180_2D4C, 0x7080_BC4C, 0x0080_0000, 0x7180_3D44, 0x0000_0008] {
    expect(match(misread, proPen2, onePen) == "0x7180BD4C",
           "misread \(String(misread, radix: 16)) matches the pen")
    expect(match(misread, proPen2Eraser, onePen) == "eraser-0x7180BD4C",
           "eraser misread \(String(misread, radix: 16)) matches the eraser end")
}

expect(match(real, proPen2, onePen) == nil, "the pen's own serial isn't a misread")
expect(match(0, proPen2, onePen) == nil, "no serial matches nothing")
expect(match(0x7180_BD4D, proPen2, onePen) == nil, "a serial with an extra bit is another pen")
expect(match(0x0280_0000, proPen2, onePen) == nil, "a serial with a bit the pen lacks is another pen")
expect(match(0x7180_BD0C, 0x0802, onePen) == nil, "another tool code is another pen")

let twoPens = onePen + [("0x1480A5B7", 0x1480_A5B7 as UInt32?, proPen2 as UInt16?)]
expect(match(0x0000_0004, proPen2, twoPens) == nil, "a misread both pens could give stays its own pen")
expect(match(0x7180_BD0C, proPen2, twoPens) == "0x7180BD4C", "a misread only one pen could give matches it")

let legacy: [(id: String, serial: UInt32?, toolCode: UInt16?)] = [("stylus", nil, nil), ("stylus-tc0x0842", 0, proPen2)]
expect(match(0x7180_BD0C, proPen2, legacy) == nil, "entries without a serial match nothing")

// The reporter's saved list: one pen and six misreads of it.
let saved: [(id: String, serial: UInt32?, toolCode: UInt16?)] =
    [0x7180_BD4C, 0x0000_0008, 0x4180_2D4C, 0x7080_BC4C, 0x0080_0000, 0x7180_3D44, 0x7180_BD0C].map {
        (String(format: "0x%08X", $0), $0, proPen2)
    }
expect(match(0x0000_0008, proPen2, saved) == "0x7180BD4C",
       "a misread inside several saved misreads matches the outermost pen")
let found = PenSerialMatch.misreads(among: saved)
expect(found.count == 6, "six saved misreads, found \(found.count)")
expect(found.values.allSatisfy { $0 == "0x7180BD4C" }, "every misread maps to the real pen")
expect(found["0x7180BD4C"] == nil, "the real pen stays")

// Misreads saved without the real pen: two outermost serials neither
// contains, so a misread inside both can't be attributed, and both stay.
let mirrors: [(id: String, serial: UInt32?, toolCode: UInt16?)] =
    [0x7180_BD0C, 0x7180_3D44, 0x0080_0000].map { (String(format: "0x%08X", $0), $0, proPen2) }
expect(PenSerialMatch.misreads(among: mirrors).isEmpty, "nothing attributable without the real pen")

// The real pen arrives later: every earlier misread goes.
let mirrorsThenReal = mirrors + [("0x7180BD4C", real, proPen2)]
expect(PenSerialMatch.misreads(among: mirrorsThenReal).count == 3, "the real pen resolves every mirror")

// Two real pens of one model whose serials share no subset relation stay.
expect(PenSerialMatch.misreads(among: twoPens).isEmpty, "distinct pens stay")

finish()
