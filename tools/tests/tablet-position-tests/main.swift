// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab Authors
// SPDX-License-Identifier: GPL-3.0-or-later

// main.swift — Standalone checks for where a tablet's controls sit.
//
// Compiled against the real TabletFigure.swift, the generated layout table,
// TabletLayoutIdentity.swift, TabletControlMap.swift, TabletOrientation.swift,
// and TabletKit. Run via tools/tests/tablet-position-tests/run.sh. Exits
// non-zero on failure.

import CoreGraphics
import Foundation
import TabletKit

private func hex(_ id: Int) -> String { String(format: "%04X", id) }

private func describe(_ t: ControlTarget) -> String {
    switch t {
    case let .expressKey(i): return "K\(i)"
    case let .bezel(i): return "B\(i)"
    case let .ringCenter(i): return "C\(i)"
    case let .ring(i): return "R\(i)"
    case let .dial(i): return "D\(i)"
    case let .strip(i): return "S\(i)"
    }
}

/// The model's figure in Landscape with its control map, as the Buttons pane builds it.
private func figure(_ productID: Int) -> TabletFigure? {
    guard let controls = TabletControlMap.figureControls(productID: productID) else { return nil }
    let spec = WacomDeviceRegistry.spec(for: productID)
    let mm = spec?.activeWidthMM.flatMap { w in spec?.activeHeightMM.map { CGSize(width: w, height: $0) } }
    let aspect = spec.map { $0.maxY > 0 ? Double($0.maxX) / Double($0.maxY) : 1.5 } ?? 1.5
    var figure = TabletFigure(layoutProductID: productID, surfaceMM: mm, aspect: aspect,
                              isPenDisplay: spec?.isPenDisplay ?? false)
    figure.controls = controls
    return figure
}

private let ids = Set(TabletLayoutIdentity.all.keys).union(TabletLayoutExtras.productIDs).sorted()
private var models = 0
// Models whose reading order isn't their numbering, which is why a control's
// number comes from its place in Landscape, not from reading order.
private var readOutOfOrder = 0

for id in ids {
    guard let figure = figure(id), let controls = figure.controls else { continue }
    models += 1
    let name = WacomDeviceRegistry.spec(for: id)?.name ?? "?"
    let order = figure.controlsInReadingOrder()

    // Every control the map drives is drawn, once. Added parts stay out of reading order.
    let mapped = Set(controls.filter { !$0.isAdded }.flatMap { ($0.control.map { [$0] } ?? []) + Array($0.keys.values) })
    expect(Set(order) == mapped && order.count == mapped.count,
           "\(hex(id)) \(name): drawn \(order.map(describe)) vs mapped \(mapped.map(describe).sorted())")

    if Dictionary(grouping: order, by: \.kind).values.contains(where: { $0.map(\.index) != $0.map(\.index).sorted() }) {
        readOutOfOrder += 1
    }

    // Every orientation lines up one to one, and Landscape keeps today's numbering.
    for orientation in TabletOrientation.allCases {
        guard let eq = figure.landscapeEquivalents(turnedTo: orientation) else {
            expect(false, "\(hex(id)) \(name): \(orientation) doesn't line up with Landscape")
            continue
        }
        expect(Set(eq.keys) == mapped && Set(eq.values) == mapped && eq.allSatisfy { $0.key.kind == $0.value.kind },
               "\(hex(id)) \(name): \(orientation) isn't one to one within each kind")
        if orientation == .landscape {
            expect(eq.allSatisfy { $0.key == $0.value }, "\(hex(id)) \(name): Landscape renumbers a control")
        }
    }
}
expect(models > 90, "only \(models) models have a drawing and a control map")

// MARK: - Layouts, one of each kind

private func equivalents(_ id: Int, _ orientation: TabletOrientation) -> [ControlTarget: ControlTarget] {
    figure(id)?.landscapeEquivalents(turnedTo: orientation) ?? [:]
}

private func keys(_ map: [ControlTarget: ControlTarget], _ count: Int) -> [Int] {
    (0..<count).map { map[.expressKey($0)]?.index ?? -1 }
}

// PTH-860, keys down the left edge: Portrait keeps their order, a half turn
// reverses it. Cyzor's screenshots: Portrait's leftmost key is Key 1,
// Portrait Flipped's is Key 8.
expect(keys(equivalents(0x0358, .portrait), 8) == Array(0..<8), "PTH-860 Portrait keeps key order")
expect(keys(equivalents(0x0358, .landscapeFlipped), 8) == Array((0..<8).reversed()), "PTH-860 flipped reverses keys")
expect(keys(equivalents(0x0358, .portraitFlipped), 8) == Array((0..<8).reversed()), "PTH-860 Portrait Flipped reverses keys")
expect(equivalents(0x0358, .landscapeFlipped)[.ringCenter(0)] == .ringCenter(0), "PTH-860 ring center stays")

// CTL-4100, keys along the top: Portrait reverses them, Portrait Flipped doesn't.
expect(keys(equivalents(0x0374, .portrait), 4) == [3, 2, 1, 0], "CTL-4100 Portrait reverses keys")
expect(keys(equivalents(0x0374, .landscapeFlipped), 4) == [3, 2, 1, 0], "CTL-4100 flipped reverses keys")
expect(keys(equivalents(0x0374, .portraitFlipped), 4) == [0, 1, 2, 3], "CTL-4100 Portrait Flipped keeps key order")

// PTK-870, two pads and two dials along the top: each quarter turn moves a
// pad's keys one place, and a half turn trades the two sides.
expect(keys(equivalents(0x03F9, .landscapeFlipped), 8) == [6, 7, 4, 5, 2, 3, 0, 1], "PTK-870 flipped turns and trades pads")
expect(keys(equivalents(0x03F9, .portrait), 8) == [7, 4, 5, 6, 3, 0, 1, 2], "PTK-870 Portrait turns each pad a quarter")
expect(equivalents(0x03F9, .landscapeFlipped)[.dial(1)] == .dial(0), "PTK-870 flipped trades dials")
expect(equivalents(0x03F9, .portrait)[.dial(1)] == .dial(0), "PTK-870 Portrait reads the right dial first")
expect(equivalents(0x03F9, .landscapeFlipped)[.ringCenter(1)] == .ringCenter(0), "PTK-870 flipped trades dial toggles")

// Intuos3 6×8, keys and a strip on each side: a half turn trades the sides
// and reverses the keys, though the keys don't read in their numbering.
expect(keys(equivalents(0x00B1, .landscapeFlipped), 8) == Array((0..<8).reversed()), "Intuos3 flipped reverses keys")
expect(equivalents(0x00B1, .landscapeFlipped)[.strip(1)] == .strip(0), "Intuos3 flipped trades strips")

// MARK: - The carry

/// Assignments that tell every key, button, and mode apart.
private func distinctAssignments(rotaries: Bool) -> TurnAssignments {
    func key(_ i: Int) -> ButtonBinding { ButtonBinding(kind: .keyCombo, keyCode: UInt16(i + 1)) }
    let slots = ControlSlot.defaults.enumerated().map { i, slot -> ControlSlot in
        var slot = slot
        slot.speed = Double(i + 1)
        return slot
    }
    return TurnAssignments(
        expressKeys: (0..<16).map(key), bezelButtons: (16..<19).map(key),
        center: ButtonBinding(kind: .ringCycle), center2: ButtonBinding(kind: .ringCycle2),
        sharedSlots: slots, activeSlot: 1, activeSlot2: 2,
        rotaries: rotaries ? [RotaryConfig(slots: slots, activeSlotIndex: 0), RotaryConfig(slots: slots.reversed(), activeSlotIndex: 3)] : nil,
        reverseDirection: false)
}

private func lampsTurn(_ id: Int) -> Bool {
    WacomDeviceRegistry.spec(for: id).map(TabletControlMap.ringLampsTurn) ?? false
}

// Every model, every pair of orientations: each place keeps its key's
// action, and turning back undoes the turn.
for id in ids {
    guard let figure = figure(id) else { continue }
    let lamps = lampsTurn(id)
    let original = distinctAssignments(rotaries: true)
    for from in TabletOrientation.allCases {
        guard let seenFrom = figure.landscapeEquivalents(turnedTo: from) else { continue }
        for to in TabletOrientation.allCases {
            guard let seenTo = figure.landscapeEquivalents(turnedTo: to) else { continue }
            let carry = figure.turnCarry(from: from, to: to, ringLampsTurn: lamps)
            let turned = carry.carried(original)
            let atPlace = Dictionary(seenTo.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
            for (control, place) in seenFrom {
                guard case let .expressKey(before) = control, case let .expressKey(after)? = atPlace[place] else { continue }
                expect(turned.expressKeys[after] == original.expressKeys[before],
                       "\(hex(id)) \(from)→\(to): key \(after) holds key \(before)'s action")
            }
            let back = figure.turnCarry(from: to, to: from, ringLampsTurn: lamps).carried(turned)
            expect(back == original, "\(hex(id)) \(from)→\(to)→\(from) restores everything")
            if from == to { expect(carry.isIdentity, "\(hex(id)) \(from) to itself moves nothing") }
        }
    }
    // Four quarter turns come back around.
    let path: [TabletOrientation] = [.landscape, .portrait, .landscapeFlipped, .portraitFlipped, .landscape]
    var walked = original
    for (from, to) in zip(path, path.dropFirst()) {
        walked = figure.turnCarry(from: from, to: to, ringLampsTurn: lamps).carried(walked)
    }
    expect(walked == original, "\(hex(id)) four quarter turns restore everything")

    // The escape hatch: a half turn's carry without turning, twice, puts
    // everything back in any orientation. Pen displays whose two sides
    // differ pair places in cycles instead, so twice doesn't come back
    // around there; undo does. Three of them can't turn on their stands.
    let asymmetric: Set<Int> = [0x00C5, 0x00F4, 0x00F8, 0x03F0]  // 20WSX, 24HD, 24HD Touch, Movink 13
    for orientation in TabletOrientation.allCases {
        let around = figure.turnCarry(from: orientation, to: orientation.halfTurned, ringLampsTurn: lamps)
        let restores = around.carried(around.carried(original)) == original
        expect(restores != asymmetric.contains(id),
               "\(hex(id)) turning assignments around twice in \(orientation) \(restores ? "restores" : "doesn't restore") everything")
    }
}

// Keys added to a libwacom layout drive the bezel buttons left to right,
// after any strip toggles, in the diagram's shapes.
for (id, slots) in [(0x00F4, [0, 1, 2]), (0x00F8, [0, 1, 2]), (0x00FA, [2, 3, 4]), (0x005B, [2, 3, 4])] {
    guard let figure = figure(id), let added = figure.controls?.last(where: \.isAdded),
          case let .run(letters) = added.entry
    else { expect(false, "\(hex(id)) has added keys"); continue }
    expect(letters.compactMap { added.keys[$0] } == slots.map { .bezel($0) }, "\(hex(id)) added keys drive bezel slots \(slots)")
    let drawn = figure.drawing(.bezel, in: CGRect(x: 0, y: 0, width: 516, height: 196), scale: 2).shapes
    let targets = slots.map { ControlTarget.bezel($0) }
    let keys = drawn.filter { $0.target.map(targets.contains) ?? false }.sorted { $0.rect.minX < $1.rect.minX }
    expect(keys.compactMap(\.target) == targets, "\(hex(id)) added keys draw left to right")
}

// PTH-860 flipped: keys reverse, the corner lamps' modes move two places, and
// a key that jumps to a mode follows it. Its center stays put.
do {
    let carry = figure(0x0358)!.turnCarry(from: .landscape, to: .landscapeFlipped, ringLampsTurn: lampsTurn(0x0358))
    expect(carry.lampShift == 2 && !carry.tradesRotaries, "PTH-860 flip moves lamps two places")
    var old = distinctAssignments(rotaries: false)
    old.expressKeys[0] = ButtonBinding(kind: .ringSelectSlot, keyCode: 0)
    let new = carry.carried(old)
    expect(new.sharedSlots[2] == old.sharedSlots[0] && new.sharedSlots[0] == old.sharedSlots[2], "PTH-860 modes move two places")
    expect(new.activeSlot == 3, "PTH-860 active mode moves with its lamp")
    expect(new.expressKeys[7] == ButtonBinding(kind: .ringSelectSlot, keyCode: 2), "PTH-860 jump-to-mode key follows its mode")
    expect(new.center == old.center, "PTH-860 center stays")
    let portrait = figure(0x0358)!.turnCarry(from: .landscape, to: .portrait, ringLampsTurn: true)
    expect(portrait.keys.isEmpty && portrait.lampShift == 1, "PTH-860 Portrait keeps keys, moves lamps one place")
}

// PTK-870 flipped: the dials trade modes and toggle keys, and a key that
// cycles the left dial still does.
do {
    let carry = figure(0x03F9)!.turnCarry(from: .landscape, to: .landscapeFlipped, ringLampsTurn: lampsTurn(0x03F9))
    expect(carry.tradesRotaries && carry.lampShift == 0, "PTK-870 flip trades dials, no lamps")
    var old = distinctAssignments(rotaries: true)
    old.expressKeys[0] = ButtonBinding(kind: .ringCycle)
    let new = carry.carried(old)
    expect(new.rotaries?[0] == old.rotaries?[1] && new.rotaries?[1] == old.rotaries?[0], "PTK-870 dials trade modes")
    expect(new.center == ButtonBinding(kind: .ringCycle) && new.center2 == ButtonBinding(kind: .ringCycle2),
           "PTK-870 default toggles stay as they were")
    expect(new.expressKeys[6] == ButtonBinding(kind: .ringCycle2), "PTK-870 key cycling the left dial follows it")
}

// Intuos3: a half turn reverses the strips' direction; a quarter turn doesn't.
expect(figure(0x00B1)!.turnCarry(from: .landscape, to: .landscapeFlipped, ringLampsTurn: false).invertsStrips,
       "Intuos3 flip reverses strips")
expect(!figure(0x00B1)!.turnCarry(from: .landscape, to: .portrait, ringLampsTurn: false).invertsStrips,
       "Intuos3 Portrait keeps strip direction")

// Two strips trade modes on a half turn, as two rings do; one strip has
// nothing to trade with.
for id in [0x00B1, 0x00CC] {
    expect(figure(id)!.turnCarry(from: .landscape, to: .landscapeFlipped, ringLampsTurn: false).tradesRotaries,
           "\(hex(id)) flip trades strips")
}
expect(!figure(0x00B0)!.turnCarry(from: .landscape, to: .landscapeFlipped, ringLampsTurn: false).tradesRotaries,
       "PTZ-430 flip keeps its one strip")

// MARK: - Which hardware picks modes by key

// Jump to Mode is offered only where the hardware's own mode keys pick a
// mode each: the Cintiq 24HD class and the MobileStudio Pro. Cycle-button
// hardware doesn't get it.
for (id, picks) in [(0x00F4, true), (0x00F8, true), (0x034D, true), (0x034E, true),
                    (0x0358, false), (0x00B9, false), (0x0027, false), (0x03F9, false), (0x00CC, false), (0x0374, false)] {
    expect(TabletControlMap.modeKeysPickModes(productID: id) == picks,
           "\(hex(id)) mode keys \(picks ? "pick modes" : "don't pick modes")")
}

// MARK: - Where carried values are written

do {
    let all = ["expressKeyBindings", "touchRingButtonBinding", "touchRingButtonBinding2", "reverseRingDirection"]
    var trade = TurnCarry()
    trade.tradesRotaries = true
    expect(TurnCarry().keysToWrite(stored: [], all: all, isTablet: true) == Set(all),
           "the tablet writes every key, stored or not")
    expect(TurnCarry().keysToWrite(stored: ["expressKeyBindings"], all: all, isTablet: false) == ["expressKeyBindings"],
           "a profile or override writes only what it stores")
    expect(trade.keysToWrite(stored: ["touchRingButtonBinding"], all: all, isTablet: false)
           == ["touchRingButtonBinding", "touchRingButtonBinding2"],
           "trading rings writes both of a stored pair")
    expect(TurnCarry().keysToWrite(stored: ["touchRingButtonBinding"], all: all, isTablet: false) == ["touchRingButtonBinding"],
           "without a trade, a pair stays as stored")
}

// MARK: - One line width

// Every tablet and remote draws with the shared line, at any size, turned any way.
for scale in [1.0, 2.0] {
    let line = DiagramLine.width(scale: scale)
    expect((line * scale).rounded() == line * scale, "\(Int(scale))x: the line is whole pixels")
    for id in ids {
        guard let base = figure(id) else { continue }
        for orientation in TabletOrientation.allCases {
            let height = orientation == .landscape || orientation == .landscapeFlipped ? 196.0 : 296
            for width in [420.0, 560] {
                let d = base.oriented(orientation).drawing(.bezel, in: CGRect(x: 2, y: 2, width: width, height: height), scale: scale)
                let name = "\(hex(id)) \(orientation) \(Int(width)) wide @\(Int(scale))x"
                expect(d.grid == line, "\(name): draws with the shared line, not \(d.grid)")
                let shapes = d.shapes.filter { $0.kind != .mark }
                expect(shapes.allSatisfy { d.body.contains($0.rect) }, "\(name): controls stay inside the body")
                let keys = shapes.filter { $0.kind == .key }.map(\.rect)
                let sides = keys.map { min($0.width, $0.height) }
                expect(sides.allSatisfy { $0 >= 3 * line }, "\(name): keys are big enough to click (\(sides.min() ?? 0))")
                for round in shapes.filter({ $0.kind == .ring || $0.kind == .dial }).map(\.rect) {
                    let apart = keys.map { max($0.minX - round.maxX, round.minX - $0.maxX, $0.minY - round.maxY, round.minY - $0.maxY) }.min() ?? 99
                    expect(apart >= 2 * line, "\(name): a ring or dial keeps clear of the keys (\(apart))")
                }
                let strips = shapes.filter { $0.kind == .strip && !$0.isBehind }.map(\.rect)
                for strip in strips {
                    let apart = keys.map { max($0.minX - strip.maxX, strip.minX - $0.maxX, $0.minY - strip.maxY, strip.minY - $0.maxY) }.min() ?? 99
                    expect(apart >= 2 * line, "\(name): a strip keeps clear of the keys (\(apart))")
                }
                for (i, a) in keys.enumerated() {
                    expect(!keys.dropFirst(i + 1).contains { $0.insetBy(dx: 0.1, dy: 0.1).intersects(a) }, "\(name): keys don't overlap")
                }
            }
        }
    }
    for remote in [RemoteFigure.quickKeys, .expressKeyRemote] {
        for height in [80.0, 126, 180] {
            let d = remote.drawing(in: CGRect(x: 2, y: 2, width: 560, height: height), scale: scale)
            expect(d.line == line, "\(remote) \(height) high @\(Int(scale))x: draws with the shared line, not \(d.line)")
        }
    }
}

// MARK: - 2015 Intuos

// Left to right across the top, a click finds keys 1 and 2 on the left button
// and 4 and 3 on the right one. A CTH-490 owner found the left button's outer
// half is key 1, where libwacom has key 2.
for id in [0x033B, 0x033C, 0x033D, 0x033E] {
    guard let d = figure(id)?.drawing(.bezel, in: CGRect(x: 0, y: 0, width: 516, height: 196), scale: 2) else {
        expect(false, "\(hex(id)) has a figure"); continue
    }
    let buttons = Set(d.shapes.filter { TabletFigure.Drawing.sector($0.kind) != nil }.map { [$0.rect.minX, $0.rect.minY, $0.rect.width] })
        .sorted { $0[0] < $1[0] }
    let found = buttons.flatMap { b in [0.2, 0.8].map { d.target(at: CGPoint(x: b[0] + b[2] * $0, y: b[1] + b[2] / 2)) } }
    expect(found == [.expressKey(0), .expressKey(1), .expressKey(3), .expressKey(2)],
           "\(hex(id)): keys read \(found.map { $0.map(describe) ?? "none" }) from left to right")
}

// MARK: - 2013 Intuos

// Keys 1 and 2 run down the left corner, and 3 and 4 down the right. A CTH-680
// owner gave the order; libwacom has the left pair the other way up.
for id in [0x0302, 0x0303, 0x030E, 0x0323] {
    let d = figure(id)?.drawing(.bezel, in: CGRect(x: 0, y: 0, width: 516, height: 196), scale: 2)
    let keys = (0..<4).compactMap { slot in d?.shapes.first { $0.target == .expressKey(slot) }?.rect }
    guard keys.count == 4 else { expect(false, "\(hex(id)): four keys drawn, not \(keys.count)"); continue }
    expect(keys[0].midY < keys[1].midY && keys[2].midY < keys[3].midY, "\(hex(id)): keys 1 and 3 are above 2 and 4")
    expect(max(keys[0].midX, keys[1].midX) < min(keys[2].midX, keys[3].midX), "\(hex(id)): keys 1 and 2 are on the left")
}

// MARK: - Mode buttons beside a ring

// A Cintiq 24HD's three buttons center on their ring, evenly spaced and all
// one size, and the group keeps clear of the express keys.
for id in [0x00F4, 0x00F8] {
    guard let base = figure(id) else { expect(false, "\(hex(id)) has a figure"); continue }
    for scale in [1.0, 2.0] {
        for orientation in TabletOrientation.allCases {
            let upright = orientation == .landscape || orientation == .landscapeFlipped
            let d = base.oriented(orientation).drawing(.bezel, in: CGRect(x: 2, y: 2, width: 560, height: upright ? 196 : 296), scale: scale)
            let line = DiagramLine.width(scale: scale), name = "\(hex(id)) \(orientation) @\(Int(scale))x"
            func along(_ r: CGRect) -> CGFloat { upright ? r.midY : r.midX }
            func across(_ r: CGRect) -> CGFloat { upright ? r.midX : r.midY }
            for (ring, slots) in [(0, [0, 1, 2]), (1, [8, 9, 10])] {
                guard let ring = d.shapes.first(where: { $0.target == .ring(ring) })?.rect else { expect(false, "\(name): ring drawn"); continue }
                let buttons = slots.compactMap { slot in d.shapes.first { $0.target == .expressKey(slot) }?.rect }.sorted { along($0) < along($1) }
                guard buttons.count == 3 else { expect(false, "\(name): three mode buttons, not \(buttons.count)"); continue }
                expect(abs(along(buttons[1]) - along(ring)) < 0.01, "\(name): the middle button lines up with the ring's center")
                expect(abs((along(buttons[1]) - along(buttons[0])) - (along(buttons[2]) - along(buttons[1]))) < 0.01, "\(name): the outer buttons are equally far away")
                expect(Set(buttons.map { [$0.width, $0.height] }).count == 1, "\(name): the buttons are one size")
                expect(Set(buttons.map(across)).count == 1, "\(name): the buttons share a column")
                let modeKeys = [0, 1, 2, 8, 9, 10].map { ControlTarget.expressKey($0) }
                let others = d.shapes.filter { $0.kind == .key && !modeKeys.contains($0.target ?? .ring(0)) }.map(\.rect)
                let short = Set(others.map { upright ? $0.height : $0.width }).filter { $0 < 20 }
                expect(short.count == 1, "\(name): the small express keys are one size (\(short))")
                let group = buttons.reduce(ring) { $0.union($1) }
                let apart = others.map { max($0.minX - group.maxX, group.minX - $0.maxX, $0.minY - group.maxY, group.minY - $0.maxY) }.min() ?? 99
                expect(apart >= 5 * line, "\(name): the group keeps clear of the express keys (\(apart))")
            }
        }
    }
}

print("tablet-position-tests: \(models) models line up in every orientation (\(readOutOfOrder) read out of numbering order)")
finish()