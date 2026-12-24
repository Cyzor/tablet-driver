// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// Misread serials like those a PTH-860 sends: the pen's own with some 1-bits
// read as 0, tool code intact. The serials are made up.

let proPen2: UInt16 = 0x0842
let proPen2Eraser: UInt16 = 0x084A
let real: UInt32 = 0x2B90_7718

func match(_ serial: UInt32, _ code: UInt16, _ known: [(id: String, serial: UInt32?, toolCode: UInt16?)]) -> String? {
    PenSerialMatch.pen(forSerial: serial, toolCode: code, among: known)
}

let onePen: [(id: String, serial: UInt32?, toolCode: UInt16?)] = [
    ("0x2B907718", real, proPen2),
    ("eraser-0x2B907718", real, proPen2Eraser),
]

for misread: UInt32 in [0x2B90_7708, 0x2A90_7410, 0x2980_7718, 0x0000_4000, 0x2B90_5710, 0x0000_2000] {
    expect(match(misread, proPen2, onePen) == "0x2B907718",
           "misread \(String(misread, radix: 16)) matches the pen")
    expect(match(misread, proPen2Eraser, onePen) == "eraser-0x2B907718",
           "eraser misread \(String(misread, radix: 16)) matches the eraser end")
}

expect(match(real, proPen2, onePen) == nil, "the pen's own serial isn't a misread")
expect(match(0, proPen2, onePen) == nil, "no serial matches nothing")
expect(match(0x2B98_7718, proPen2, onePen) == nil, "a serial with an extra bit is another pen")
expect(match(0x0000_4020, proPen2, onePen) == nil, "a serial with a bit the pen lacks is another pen")
expect(match(0x2B90_7708, 0x0802, onePen) == nil, "another tool code is another pen")

let twoPens = onePen + [("0xE3C94488", 0xE3C9_4488 as UInt32?, proPen2 as UInt16?)]
expect(match(0x2000_0000, proPen2, twoPens) == nil, "a misread both pens could give stays its own pen")
expect(match(0x2B90_7708, proPen2, twoPens) == "0x2B907718", "a misread only one pen could give matches it")

let legacy: [(id: String, serial: UInt32?, toolCode: UInt16?)] = [("stylus", nil, nil), ("stylus-tc0x0842", 0, proPen2)]
expect(match(0x2B90_7708, proPen2, legacy) == nil, "entries without a serial match nothing")

// A saved list with one pen and six misreads of it.
let saved: [(id: String, serial: UInt32?, toolCode: UInt16?)] =
    [0x2B90_7718, 0x0000_2000, 0x2A90_7410, 0x2980_7718, 0x0000_4000, 0x2B90_5710, 0x2B90_7708].map {
        (String(format: "0x%08X", $0), $0, proPen2)
    }
expect(match(0x0000_2000, proPen2, saved) == "0x2B907718",
       "a misread inside several saved misreads matches the outermost pen")
let found = PenSerialMatch.misreads(among: saved)
expect(found.count == 6, "six saved misreads, found \(found.count)")
expect(found.values.allSatisfy { $0 == "0x2B907718" }, "every misread maps to the real pen")
expect(found["0x2B907718"] == nil, "the real pen stays")

// Misreads saved without the real pen: two outermost serials neither
// contains, so a misread inside both can't be attributed, and both stay.
let mirrors: [(id: String, serial: UInt32?, toolCode: UInt16?)] =
    [0x2B90_7708, 0x2B90_5710, 0x0000_4000].map { (String(format: "0x%08X", $0), $0, proPen2) }
expect(PenSerialMatch.misreads(among: mirrors).isEmpty, "nothing attributable without the real pen")

// The real pen arrives later: every earlier misread goes.
let mirrorsThenReal = mirrors + [("0x2B907718", real, proPen2)]
expect(PenSerialMatch.misreads(among: mirrorsThenReal).count == 3, "the real pen resolves every mirror")

// Two real pens of one model whose serials share no subset relation stay.
expect(PenSerialMatch.misreads(among: twoPens).isEmpty, "distinct pens stay")

finish()
