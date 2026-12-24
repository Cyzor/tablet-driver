// Checks for the serial stand-ins applied to submitted captures.
//
// Compiles the real `CaptureSerialRedaction` rather than restating it. The
// frames follow the layout of actual submissions: a DTH-2700 desk with an
// ExpressKey Remote, and a Cintiq Pro 16. The serials are made up.
import Foundation

let ekr = 0x0331
func redacted(_ bytes: [UInt8], _ productID: Int = 0) -> [UInt8] {
    CaptureSerialRedaction.redacted(bytes, productID: productID)
}

// MARK: - ExpressKey Remote

// Report 0x10, the receiver's pairing table: serial 0x001234 in slot 0, slot 4
// filled too, the rest empty.
var pairing = [UInt8](repeating: 0, count: 32)
pairing[0] = 0x10
pairing[2] = 0x01
pairing[4] = 0x34; pairing[5] = 0x12
pairing[28] = 0x99; pairing[29] = 0x88; pairing[30] = 0x77
let shownPairing = redacted(pairing, ekr)
expect(Array(shownPairing[4...6]) != [0x34, 0x12, 0x00], "slot 0's serial is swapped")
expect(Array(shownPairing[28...30]) != [0x99, 0x88, 0x77], "slot 4's serial is swapped")
expect(Array(shownPairing[10...12]) == [0, 0, 0], "an empty slot stays empty")
expect(Array(shownPairing[0...3]) == [0x10, 0x00, 0x01, 0x00], "bytes before the serial survive")
expect(redacted(pairing, ekr) == shownPairing, "the same remote gets the same stand-in")
// The decoded text shows the stand-in the bytes show, never the serial.
let shownSerial = UInt32(shownPairing[4]) | UInt32(shownPairing[5]) << 8 | UInt32(shownPairing[6]) << 16
expectEqual(CaptureSerialRedaction.standIn(forRemoteSerial: 0x001234), shownSerial,
            "decoded text matches the redacted bytes")
expect(CaptureSerialRedaction.standIn(forRemoteSerial: 0x001234) != 0x001234, "decoded text hides the serial")
expectEqual(CaptureSerialRedaction.standIn(forRemoteSerial: 0), 0, "an empty slot reads as empty")

// Report 0x11: the sending remote's serial at bytes 3–5.
var button: [UInt8] = [0x11, 0x01, 0x00, 0x34, 0x12, 0x00, 0x00, 0x64, 0x00, 0x01]
let shownButton = redacted(button, ekr)
expect(Array(shownButton[3...5]) == Array(shownPairing[4...6]),
       "the sender and its pairing slot share a stand-in")
expect(Array(shownButton[6...]) == Array(button[6...]), "battery and buttons survive")
button[3] = 0x35
expect(Array(redacted(button, ekr)[3...5]) != Array(shownButton[3...5]),
       "a different remote gets a different stand-in")

// Position-based swapping only applies where the layout is known.
expect(redacted(pairing, 0x032B) == pairing, "the same report ID on a tablet is untouched")

// MARK: - Pen serials

let proFrame: [UInt8] = [0x10, 0x60, 0x6F, 0x4F, 0x00, 0x60, 0x5E, 0x00, 0x00, 0x00,
                         0x1E, 0x23, 0x00, 0x00, 0x00, 0x00, 0x3F,
                         0x78, 0x56, 0x34, 0x12, 0x42, 0x08, 0x10, 0x00, 0x42, 0x08]
expect(redacted(proFrame) == proFrame, "nothing changes before a pen announces itself")

// A Cintiq Pro repeats the serial (here 0x12345678) LE at bytes 17–20.
CaptureSerialRedaction.noteToolEnter(serial: 0x1234_5678)
let shownPro = redacted(proFrame)
let standIn = CaptureSerialRedaction.standIn(forPenSerial: 0x1234_5678)
expect(Array(shownPro[17...20]) == (0..<4).map { UInt8(truncatingIfNeeded: standIn >> ($0 * 8)) },
       "the serial's bytes carry the stand-in the decoded line prints")
expect(Array(shownPro[0...16]) == Array(proFrame[0...16])
       && Array(shownPro[21...]) == Array(proFrame[21...]),
       "everything else survives")

// A 27QHD announcement packs the serial big-endian from bit 28 of byte 3.
// Only the announcement carries it, so a serial known beforehand waits for one.
let qhd = 0x032B
let packed: [UInt8] = [0x10, 0xC2, 0x80, 0x20, 0x76, 0x54, 0x32, 0x11, 0x60, 0x00]
CaptureSerialRedaction.noteToolEnter(serial: 0x0765_4321)
expect(redacted(packed, qhd) == packed, "a packed serial isn't searched for at bit offsets")
CaptureSerialRedaction.noteToolEnter(serial: 0x0765_4321, in: packed, productID: qhd)
let shownPacked = redacted(packed, qhd)
expect(shownPacked != packed, "a nibble-packed serial is swapped")
expect(CaptureSerialRedaction.penSerialByteOffsets(productID: qhd, reportID: 0x10) == [3, 4, 5, 6, 7],
       "the summary withholds the packed serial's bytes")
expect(Array(shownPacked[0...2]) == Array(packed[0...2]) && shownPacked[3] >> 4 == 0x2
       && shownPacked[7] & 0x0F == 0x1 && Array(shownPacked[8...]) == Array(packed[8...]),
       "the tool-code nibbles around it survive")
expect(redacted([0x10, 0x80, 0, 0, 0, 0, 0, 0, 0, 0]) == [0x10, 0x80, 0, 0, 0, 0, 0, 0, 0, 0],
       "an unrelated pen report is untouched")

// Serial 0 means the protocol has none, and must not swap runs of zeros.
CaptureSerialRedaction.noteToolEnter(serial: 0)
expect(redacted([0x02, 0, 0, 0, 0, 0]) == [0x02, 0, 0, 0, 0, 0], "a zero serial changes nothing")
expect(CaptureSerialRedaction.standIn(forPenSerial: 0) == 0, "a missing serial prints as 0")
expect(standIn != 0x1234_5678 && standIn == CaptureSerialRedaction.standIn(forPenSerial: 0x1234_5678),
       "a pen stand-in is stable and isn't the serial")

// MARK: - Short serials

// An Intuos Pro M (PTH-660) submission, its pen already in range. The app
// seeds every serial it has seen, short ones included; matched at any bit
// offset, those rewrote tilt, pressure, and hover, and kept the real serial
// from being swapped. The pen's serial (0x5A3C1E97) is made up.
let pth660 = 0x0357
for serial: UInt32 in [3, 0x24, 0x3F, 0xA4, 0x5A3C_1E97] {
    CaptureSerialRedaction.noteToolEnter(serial: serial)
}
let weak: [UInt8] = [0x10, 0x40, 0x39, 0x0E, 0x00, 0xAE, 0x2E, 0x00, 0x00, 0x00,
                     0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x3F,
                     0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
let hover: [UInt8] = [0x10, 0x60, 0xAD, 0x26, 0x00, 0x2C, 0x2E, 0x00, 0x00, 0x00,
                      0xA4, 0x24, 0x00, 0x00, 0x00, 0x00, 0x3F,
                      0x97, 0x1E, 0x3C, 0x5A, 0x42, 0x08, 0x10, 0x00, 0x42, 0x08]
let contact: [UInt8] = [0x10, 0x61, 0xCE, 0x61, 0x00, 0x6C, 0x16, 0x00, 0x4D, 0x05,
                        0x01, 0x26, 0x00, 0x00, 0x00, 0x00, 0x0B,
                        0x97, 0x1E, 0x3C, 0x5A, 0x42, 0x08, 0x10, 0x00, 0x42, 0x08]
expect(redacted(weak, pth660) == weak, "a frame without a serial is untouched")
let penStandIn = CaptureSerialRedaction.standIn(forPenSerial: 0x5A3C_1E97)
let penStandInBytes = (0..<4).map { UInt8(truncatingIfNeeded: penStandIn >> ($0 * 8)) }
for (frame, label) in [(hover, "hovering"), (contact, "in contact")] {
    let shown = redacted(frame, pth660)
    expect(Array(shown[17...20]) == penStandInBytes, "the serial is swapped \(label)")
    expect(Array(shown[0...16]) == Array(frame[0...16]) && Array(shown[21...]) == Array(frame[21...]),
           "position, pressure, tilt, and hover survive \(label)")
}
expect(CaptureSerialRedaction.penSerialByteOffsets(productID: pth660, reportID: 0x10) == [17, 18, 19, 20],
       "the summary withholds the serial's bytes, though the first frame had none")

// A short serial a report announces is swapped where it sits, and nowhere else.
let otherTablet = 0x00B9
var short = hover
short[17...20] = [0x3F, 0x00, 0x00, 0x00]
CaptureSerialRedaction.noteToolEnter(serial: 0x3F, in: short, productID: otherTablet)
let shownShort = redacted(short, otherTablet)
expect(shownShort[16] == 0x3F && Array(shownShort[0...15]) == Array(short[0...15]),
       "a hover distance equal to a short serial survives")
expect(Array(shownShort[17...20]) != [0x3F, 0x00, 0x00, 0x00], "the short serial is swapped")

// MARK: - Bluetooth

// The Intuos Pro (2017) and the wireless Intuos repeat the last pen's serial in
// every Bluetooth report. Nothing announced this one (0x6D3B2F18, made up), as
// in a capture that uses only touch.
for (productIDs, reportID, length, offset) in [
    ([0x0358, 0x0361], UInt8(0x80), 361, 99), ([0x03C5, 0x03C6], UInt8(0x81), 51, 33),
] {
    var frame = (0..<length).map { UInt8(truncatingIfNeeded: $0 &* 7) }
    frame[0] = reportID
    frame.replaceSubrange(offset..<offset + 4, with: [0x18, 0x2F, 0x3B, 0x6D])
    let shownPen = CaptureSerialRedaction.standIn(forPenSerial: 0x6D3B_2F18)
    let want = frame[..<offset] + (0..<4).map { UInt8(truncatingIfNeeded: shownPen >> ($0 * 8)) } + frame[(offset + 4)...]
    for productID in productIDs {
        expect(redacted(frame, productID) == Array(want), "only the serial is swapped, over \(length) bytes")
        expect(CaptureSerialRedaction.serialByteOffsets(productID: productID, reportID: reportID) == Array(offset..<offset + 4),
               "the summary withholds its bytes")
    }
    expect(redacted(Array(frame[..<(offset + 3)]), productIDs[0]) == Array(frame[..<(offset + 3)]), "a shorter report has none")
    frame.replaceSubrange(offset..<offset + 4, with: [0, 0, 0, 0])
    expect(redacted(frame, productIDs[0]) == frame, "with no pen seen yet, the field stays empty")
    // A 27QHD's touch reports share the ID 0x81.
    frame[offset] = 0x55
    expect(redacted(frame, 0x032B) == frame, "another tablet's report is untouched")
}

// MARK: - Wireless kit and Quick Keys

// The kit's receiver and its tablet name the same module (0x5A7E31, made up),
// and nothing else in either report changes. A tablet without one sends zeros.
let receiver: [UInt8] = [0x80, 0x01, 0x31, 0x7E, 0x5A, 0x9E, 0x00, 0x28, 0x01, 0x07, 0x6D] + [UInt8](repeating: 0x05, count: 21)
let shownReceiver = redacted(receiver, 0x0084)
expect(Array(shownReceiver[2...4]) != [0x31, 0x7E, 0x5A], "the receiver's status hides the module")
expect(Array(shownReceiver[..<2] + shownReceiver[5...]) == Array(receiver[..<2] + receiver[5...]), "and nothing else")
let overUSB: [UInt8] = [0xC0, 0, 0, 0x01, 0, 0x31, 0x7E, 0x5A, 0x9E, 0x03]
let shownUSB = redacted(overUSB, 0x0028)
expect(Array(shownUSB[5...7]) == Array(shownReceiver[2...4]), "the tablet's own names it the same")
expect(Array(shownUSB[..<5] + shownUSB[8...]) == Array(overUSB[..<5] + overUSB[8...]), "and nothing else")
let noKit: [UInt8] = [0xC0, 0, 0, 0, 0, 0, 0, 0, 0, 0x01]
expect(redacted(noKit, 0x0028) == noKit, "no module, nothing to hide")
expect(redacted(overUSB, 0x0358) == overUSB, "another tablet's report is untouched")

// A Quick Keys' address (made up) sits at byte 10 of its status report and 12
// of the rest, from the dongle or through a Pen Display 24.
let address: [UInt8] = [0x21, 0x43, 0x65, 0x87, 0xA9, 0xCB]
for productID in [0x5203, 0x520D] {
    for (kind, offset) in [(UInt8(0xF0), 12), (0xF2, 12), (0xF8, 10)] {
        var frame = [UInt8](repeating: 0x11, count: 32)
        frame[0] = 0x02; frame[1] = kind
        frame.replaceSubrange(offset..<offset + 6, with: address)
        let shown = redacted(frame, productID)
        expect(Set(shown.indices.filter { shown[$0] != frame[$0] }).isSubset(of: Set(offset..<offset + 6))
                && Array(shown[offset..<offset + 6]) != address, "only the address is swapped in 0x\(String(kind, radix: 16))")
    }
}
var penFrame = [UInt8](repeating: 0x22, count: 32)
penFrame[0] = 0x02; penFrame[1] = 0xA0
expect(redacted(penFrame, 0x520D) == penFrame, "a Pen Display 24's own pen reports are untouched")
expect(CaptureSerialRedaction.serialByteOffsets(productID: 0x5203, reportID: 0x02) == Array(10..<18)
        && CaptureSerialRedaction.serialByteOffsets(productID: 0x520D, reportID: 0x02).isEmpty,
       "the summary withholds the dongle's, and keeps the pen's")

finish()
