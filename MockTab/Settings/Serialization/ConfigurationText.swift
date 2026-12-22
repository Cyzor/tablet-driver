// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Reads a configuration file's text into its top-level object, forgiving
/// what editors, sync tools, and hand edits do to plain text. Each step runs
/// only when the stricter ones fail, so a clean file reads exactly as written.
enum ConfigurationText {
    /// The file's top-level object, or nil when no reading finds one.
    static func object(from data: Data) -> [String: Any]? {
        if let root = parse(data, json5: false) { return root }
        guard var text = decode(data) else { return nil }
        text = trimmed(text)
        if let root = parseText(text) { return root }
        // TextEdit's smart quotes, straightened only when nothing else works,
        // so a clean file keeps curly quotes inside its names.
        let straight = text.replacingOccurrences(of: "[“”„‟]", with: "\"", options: .regularExpression)
        return straight == text ? nil : parseText(straight)
    }

    /// Whether the text starts like an object, so a file that can't be read
    /// at all counts as damaged rather than as some other kind of file.
    static func looksLikeJSON(_ data: Data) -> Bool {
        guard let text = decode(data.prefix(256)) else { return false }
        return text.first { !$0.isWhitespace && $0 != "\u{FEFF}" } == "{"
    }

    /// A number written as a number or as text, such as a hand-edited version.
    /// Nil when it won't fit an `Int`, since callers convert it to one.
    static func number(_ value: Any?) -> Double? {
        let number: Double?
        switch value {
        case let n as NSNumber where CFGetTypeID(n) != CFBooleanGetTypeID(): number = n.doubleValue
        case let s as String: number = Double(s.trimmingCharacters(in: .whitespaces))
        default: number = nil
        }
        return number.flatMap { Int(exactly: $0.rounded(.towardZero)) == nil ? nil : $0 }
    }

    private static func parseText(_ text: String) -> [String: Any]? {
        let data = Data(text.utf8)
        if let root = parse(data, json5: false) ?? parse(data, json5: true) { return root }
        // Anything after the object, such as a stray paste, is left out.
        guard let first = firstObject(in: text), first.count < text.count else { return nil }
        let cut = Data(first.utf8)
        return parse(cut, json5: false) ?? parse(cut, json5: true)
    }

    private static func parse(_ data: Data, json5: Bool) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data, options: json5 ? [.json5Allowed] : [])) as? [String: Any]
    }

    /// The text in whichever encoding it was saved: UTF-8 or UTF-16 by its
    /// byte-order mark or zero bytes, otherwise Windows Latin-1, which
    /// decodes any bytes an older editor may have written.
    private static func decode(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(4))
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        if bytes.count >= 2, bytes[0] == 0 || bytes[1] == 0 {
            return String(data: data, encoding: bytes[0] == 0 ? .utf16BigEndian : .utf16LittleEndian)
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)
    }

    /// Without a byte-order mark, and without the zero bytes and whitespace
    /// some sync tools leave at the end.
    private static func trimmed(_ text: String) -> String {
        var t = Substring(text)
        if t.first == "\u{FEFF}" { t = t.dropFirst() }
        while let last = t.last, last.isWhitespace || last == "\0" { t = t.dropLast() }
        return String(t)
    }

    /// The first complete `{…}` in the text, skipping braces inside strings.
    private static func firstObject(in text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var quote: Character?
        var escaped = false
        var i = start
        while i < text.endIndex {
            let c = text[i]
            if let q = quote {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "{" {
                depth += 1
            } else if c == "}" {
                depth -= 1
                if depth == 0 { return String(text[start...i]) }
            }
            i = text.index(after: i)
        }
        return nil
    }
}
