// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

// MARK: - DiagramFigure

/// What the diagram draws: a tablet from its layout, or a remote.
enum DiagramFigure: Equatable {
    /// Turned to the tablet's orientation, with `controls` set.
    case tablet(TabletFigure)
    case remote(RemoteFigure)

    func target(at point: CGPoint, in rect: CGRect, scale: CGFloat) -> ControlTarget? {
        switch self {
        case let .tablet(figure): figure.drawing(.bezel, in: rect, scale: scale).target(at: point)
        case let .remote(figure): figure.drawing(in: rect, scale: scale).target(at: point)
        }
    }
}

// MARK: - TabletDiagramView

/// The tablet drawn in the Buttons pane as it sits on the desk: its keys,
/// rings, and strips light while in use, and clicking one starts recording
/// in its row, as the pen diagram does. Drawn from the bezel layout with a
/// verified control map.
///
/// Thin non-equatable wrapper owning the pressed control, for the same
/// reason as `PenDiagramView`: a Form row swallows @State-driven re-renders
/// inside an EquatableView.
struct TabletDiagramView: View {
    let figure: DiagramFigure
    /// Bits of the controls in use; see `ControlTarget.bit`.
    let lit: UInt64
    /// Bits of the controls that have a row, so they answer clicks.
    let enabled: UInt64
    var onTap: ((ControlTarget) -> Void)? = nil
    /// The ID of a control's row, for scrolling to it.
    var rowID: (ControlTarget) -> AnyHashable = { $0 }
    /// Offered by right-clicking the surface: turns the assignments around
    /// without turning the tablet.
    var onTurnAround: (() -> Void)? = nil

    /// The control under a mouse press that started on it, darkened like a
    /// pushed button; dragging off it cancels.
    @State private var pressed: ControlTarget? = nil
    @Environment(\.displayScale) private var displayScale
    @Environment(\.scrollPaneTo) private var scrollPaneTo

    var body: some View {
        TabletDiagramCore(figure: figure, lit: lit, enabled: enabled, pressed: pressed)
            .equatable()
            .overlay {
                if onTap != nil {
                    GeometryReader { geo in
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let start = target(at: value.startLocation, in: geo.size)
                                    let current = target(at: value.location, in: geo.size)
                                    let held = (start != nil && current == start) ? start : nil
                                    if pressed != held { pressed = held }
                                }
                                .onEnded { value in
                                    pressed = nil
                                    if let start = target(at: value.startLocation, in: geo.size),
                                       target(at: value.location, in: geo.size) == start {
                                        scrollPaneTo(rowID(start))
                                        onTap?(start)
                                    }
                                })
                    }
                }
            }
            .overlay {
                if let onTurnAround {
                    GeometryReader { geo in
                        RightClickMenuHost { point in turnAroundMenu(at: point, in: geo.size, onTurnAround) }
                    }
                }
            }
            .modifier(DiagramAccessibility(onTurnAround: onTurnAround))
    }

    /// The surface's right-click menu; a right-click on a control offers nothing.
    private func turnAroundMenu(at point: CGPoint, in size: CGSize, _ action: @escaping () -> Void) -> NSMenu? {
        guard case let .tablet(tablet) = figure else { return nil }
        let d = tablet.drawing(.bezel, in: TabletDiagramCore.bounds(size), scale: displayScale)
        guard d.surface.contains(point), d.target(at: point) == nil else { return nil }
        let menu = NSMenu()
        let item = NSMenuItem(title: TurnCarry.turnAroundTitle,
                              action: #selector(RingMenuTarget.selectAction(_:)), keyEquivalent: "")
        item.target = RingMenuTarget.shared
        item.representedObject = RingMenuAction(action)
        menu.addItem(item)
        return menu
    }

    private func target(at point: CGPoint, in size: CGSize) -> ControlTarget? {
        guard let hit = figure.target(at: point, in: TabletDiagramCore.bounds(size), scale: displayScale), enabled & (1 << UInt64(hit.bit)) != 0 else { return nil }
        return hit
    }
}

/// Highlights and clicks are sighted-only, redundant with the binding rows,
/// which carry the accessible interface for this section. Only the
/// surface's command isn't anywhere else, so with one the drawing is a
/// single element offering it.
private struct DiagramAccessibility: ViewModifier {
    let onTurnAround: (() -> Void)?

    func body(content: Content) -> some View {
        if let onTurnAround {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Tablet"))
                .accessibilityAction(named: Text(TurnCarry.turnAroundTitle)) { onTurnAround() }
        } else {
            content.accessibilityHidden(true)
        }
    }
}

// MARK: - TabletDiagramCore

/// The drawn diagram, equatable over what it shows, so the pane's live
/// updates redraw it only when a lit control changes.
private struct TabletDiagramCore: View, Equatable {
    let figure: DiagramFigure
    let lit: UInt64
    let enabled: UInt64
    let pressed: ControlTarget?

    @Environment(\.controlActiveState) private var controlActiveState

    // Environment changes refresh the view on their own, so equality
    // compares only the drawn state.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        // SwiftUI compares views on the main actor.
        MainActor.assumeIsolated {
            a.lit == b.lit && a.enabled == b.enabled && a.pressed == b.pressed && a.figure == b.figure
        }
    }

    /// Where the body fits, leaving its edge clear of the frame.
    static func bounds(_ size: CGSize) -> CGRect {
        CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
    }

    var body: some View {
        let _ = BodyCounter.note("TabletDiagramCore")
        CGCanvas { context, size in
            let scale = max(context.environment.displayScale, 1)
            let rect = Self.bounds(size)
            let dark = context.environment.colorScheme == .dark
            let palette = TabletDiagramInk.Palette.diagram(dark: dark, accent: .windowAccent(controlActiveState))
            switch figure {
            case let .tablet(tablet):
                TabletDiagramInk.draw(tablet.drawing(.bezel, in: rect, scale: scale), palette: palette, lit: lit,
                                      pressed: pressed, scale: scale, in: &context)
            case let .remote(remote):
                remote.drawing(in: rect, scale: scale).draw(palette: palette, dark: dark, lit: lit,
                                                            pressed: pressed, in: &context)
            }
        }
    }
}

// MARK: - Remote ink

extension RemoteFigure.Drawing {
    /// The tablet diagram's anatomy: an outline ring, a cleared gap, then the
    /// body filled, with each part set into it. One line clears the edge two
    /// neighbors share.
    func draw(
        palette: TabletDiagramInk.Palette, dark: Bool, lit: UInt64, pressed: ControlTarget?,
        in context: inout CGCanvas.Context
    ) {
        func rounded(_ inset: CGFloat) -> Path {
            Path(roundedRect: body.insetBy(dx: inset, dy: inset), cornerRadius: max(cornerRadius - inset, 0))
        }
        var outline = rounded(0)
        outline.addPath(rounded(line))
        context.fill(outline, with: .color(palette.ink), style: FillStyle(eoFill: true))

        // A dark screen, against either body.
        let screen = Color.primary.opacity(dark ? 0.15 : 0.87)
        let evenOdd = FillStyle(eoFill: true)
        context.drawLayer { layer in
            layer.fill(rounded(2 * line), with: .color(palette.ink))
            layer.blendMode = .destinationOut
            for part in parts { layer.fill(Path(part.path), with: .color(.black), style: evenOdd) }
            layer.blendMode = .normal
            for part in parts {
                let on = part.target.map { lit & (1 << UInt64($0.bit)) != 0 } ?? false
                let face = part.target == nil ? screen : on ? palette.accent : palette.face
                layer.fill(Path(part.path), with: .color(face), style: evenOdd)
                if let target = part.target, target == pressed {
                    // Pushed-button feedback, like AppKit's press state.
                    layer.fill(Path(part.path), with: .color(.primary.opacity(0.15)), style: evenOdd)
                }
            }
            layer.blendMode = .destinationOut
            for part in parts {
                layer.stroke(Path(part.path), with: .color(.black),
                             style: StrokeStyle(lineWidth: line, lineJoin: .round))
            }
        }
    }
}
