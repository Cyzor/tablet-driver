// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics

// MARK: - RemoteFigure

/// A remote drawn lying down, its dial or ring at the right, which is how
/// Quick Keys are numbered. The numbers come from the original artwork, which
/// stands up, 114 × 266 units: x runs outward from the remote's axis, and the
/// left side mirrors the right. `Plot` turns it a quarter clockwise.
enum RemoteFigure: Equatable {
    case quickKeys
    case expressKeyRemote

    /// The Quick Keys' Mode button comes after its eight keys.
    static let quickKeysModeSlot = 8

    /// The ExpressKey Remote's key 17 comes after the 16 express-key slots,
    /// in the first bezel slot.
    static func remoteTarget(slot: Int) -> ControlTarget {
        slot < 16 ? .expressKey(slot) : .bezel(0)
    }

    struct Part: Equatable {
        /// Fills by the even-odd rule. Neighbors share an edge, and the line
        /// between them is drawn over it.
        var path: CGPath
        /// Nil for the screen.
        var target: ControlTarget?
    }

    struct Drawing: Equatable {
        var body: CGRect
        var cornerRadius: CGFloat
        /// The width of the outline and of every gap.
        var line: CGFloat
        var parts: [Part]

        func target(at point: CGPoint) -> ControlTarget? {
            parts.first { $0.path.contains(point, using: .evenOdd) }?.target
        }
    }

    /// Lays the figure out centered in `rect`, with straight edges on whole pixels.
    func drawing(in rect: CGRect, scale: CGFloat) -> Drawing {
        let plot = Plot(rect: rect, scale: scale)
        return Drawing(
            body: plot.body, cornerRadius: 19 * plot.unit, line: plot.line,
            parts: self == .quickKeys ? Self.quickKeysParts(plot) : Self.expressKeyRemoteParts(plot))
    }

    // MARK: Quick Keys

    private static func quickKeysParts(_ p: Plot) -> [Part] {
        let rows = [86.54, 119.27, 152.01, 184.74, 217.47]
        let inner = 22.24, outer = 41.51
        var parts = [
            Part(path: p.circle(45.98, 12.33), target: .ringCenter(0)),
            Part(path: p.annulus(45.98, 30.75, 12.33), target: .dial(0)),
        ]
        // 1 to 4 run along the top and 5 to 8 along the bottom, from the foot.
        for (side, first) in [(-1.0, 0), (1.0, 4)] {
            for row in 0..<4 {
                let path = p.box(side * inner, rows[row], side * outer, rows[row + 1], rounding: [
                    row == 0 ? .outerTop : nil, row == 3 ? .outerBottom : nil,
                ].compactMap { $0 }, radius: 6.63)
                parts.append(Part(path: path, target: .expressKey(first + 3 - row)))
            }
        }
        parts.append(Part(path: p.box(-11.12, 226.54, 11.12, 241.66, rounding: Plot.Corner.allCases, radius: 1.96),
                          target: .expressKey(quickKeysModeSlot)))
        parts.append(Part(path: p.box(-inner, rows[0], inner, rows[4]), target: nil))
        return parts
    }

    // MARK: ExpressKey Remote

    private static func expressKeyRemoteParts(_ p: Plot) -> [Part] {
        let ringY = 65.49, hub = 12.28, ring = 29.86, rim = 44.11
        var parts = [
            Part(path: p.circle(ringY, hub), target: .ringCenter(0)),
            Part(path: p.annulus(ringY, ring, hub), target: .ring(0)),
        ]
        // In the artwork: left, right, and bottom take a quarter turn each,
        // and two keys share the top.
        let around: [(slot: Int, from: Double, to: Double)] = [
            (0, 135, 225), (1, 225, 270), (2, 270, 315), (3, -45, 45), (4, 45, 135),
        ]
        for key in around {
            parts.append(Part(path: p.sector(ringY, rim, ring, from: key.from, to: key.to),
                              target: remoteTarget(slot: key.slot)))
        }

        let inner = 18.15, outer = 40.6
        for (side, slots) in [(-1.0, [5, 8, 11, 15]), (1.0, [7, 10, 13, 16])] {
            // The top key follows the curve of the keys around the ring.
            let top = p.path { path, at in
                path.move(to: at(side * outer, 131.82))
                path.addLine(to: at(side * outer, 99.92))
                path.addCurve(to: at(side * 37.72, 98.81), control1: at(side * outer, 98.41),
                              control2: at(side * 38.74, 97.69))
                path.addQuadCurve(to: at(side * 19.21, 111.8), control: at(side * 29.56, 107.73))
                path.addCurve(to: at(side * inner, 113.35), control1: at(side * 18.57, 112.05),
                              control2: at(side * inner, 112.66))
                path.addLine(to: at(side * inner, 131.82))
            }
            // The bottom keys meet under the inner column.
            let bottom = p.path { path, at in
                path.move(to: at(side * outer, 205.41))
                path.addLine(to: at(side * outer, 226.57))
                path.addCurve(to: at(side * 22.86, 244.31), control1: at(side * outer, 236.2),
                              control2: at(side * 31.98, 244.31))
                path.addLine(to: at(0, 244.31))
                path.addLine(to: at(0, 223.37))
                path.addCurve(to: at(side * inner, 205.41), control1: at(side * 10.02, 223.37),
                              control2: at(side * inner, 215.33))
            }
            let paths = [top, p.box(side * inner, 131.82, side * outer, 167.75),
                         p.box(side * inner, 167.75, side * outer, 205.41), bottom]
            for (path, slot) in zip(paths, slots) { parts.append(Part(path: path, target: remoteTarget(slot: slot))) }
        }

        // The inner column's ends are half circles.
        let rows = [119.86, 144.15, 167.75, 191.34, 215.63], half = 11.2
        for (row, slot) in [6, 9, 12, 14].enumerated() {
            let corners: [Plot.Corner] = row == 0 ? [.innerTop, .outerTop] : row == 3 ? [.innerBottom, .outerBottom] : []
            parts.append(Part(path: p.box(-half, rows[row], half, rows[row + 1], rounding: corners, radius: half),
                              target: remoteTarget(slot: slot)))
        }
        return parts
    }
}

// MARK: - Plot

/// Turns the artwork's units into points, and the artwork a quarter clockwise,
/// so its top is at the right. Edges land where a line centered on them covers
/// whole pixels, the same distance out on either side.
private struct Plot {
    /// The corners of a box, by which of its two sides they're on.
    enum Corner: CaseIterable { case innerTop, outerTop, innerBottom, outerBottom }

    /// The outline's outer edge in the artwork.
    private static let top = 2.2, width = 108.0, height = 261.2

    let body: CGRect
    let line: CGFloat
    let unit: CGFloat
    private let scale: CGFloat
    private let axis: CGFloat
    /// Half a pixel for a line an odd number of pixels wide.
    private let half: CGFloat

    init(rect: CGRect, scale: CGFloat) {
        self.scale = scale
        // Everything below is in pixels until stored.
        let unit = min(rect.width / Self.height, rect.height / Self.width) * scale
        let line = (DiagramLine.width(scale: scale) * scale).rounded()
        half = line.truncatingRemainder(dividingBy: 2) == 0 ? 0 : 0.5
        axis = (rect.midY * scale - half).rounded(.down) + half
        let reach = (Self.width / 2 * unit - half).rounded(.down) + half
        let long = (Self.height * unit).rounded(.down)
        let x = (rect.midX * scale - long / 2).rounded()
        body = CGRect(x: x / scale, y: (axis - reach) / scale, width: long / scale, height: 2 * reach / scale)
        self.line = line / scale
        self.unit = unit / scale
    }

    private func point(_ x: Double, _ y: Double) -> CGPoint {
        let out = (abs(x) * unit * scale).rounded()
        let down = ((y - Self.top) * unit * scale - half).rounded() + half
        return CGPoint(x: body.maxX - down / scale, y: (axis + (x < 0 ? -out : out)) / scale)
    }

    func path(_ build: (CGMutablePath, (Double, Double) -> CGPoint) -> Void) -> CGPath {
        let path = CGMutablePath()
        build(path, point)
        path.closeSubpath()
        return path
    }

    /// A box from its inner side at `x0` to its outer side at `x1`.
    func box(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double,
             rounding corners: [Corner] = [], radius: Double = 0) -> CGPath {
        let innerTop = point(x0, y0), outerTop = point(x1, y0)
        let outerBottom = point(x1, y1), innerBottom = point(x0, y1)
        let limit = min(abs(outerTop.y - innerTop.y) / 2, abs(innerBottom.x - innerTop.x))
        func round(_ corner: Corner) -> CGFloat { corners.contains(corner) ? min(radius * unit, limit) : 0 }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: (innerTop.x + innerBottom.x) / 2, y: innerTop.y))
        path.addArc(tangent1End: innerTop, tangent2End: outerTop, radius: round(.innerTop))
        path.addArc(tangent1End: outerTop, tangent2End: outerBottom, radius: round(.outerTop))
        path.addArc(tangent1End: outerBottom, tangent2End: innerBottom, radius: round(.outerBottom))
        path.addArc(tangent1End: innerBottom, tangent2End: innerTop, radius: round(.innerBottom))
        path.closeSubpath()
        return path
    }

    func circle(_ y: Double, _ radius: Double) -> CGPath {
        let center = point(0, y), r = radius * unit
        return CGPath(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r), transform: nil)
    }

    func annulus(_ y: Double, _ outer: Double, _ inner: Double) -> CGPath {
        let path = CGMutablePath()
        path.addPath(circle(y, outer))
        path.addPath(circle(y, inner))
        return path
    }

    /// Part of an annulus, in the artwork's degrees clockwise from its right.
    func sector(_ y: Double, _ outer: Double, _ inner: Double, from: Double, to: Double) -> CGPath {
        let center = point(0, y), start = (from + 90) * .pi / 180, end = (to + 90) * .pi / 180
        let path = CGMutablePath()
        path.addArc(center: center, radius: outer * unit, startAngle: start, endAngle: end, clockwise: false)
        path.addArc(center: center, radius: inner * unit, startAngle: end, endAngle: start, clockwise: true)
        path.closeSubpath()
        return path
    }
}
