// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// Read-only, selectable text laid out in blocks: headings, paragraphs,
/// bullets whose wrapped lines hang under the text, aligned label-value
/// fields, and labeled rows. SwiftUI `Text` ignores paragraph indents on
/// macOS 13–15, so this wraps one `NSTextView`. One view holds every
/// block, so a selection spans them and a copy comes out as plain text.
///
/// Inline styling rides on the block's `AttributedString`: Markdown's
/// bold, italic, code, and links (see `markdown(_:)`), and AppKit
/// foreground colors.
struct DocumentText: NSViewRepresentable {

    enum Block: Hashable {
        case heading(AttributedString, level: Int)
        case paragraph(AttributedString)
        case bullet(AttributedString)
        /// Lines of "label : value", aligned to one value column; wrapped
        /// values hang under it. Other lines keep their text and hang under
        /// their leading spaces or "• ".
        case fields(String)
        /// A label in its own column, then lines beside it.
        case row(label: AttributedString, lines: [AttributedString])
    }

    struct Style: Hashable {
        var size: CGFloat = 13
        var monospaced = false
        /// Multiplies `size` by the Text Size preference. Help sizes itself.
        var scalesWithTextSize = true
        var lineSpacing: CGFloat = 0
        /// Space above a paragraph or row, in multiples of `size`.
        var paragraphGap: CGFloat = 0.6
        /// Accent-colored headings with Help's spacing.
        var accentHeadings = false
        /// Space above a row, in multiples of `size`.
        var rowGap: CGFloat = 0.6
        /// A row's indent and label column, in points at standard size.
        var rowInset: CGFloat = 0
        var rowColumn: CGFloat = 68
    }

    let blocks: [Block]
    var style = Style()
    /// Reports whether the selection is non-empty, as it changes.
    var onSelectionChange: ((Bool) -> Void)?

    // MARK: - NSViewRepresentable

    func makeNSView(context: Context) -> NSTextView {
        // TextKit 1: its used rect gives an exact height for sizeThatFits.
        let view = MarkerQuietTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.delegate = context.coordinator
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        context.coordinator.onSelectionChange = onSelectionChange
        let scale = style.scalesWithTextSize ? context.environment.textScale : 1
        // SwiftUI calls this for unrelated reasons; rebuilding the text
        // would clear the selection, so rebuild only when the input changes.
        let key = Key(blocks: blocks, style: style, scale: scale)
        guard key != context.coordinator.key else { return }
        context.coordinator.key = key
        view.textStorage?.setAttributedString(Self.render(blocks, style: style, scale: scale))
        // New text may leave no selection without a selection notice; report
        // it after this update, since SwiftUI state can't change during one.
        let coordinator = context.coordinator
        DispatchQueue.main.async { coordinator.selectionChanged(in: view) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: NSTextView, context: Context) -> CGSize? {
        guard let container = view.textContainer, let layout = view.layoutManager else { return nil }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 10_000
        container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        return CGSize(width: proposal.width == nil ? ceil(used.width) : width, height: ceil(used.height))
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var key: Key?
        var onSelectionChange: ((Bool) -> Void)?
        private var hadSelection = false

        func textViewDidChangeSelection(_ note: Notification) {
            guard let view = note.object as? NSTextView else { return }
            selectionChanged(in: view)
        }

        func selectionChanged(in view: NSTextView) {
            let has = view.selectedRanges.contains { $0.rangeValue.length > 0 }
            guard has != hadSelection else { return }
            hadSelection = has
            onSelectionChange?(has)
        }
    }

    struct Key: Equatable {
        let blocks: [Block]
        let style: Style
        let scale: CGFloat
    }

    // MARK: - Markdown

    /// Blocks from Markdown, read by Foundation's parser: headings, list
    /// items, paragraphs, and code blocks (as fields).
    static func markdown(_ source: String) -> [Block] {
        guard let parsed = try? AttributedString(
            markdown: source, options: .init(interpretedSyntax: .full))
        else { return [.paragraph(AttributedString(source))] }

        var blocks: [Block] = []
        var current: (id: Int, intent: PresentationIntent, text: AttributedString)?

        func flush() {
            guard let (_, intent, text) = current else { return }
            current = nil
            var kind: Block?
            for component in intent.components {
                switch component.kind {
                case .header(let level): kind = .heading(text, level: level)
                case .listItem: kind = kind ?? .bullet(text)
                case .codeBlock: kind = .fields(String(text.characters).trimmingCharacters(in: .newlines))
                default: break
                }
            }
            blocks.append(kind ?? .paragraph(text))
        }

        for run in parsed.runs {
            guard let intent = run.presentationIntent, let block = intent.components.first else { continue }
            if current?.id != block.identity { flush() }
            var piece = AttributedString(parsed[run.range])
            piece.presentationIntent = nil
            // A hard break stays inside its paragraph.
            if run.inlinePresentationIntent?.contains(.lineBreak) == true { piece = AttributedString("\u{2028}") }
            if current == nil { current = (block.identity, intent, piece) } else { current!.text += piece }
        }
        flush()
        return blocks
    }

    // MARK: - Rendering

    static func render(_ blocks: [Block], style: Style, scale: CGFloat) -> NSAttributedString {
        let size = style.size * scale
        let body = style.monospaced
            ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            : NSFont.systemFont(ofSize: size)
        let out = NSMutableAttributedString()

        func paragraph(before: CGFloat, first: CGFloat = 0, head: CGFloat = 0, tab: CGFloat? = nil) -> NSMutableParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.lineSpacing = style.lineSpacing
            p.paragraphSpacingBefore = out.length == 0 ? 0 : before
            p.firstLineHeadIndent = first
            p.headIndent = head
            p.tabStops = tab.map { [NSTextTab(textAlignment: .natural, location: $0)] } ?? []
            return p
        }

        func append(_ text: NSAttributedString, _ para: NSParagraphStyle) {
            if out.length > 0 { out.append(NSAttributedString(string: "\n")) }
            let start = out.length
            out.append(text)
            out.addAttribute(.paragraphStyle, value: para, range: NSRange(location: start, length: text.length))
        }

        for block in blocks {
            switch block {
            case .heading(let text, let level):
                let font = NSFont.systemFont(
                    ofSize: size + (style.accentHeadings ? 2 : 0) + (level == 1 ? 2 : 0), weight: .semibold)
                let color = style.accentHeadings ? headingColor : NSColor.labelColor
                let gap = style.accentHeadings ? size * 3 * (level == 1 ? 1.15 : 1) : size * 0.8
                let para = paragraph(before: gap)
                para.paragraphSpacing = size * 0.35
                append(inline(text, font: font, color: color), para)

            case .paragraph(let text):
                append(inline(text, font: body), paragraph(before: size * style.paragraphGap))

            case .bullet(let text):
                let indent = ceil(("•" as NSString).size(withAttributes: [.font: body]).width) + 6
                let line = NSMutableAttributedString(
                    string: "•\t", attributes: [.font: body, .foregroundColor: NSColor.secondaryLabelColor, .listMarker: true])
                line.append(inline(text, font: body))
                let para = paragraph(before: size * 0.3, head: indent, tab: indent)
                para.textLists = [NSTextList(markerFormat: .disc, options: 0)]
                append(line, para)

            case .fields(let text):
                for (index, line) in alignFields(text, font: body).enumerated() {
                    let attributed = NSMutableAttributedString(
                        string: line.text, attributes: [.font: body, .foregroundColor: NSColor.labelColor])
                    if let (at, kern) = line.kern { attributed.addAttribute(.kern, value: kern, range: NSRange(location: at, length: 1)) }
                    append(attributed, paragraph(before: index == 0 ? size * style.paragraphGap : 0, head: line.hang))
                }

            case .row(let label, let lines):
                let inset = style.rowInset * scale
                let column = inset + style.rowColumn * scale
                for (index, text) in lines.enumerated() {
                    let line = NSMutableAttributedString()
                    if index == 0 {
                        line.append(inline(label, font: body))
                        line.append(NSAttributedString(string: "\t", attributes: [.font: body]))
                    }
                    line.append(inline(text, font: body))
                    append(line, paragraph(
                        before: index == 0 ? size * style.rowGap : size * 0.15,
                        first: index == 0 ? inset : column, head: column, tab: column))
                }
            }
        }
        return out
    }

    /// Pads each "label : value" line so every value starts in one column.
    /// Whole spaces keep the alignment in a copy; a kern on the space before
    /// the colon adds the fraction a script's glyph widths leave over.
    private static func alignFields(_ text: String, font: NSFont) -> [(text: String, kern: (Int, CGFloat)?, hang: CGFloat)] {
        func width(_ s: String) -> CGFloat { (s as NSString).size(withAttributes: [.font: font]).width }
        let space = width(" ")
        let lines = text.components(separatedBy: "\n")
        let fields: [(label: String, value: String)?] = lines.map { line in
            guard let colon = line.range(of: ": "), line.first.map({ !$0.isWhitespace }) == true else { return nil }
            let label = line[..<colon.lowerBound].trimmingCharacters(in: .whitespaces)
            return label.isEmpty ? nil : (label, String(line[colon.upperBound...]))
        }
        let column = fields.compactMap { $0.map { width($0.label) } }.max() ?? 0

        return zip(lines, fields).map { line, field in
            guard let field else {
                // Under a "• " or the leading spaces.
                let ns = line as NSString
                let bullet = ns.range(of: "• ")
                let end = bullet.location == NSNotFound ? line.prefix(while: { $0 == " " }).utf16.count : bullet.upperBound
                return (line, nil, end > 0 && end < ns.length ? ceil(width(ns.substring(to: end))) : 0)
            }
            let gap = max(0, column - width(field.label))
            let count = Int((gap / space).rounded(.down))
            let prefix = field.label + String(repeating: " ", count: count) + " : "
            let kern = gap - CGFloat(count) * space
            let at = (field.label as NSString).length + count
            return (prefix + field.value, kern > 0.01 ? (at, kern) : nil, ceil(width(prefix) + kern))
        }
    }

    /// Inline Markdown intents and AppKit colors to AppKit attributes.
    private static func inline(_ text: AttributedString, font: NSFont, color: NSColor = .labelColor) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            var traits: NSFontDescriptor.SymbolicTraits = []
            if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
            if intent.contains(.emphasized) { traits.insert(.italic) }
            var runFont = intent.contains(.code)
                ? NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.95, weight: .regular)
                : font
            if !traits.isEmpty {
                runFont = NSFont(descriptor: runFont.fontDescriptor.withSymbolicTraits(traits), size: runFont.pointSize) ?? runFont
            }
            var attrs: [NSAttributedString.Key: Any] = [
                .font: runFont, .foregroundColor: run.appKit.foregroundColor ?? color,
            ]
            if let link = run.link { attrs[.link] = link }
            out.append(NSAttributedString(string: String(text[run.range].characters), attributes: attrs))
        }
        return out
    }

    /// The system accent, darkened in light mode where pale accents
    /// (yellow, orange) would be unreadable as text.
    private static let headingColor = NSColor(name: nil) { appearance in
        let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .controlAccentColor
        guard appearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua else { return accent }
        return accent.blended(withFraction: 0.45, of: .black) ?? accent
    }
}

extension NSAttributedString.Key {
    /// Marks a bullet that VoiceOver skips.
    static let listMarker = NSAttributedString.Key("MockTabListMarker")
}

/// Reads bullets to VoiceOver as spaces, so it speaks the words and not
/// "bullet". Same length, so ranges still match the visible text.
final class MarkerQuietTextView: NSTextView {
    private func quiet(_ text: NSAttributedString) -> NSMutableAttributedString {
        let out = NSMutableAttributedString(attributedString: text)
        out.enumerateAttribute(.listMarker, in: NSRange(location: 0, length: out.length)) { value, range, _ in
            guard value != nil else { return }
            out.replaceCharacters(in: NSRange(location: range.location, length: 1), with: " ")
        }
        return out
    }

    override func accessibilityValue() -> String? {
        textStorage.map { quiet($0).string } ?? super.accessibilityValue()
    }

    override func accessibilityString(for range: NSRange) -> String? {
        accessibilityAttributedString(for: range)?.string
    }

    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        guard let storage = textStorage, NSMaxRange(range) <= storage.length else {
            return super.accessibilityAttributedString(for: range)
        }
        return quiet(storage.attributedSubstring(from: range))
    }
}

extension AttributedString {
    /// Plain text in an AppKit color, for `DocumentText` blocks.
    init(_ string: String, color: NSColor) {
        self.init(string)
        self[AttributeScopes.AppKitAttributes.ForegroundColorAttribute.self] = color
    }
}
