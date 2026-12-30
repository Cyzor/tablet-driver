// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab Authors
// SPDX-License-Identifier: GPL-3.0-or-later

// main.swift — Standalone checks for PenRecipe.
//
// Compiled against the real PenRecipe.swift. Run via
// tools/tests/pen-recipe-tests/run.sh. Exits non-zero on failure.

import CoreGraphics
import Foundation

private func near(_ a: Double, _ b: Double, _ tolerance: Double = 0.6) -> Bool { abs(a - b) <= tolerance }

// MARK: - Artwork

/// Each barrel's outline passes through the artwork's own corners.
private func testArtwork() {
    // (recipe, points on the body's outline taken from the artwork)
    let barrels: [(String, PenRecipe, [CGPoint])] = [
        ("classic", .classic, [CGPoint(x: 11.47, y: 60), CGPoint(x: 15.5, y: 200), CGPoint(x: 18.87, y: 369.95), CGPoint(x: 0, y: 381.43)]),
        ("slim", .slim, [CGPoint(x: 9.13, y: 60), CGPoint(x: 12.6, y: 200), CGPoint(x: 15.0, y: 371.08), CGPoint(x: 0, y: 381.43)]),
        ("straight", .straight, [CGPoint(x: 10.4, y: 60), CGPoint(x: 12.1, y: 300), CGPoint(x: 0, y: 381.43)]),
        ("xencelabs", .xencelabs, [CGPoint(x: 11.6, y: 63), CGPoint(x: 14.6, y: 193), CGPoint(x: 18.19, y: 371.87), CGPoint(x: 0, y: 384.43)]),
        ("artPen2", .artPen2, [CGPoint(x: 9.93, y: 60), CGPoint(x: 12.39, y: 250), CGPoint(x: 14.67, y: 360), CGPoint(x: 0, y: 381.43)]),
    ]
    for (name, recipe, points) in barrels {
        let body = recipe.body
        for p in points {
            let inside = body.contains(CGPoint(x: p.x - 0.7, y: p.y - (p.x == 0 ? 0.7 : 0)))
            let outside = !body.contains(CGPoint(x: p.x + 0.7, y: p.y + (p.x == 0 ? 0.7 : 0)))
            expect(inside && outside, "\(name): outline passes through \(p)")
        }
        let box = body.boundingBoxOfPath
        expect(near(box.midX, 0, 0.01), "\(name): body centered")
        expect(PenRecipe.frame.contains(recipe.outline.boundingBoxOfPath), "\(name): outline fits the shared frame")
        // The tip and eraser sit the same gap from the body.
        let tip = recipe.tip.boundingBoxOfPath
        expect(near(tip.minY - box.maxY, recipe.line, 0.05), "\(name): tip one gap below the body")
        expect(near(tip.maxY, 409.8, 0.05), "\(name): nib ends with every other pen's")
        if let e = recipe.eraserCap?.boundingBoxOfPath {
            expect(near(box.minY - e.maxY, recipe.line, 0.05), "\(name): eraser one gap above the body")
        }
    }
    expect(PenRecipe.classic.eraserCap != nil && PenRecipe.slim.eraserCap == nil, "classic has an eraser, slim doesn't")
    // The Xencelabs pen's tip is shorter and its eraser larger than the classic's.
    let xTip = PenRecipe.xencelabs.tip.boundingBoxOfPath, cTip = PenRecipe.classic.tip.boundingBoxOfPath
    expect(near(cTip.height - xTip.height, 3.01, 0.05), "xencelabs: tip three units shorter")
    if let e = PenRecipe.xencelabs.eraserCap?.boundingBoxOfPath {
        expect(near(e.width, 11.4, 0.05) && near(e.minY, 31.52, 0.05), "xencelabs: eraser size and place (\(e))")
    }
}

// MARK: - Line width

/// The outline and the gap inside it are both exactly as wide as `line`,
/// measured across the barrel, and everything still fits the frame.
private func testLine() {
    for (name, barrel) in [("classic", PenRecipe.classic), ("slim", .slim), ("straight", .straight), ("xencelabs", .xencelabs),
                           ("artPen2", .artPen2), ("fat", .straight.girth(1.3))] {
        for line in [1.3, 1.6, 1.9, 2.2] {
            var r = barrel
            r.line = line
            let outline = r.outline, y = 150.0
            func edge(_ path: CGPath, from start: Double, inside: Bool) -> Double {
                var x = start
                while path.contains(CGPoint(x: x, y: y)) != inside, x < 60 { x += 0.01 }
                return x
            }
            let body = edge(r.body, from: 0, inside: false)
            let inner = edge(outline, from: body, inside: true), outer = edge(outline, from: inner + 0.05, inside: false)
            expect(near(inner - body, line, 0.05) && near(outer - inner, line, 0.05),
                   "\(name): a \(line) line draws a \(outer - inner) outline and a \(inner - body) gap")
            expect(near(r.tip.boundingBoxOfPath.minY - r.body.boundingBoxOfPath.maxY, line, 0.05), "\(name): tip one line below the body")
            expect(PenRecipe.frame.contains(outline.boundingBoxOfPath), "\(name): a \(line) line fits the shared frame")
        }
    }
}

// MARK: - Variants

private func testVariants() {
    var recipes: [(String, PenRecipe)] = []
    for (name, barrel) in [("classic", PenRecipe.classic), ("slim", .slim), ("straight", .straight), ("xencelabs", .xencelabs),
                           ("artPen2", .artPen2), ("fat", .straight.girth(1.3)), ("thin", .straight.girth(0.85))] {
        for count in 0...5 {
            for eraser in [false, true] {
                var r = barrel.buttons(count)
                r.eraser = eraser
                recipes.append(("\(name) \(count) buttons\(eraser ? ", eraser" : "")", r))
            }
        }
    }
    for (name, r) in recipes {
        let count = r.buttonShapes.count
        let expected: Int
        switch r.buttons {
        case .none: expected = 0
        case .single: expected = 1
        case let .separate(n): expected = n
        case let .rocker(dot): expected = dot ? 3 : 2
        case .pairAndDot, .slotAndRocker: expected = 3
        }
        expect(count == expected, "\(name): \(expected) buttons drawn (\(count))")
        expect(count <= 3, "\(name): at most three buttons, as the pane's parts allow")
        expect(Set(r.buttonShapes.map(\.number)) == Set((0..<count).map { $0 + 1 }), "\(name): buttons numbered from 1")
        // Buttons sit inside the body, apart from each other, button 1 nearest the tip.
        let body = r.body
        for (n, b) in r.buttonShapes {
            let box = b.boundingBoxOfPath
            for corner in [CGPoint(x: box.minX + 1, y: box.midY), CGPoint(x: box.maxX - 1, y: box.midY)] {
                expect(body.contains(corner), "\(name): button \(n) inside the body")
            }
        }
        // Toward the tip: a rocker's dot, then button 1, then on up.
        var order = r.buttonShapes.sorted { $0.number < $1.number }
        if r.buttons == .rocker(dot: true) || r.buttons == .pairAndDot { order.insert(order.removeLast(), at: 0) }
        let ys = order.map { $0.path.boundingBoxOfPath }
        for (a, b) in zip(ys, ys.dropFirst()) {
            expect(a.minY > b.maxY + 2, "\(name): buttons apart and in order from the tip")
        }
        // Each button's face sits one unit inside its slot.
        let faces = Dictionary(uniqueKeysWithValues: r.parts.compactMap { part, path -> (Int, CGRect)? in
            if case let .button(n) = part { return (n, path.boundingBoxOfPath) } else { return nil }
        })
        for (n, slot) in r.buttonShapes {
            let face = faces[n] ?? .null, s = slot.boundingBoxOfPath.insetBy(dx: r.line / 2, dy: r.line / 2)
            expect(near(face.minX, s.minX, 0.05) && near(face.maxX, s.maxX, 0.05) && near(face.minY, s.minY, 0.05)
                   && near(face.maxY, s.maxY, 0.05), "\(name): button \(n) face inset from its slot")
            // Filled everywhere but the rim: a lost edge shows as a gap well inside.
            let path = r.parts.first { $0.part == .button(n) }!.path, box = slot.boundingBoxOfPath
            let deep = slot.copy(strokingWithWidth: r.line + 0.4, lineCap: .round, lineJoin: .round, miterLimit: 4)
            let rim = slot.copy(strokingWithWidth: r.line - 0.4, lineCap: .round, lineJoin: .round, miterLimit: 4)
            var missing = 0, spilled = 0
            for i in 0..<24 {
                for j in 0..<48 {
                    let p = CGPoint(x: box.minX + box.width * (Double(i) + 0.5) / 24, y: box.minY + box.height * (Double(j) + 0.5) / 48)
                    guard slot.contains(p) else { continue }
                    if !deep.contains(p), !path.contains(p) { missing += 1 }
                    if rim.contains(p), path.contains(p) { spilled += 1 }
                }
            }
            expect(missing == 0 && spilled == 0, "\(name): button \(n) face fills its slot less the rim (\(missing) missing, \(spilled) on the rim)")
        }
        // A click at each part's center finds that part.
        for (part, path) in r.parts {
            let box = path.boundingBoxOfPath
            let center = CGPoint(x: box.midX, y: part == .tip ? r.coneTop + 6 : box.midY)
            expect(r.part(at: center) == part, "\(name): a click on \(part) finds it (\(String(describing: r.part(at: center))))")
        }
        expect(r.part(at: CGPoint(x: 0, y: 150)) == nil, "\(name): the bare barrel isn't a part")
        expect(PenRecipe.frame.contains(r.outline.boundingBoxOfPath), "\(name): outline fits the shared frame")
        expect(!r.bodyFill.isEmpty, "\(name): body drawn")
    }
}

testArtwork()
testVariants()
testLine()

finish()
