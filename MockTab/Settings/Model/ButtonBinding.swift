// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Carbon
import Combine
import Foundation
import os

// MARK: - OpenTargetNames

/// Finder's names for the files Open actions name. Finder's answer can wait on
/// an unreachable drive, so a background lookup gets it, and the path supplies
/// the name until then. Views that show one observe `shared`.
@MainActor
final class OpenTargetNames: ObservableObject {
    static let shared = OpenTargetNames()

    /// Counts names that turned out different from the one shown.
    @Published private(set) var changes = 0

    private struct Names {
        var known: [String: String] = [:]
        var pending: Set<String> = []
    }
    private nonisolated static let names = OSAllocatedUnfairLock(initialState: Names())

    nonisolated static func name(forPath path: String) -> String {
        if let name = names.withLock({ $0.known[path] }) { return name }
        lookUp(path)
        return nameInPath(path)
    }

    /// Asks Finder again. One lookup per path runs at a time.
    nonisolated static func lookUp(_ path: String) {
        guard names.withLock({ $0.pending.insert(path).inserted }) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let name = FileManager.default.displayName(atPath: path)
            let changed = names.withLock { names in
                names.pending.remove(path)
                return (names.known.updateValue(name, forKey: path) ?? nameInPath(path)) != name
            }
            guard changed else { return }
            Task { @MainActor in shared.changes += 1 }
        }
    }

    private nonisolated static func nameInPath(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}

// MARK: - ButtonBinding

/// A hardware button assignment: a predefined click action, a recorded key combo, or nothing.
struct ButtonBinding: Codable, Equatable {

    enum Kind: String, Codable {
        // `middleClickWithTip` is the middle click a tip contact fires under
        // Require Contact. It left the menu; saved ones load as `middleClick`.
        case none, leftClick, clickLock, rightClick, middleClick, middleClickWithTip, eraser, keyCombo,
            displayToggle, doubleClick, spacebar, ringCycle, ringSelectSlot, scrollDrag,
            relativeModeToggle, spanDisplaysToggle,
            // Second ring/dial's own mode-cycle actions (PTK-670/870's two
            // independent mechanical dials) — see touchRingActiveSlotIndex2.
            ringCycle2, ringSelectSlot2,
            // Open this device's settings window; open `target`, an app,
            // document, or link.
            showSettings, open
    }

    var kind: Kind = .none {
        didSet { unrecognizedKind = nil }
    }
    var keyCode: UInt16 = 0
    var modifierFlags: UInt64 = 0  // CGEventFlags raw value
    var keyLabel: String = ""  // display string for the key (e.g. "Z", "↩", "Space")
    /// What `.open` opens: a file URL for an app or document, or a link.
    /// Written only when set, so other kinds encode as they always have.
    var target: String = ""

    /// Fields a future app version added that this build doesn't know about.
    /// Preserved verbatim on re-encode — see TabletSettings.Profile.unknownFields.
    private var unknownFields: [String: JSONValue] = [:]

    /// A kind from a newer build. It acts as `.none` here, or as the pen
    /// action's default through `decode(_:orDefault:)`, but is written back
    /// unchanged, so one new action can't fail a whole saved array of
    /// bindings. Cleared when the user picks another kind.
    private var unrecognizedKind: String?

    /// The stored kind when this build can't read it, for diagnostics.
    var unrecognizedKindName: String? { unrecognizedKind }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case kind, keyCode, modifierFlags, keyLabel, target
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawKind = try c.decode(String.self, forKey: .kind)
        kind = rawKind == Kind.middleClickWithTip.rawValue
            ? .middleClick : Kind(rawValue: rawKind) ?? .none
        unrecognizedKind = Kind(rawValue: rawKind) == nil ? rawKind : nil
        keyCode = try c.decode(UInt16.self, forKey: .keyCode)
        modifierFlags = try c.decode(UInt64.self, forKey: .modifierFlags)
        keyLabel = try c.decode(String.self, forKey: .keyLabel)
        target = try c.decodeIfPresent(String.self, forKey: .target) ?? ""
        unknownFields = try UnknownFieldsCodec.captureUnknown(
            from: decoder, knownKeys: Set(CodingKeys.allCases.map(\.rawValue)))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(unrecognizedKind ?? kind.rawValue, forKey: .kind)
        try c.encode(keyCode, forKey: .keyCode)
        try c.encode(modifierFlags, forKey: .modifierFlags)
        try c.encode(keyLabel, forKey: .keyLabel)
        if !target.isEmpty { try c.encode(target, forKey: .target) }
        try UnknownFieldsCodec.encodeUnknown(unknownFields, to: encoder)
    }

    static func == (lhs: ButtonBinding, rhs: ButtonBinding) -> Bool {
        lhs.kind == rhs.kind && lhs.unrecognizedKind == rhs.unrecognizedKind
            && lhs.keyCode == rhs.keyCode
            && lhs.modifierFlags == rhs.modifierFlags && lhs.keyLabel == rhs.keyLabel
            && lhs.target == rhs.target
    }

    // MARK: Presets

    static let none = ButtonBinding()
    static let leftClick = ButtonBinding(kind: .leftClick)
    static let rightClick = ButtonBinding(kind: .rightClick)
    static let middleClick = ButtonBinding(kind: .middleClick)
    static let eraser = ButtonBinding(kind: .eraser)
    static let doubleClick = ButtonBinding(kind: .doubleClick)
    static let spacebar = ButtonBinding(kind: .spacebar)
    static let scrollDrag = ButtonBinding(kind: .scrollDrag)

    // MARK: Init

    init(
        kind: Kind = .none, keyCode: UInt16 = 0,
        modifierFlags: UInt64 = 0, keyLabel: String = ""
    ) {
        self.kind = kind
        self.keyCode = keyCode
        self.modifierFlags = modifierFlags
        self.keyLabel = keyLabel
    }

    /// An `.open` binding for an app, document, folder, or link. `name`
    /// labels a link whose text means nothing to people, such as a macro's.
    init(opening url: URL, named name: String = "") {
        kind = .open
        target = url.absoluteString
        keyLabel = name
    }

    /// What `.open` opens, or nil when `target` isn't a URL.
    var openURL: URL? {
        guard kind == .open, !target.isEmpty else { return nil }
        return URL(string: target)
    }

    /// False when an `.open` binding names a file that's gone or in the
    /// Trash, or a link no app on this Mac opens.
    var openTargetExists: Bool {
        guard let url = openURL else { return kind != .open }
        // As ButtonOpenAction.canOpen, which harnesses build without this file.
        guard url.isFileURL else { return NSWorkspace.shared.urlForApplication(toOpen: url) != nil }
        var relationship = FileManager.URLRelationship.other
        try? FileManager.default.getRelationship(&relationship, of: .trashDirectory, in: .allDomainsMask, toItemAt: url)
        return FileManager.default.fileExists(atPath: url.path) && relationship != .contains
    }

    /// Modifier-only binding. The empty `keyLabel` tells InputInjector to post
    /// `.flagsChanged`; `keyCode` is the primary modifier's left-side key.
    init(modifierOnly flags: NSEvent.ModifierFlags) {
        kind = .keyCombo
        keyLabel = ""
        var f = CGEventFlags()
        if flags.contains(.command) { f.insert(.maskCommand) }
        if flags.contains(.shift) { f.insert(.maskShift) }
        if flags.contains(.option) { f.insert(.maskAlternate) }
        if flags.contains(.control) { f.insert(.maskControl) }
        modifierFlags = f.rawValue
        if flags.contains(.command) {
            keyCode = 55
        }  // kVK_Command
        else if flags.contains(.shift) {
            keyCode = 56
        }  // kVK_Shift
        else if flags.contains(.option) {
            keyCode = 58
        }  // kVK_Option
        else if flags.contains(.control) {
            keyCode = 59
        }  // kVK_Control
        else {
            keyCode = 0
        }
    }

    /// Build a key-combo binding from a captured NSEvent keyDown.
    init(fromKey event: NSEvent) {
        kind = .keyCombo
        keyCode = event.keyCode
        // Map NSEvent.ModifierFlags → CGEventFlags raw value.
        let ns = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var f = CGEventFlags()
        if ns.contains(.command) { f.insert(.maskCommand) }
        if ns.contains(.shift) { f.insert(.maskShift) }
        if ns.contains(.option) { f.insert(.maskAlternate) }
        if ns.contains(.control) { f.insert(.maskControl) }
        modifierFlags = f.rawValue
        keyLabel = ButtonBinding.charLabel(keyCode: event.keyCode, modifiers: ns)
    }

    // MARK: Mouse button helper

    /// The CGMouseButton this binding maps to, if it's a click action.
    /// Returns nil for keystroke or .none bindings.
    var mouseButton: CGMouseButton? {
        switch kind {
        case .leftClick: return .left
        case .rightClick: return .right
        case .middleClick, .middleClickWithTip: return .center
        default: return nil
        }
    }

    // MARK: Display

    var displayLabel: String {
        switch kind {
        case .none: return String(localized: "None", comment: "No value: a button with no action, or no active profile")
        case .leftClick:
            return String(localized: "Left Click", comment: "Button action: left mouse click")
        case .clickLock:
            return String(
                localized: "Click Lock",
                comment: "Button action: press once to hold the left mouse button, press again to release")
        case .rightClick:
            return String(localized: "Right Click", comment: "Button action: right mouse click")
        case .middleClick, .middleClickWithTip:
            return String(localized: "Middle Click", comment: "Button action: middle mouse click")
        case .eraser:
            return String(localized: "Eraser", comment: "Button action: switch to eraser tool")
        case .displayToggle:
            return String(
                localized: "Toggle Display", comment: "Button action: cycle through displays")
        case .doubleClick:
            return String(localized: "Double Click", comment: "Button action: double-click")
        case .spacebar: return String(localized: "Spacebar", comment: "Button action: spacebar key")
        case .ringCycle:
            return String(localized: "Ring: Cycle", comment: "Button action: cycle ring mode")
        case .ringSelectSlot:
            return String(
                localized: "Ring: Mode \(keyCode + 1)", comment: "Button action: jump to ring slot")
        case .ringCycle2:
            return String(
                localized: "Dial 2: Cycle", comment: "Button action: cycle the second dial's mode")
        case .ringSelectSlot2:
            return String(
                localized: "Dial 2: Mode \(keyCode + 1)",
                comment: "Button action: jump to the second dial's mode slot")
        case .scrollDrag:
            return String(
                localized: "Pan View",
                comment: "Button action: hold to pan/scroll with pen motion")
        case .spanDisplaysToggle:
            return String(
                localized: "Span Displays",
                comment: "Button action: span the selected displays, press again to restore the previous display mode")
        case .relativeModeToggle:
            return String(
                localized: "Toggle Relative Mode",
                comment: "Button action: switch between absolute and relative cursor movement")
        case .showSettings:
            return String(
                localized: "MockTab Settings",
                comment: "Button action: open this tablet's settings window in MockTab")
        case .open:
            return String(
                localized: "Open \(openTargetName)",
                comment: "Button action: open an app, document, or link; the argument names it")
        case .keyCombo:
            let f = CGEventFlags(rawValue: modifierFlags)
            var s = ""
            if f.contains(.maskControl) { s += "⌃" }
            if f.contains(.maskAlternate) { s += "⌥" }
            if f.contains(.maskShift) { s += "⇧" }
            if f.contains(.maskCommand) { s += "⌘" }
            return s + keyLabel
        }
    }

    /// The app or file's name as Finder shows it, or the link as written.
    private var openTargetName: String {
        if !keyLabel.isEmpty { return keyLabel }
        guard let url = openURL else { return target }
        guard url.isFileURL else { return target }
        return OpenTargetNames.name(forPath: url.path)
    }

    // MARK: JSON helpers

    var encoded: String {
        (try? String(data: JSONEncoder().encode(self), encoding: .utf8)) ?? ""
    }

    static func decode(_ s: String) -> ButtonBinding? {
        guard !s.isEmpty, let data = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ButtonBinding.self, from: data)
    }

    /// A stored pen action, or `fallback` when none is stored or it's a kind
    /// from another build. Acting as None there left a pen that never clicked.
    /// The stored value stays as it is until the user picks another action.
    static func decode(_ s: String, orDefault fallback: ButtonBinding) -> ButtonBinding {
        guard let binding = decode(s), binding.unrecognizedKind == nil else { return fallback }
        return binding
    }

    /// The machine value an export writes for a stored action: `raw` as this
    /// build re-encodes it, or verbatim when it can't read it, so an import
    /// restores it rather than None. `effective` covers nothing stored.
    static func exportedKey(stored raw: String, effective: ButtonBinding) -> String {
        guard !raw.isEmpty else { return effective.encoded }
        return decode(raw)?.encoded ?? raw
    }

    /// The value an import stores for one action, from its machine value or,
    /// in older files, its label. An action this build can't read stays as
    /// written, and a label holding a stored value is that value. Nil when
    /// the file has neither, or its label names no action.
    static func importedValue(key: String?, label: String?) -> String? {
        if let key, !key.isEmpty { return decode(key)?.encoded ?? key }
        guard let label, !label.isEmpty else { return nil }
        // Exports before `exportedKey` wrote an unreadable action as its raw
        // JSON in the label's place.
        if label.hasPrefix("{") { return label }
        return recognizedLabel(label)?.encoded
    }

    /// The action an older file's label names, or nil when it names none, as
    /// a label in another language doesn't. Import then leaves the setting
    /// alone instead of writing None.
    static func recognizedLabel(_ label: String) -> ButtonBinding? {
        let binding = fromDisplayLabel(label)
        return binding == .none && label != "None" ? nil : binding
    }

    /// A stored binding list, or nil when `s` is empty or this build can't
    /// read it.
    static func decodeList(_ s: String) -> [ButtonBinding]? {
        guard !s.isEmpty, let data = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([ButtonBinding].self, from: data)
    }

    /// True when `s` holds a list this build can't read, likely a newer
    /// build's format. Saving over it would lose every binding in it.
    static func isUnreadableList(_ s: String) -> Bool {
        !s.isEmpty && decodeList(s) == nil
    }

    /// Reverses `displayLabel` for the profile importer. Key combos ("⌘Z") are
    /// parsed; unknown labels become `.none` so one bad value can't fail an import.
    /// `layout` stands in for the keyboard layout in tests.
    static func fromDisplayLabel(_ label: String, layout: Data? = nil) -> ButtonBinding {
        switch label {
        case "None": return .none
        case "Left Click": return .leftClick
        case "Click Lock": return ButtonBinding(kind: .clickLock)
        case "Right Click": return .rightClick
        case "Middle Click": return .middleClick
        case "Middle Click + Tip": return .middleClick  // retired action; keeps older exported profiles importable
        case "Eraser": return .eraser
        case "Pan View": return .scrollDrag
        case "Scroll Drag": return .scrollDrag  // pre-rename label; keeps older exported profiles importable
        case "Toggle Display": return ButtonBinding(kind: .displayToggle)
        case "Toggle Relative Mode": return ButtonBinding(kind: .relativeModeToggle)
        case "Span Displays": return ButtonBinding(kind: .spanDisplaysToggle)
        case "Ring: Cycle": return ButtonBinding(kind: .ringCycle)
        case "Dial 2: Cycle": return ButtonBinding(kind: .ringCycle2)
        default:
            if label.hasPrefix("Ring: Mode ") {
                let numStr = label.dropFirst("Ring: Mode ".count)
                if let num = Int(numStr), num > 0, let index = UInt16(exactly: num - 1) {
                    return ButtonBinding(kind: .ringSelectSlot, keyCode: index)
                }
            }
            if label.hasPrefix("Dial 2: Mode ") {
                let numStr = label.dropFirst("Dial 2: Mode ".count)
                if let num = Int(numStr), num > 0, let index = UInt16(exactly: num - 1) {
                    return ButtonBinding(kind: .ringSelectSlot2, keyCode: index)
                }
            }
            return parseKeyComboLabel(label, layout: layout ?? shortcutLayout()) ?? .none
        }
    }

    /// Parses modifier-prefix strings like "⌘Z", "⌃⇧F5", "⌥Space" into a
    /// `.keyCombo` ButtonBinding.  Returns nil if the label can't be decoded.
    private static func parseKeyComboLabel(_ label: String, layout: Data?) -> ButtonBinding? {
        var remaining = label
        var nsFlags = NSEvent.ModifierFlags()
        var cgFlags = CGEventFlags()

        // Strip leading modifier symbols in any order.
        let modPairs: [(String, NSEvent.ModifierFlags, CGEventFlags, UInt16)] = [
            ("⌃", .control, .maskControl, 59),
            ("⌥", .option, .maskAlternate, 58),
            ("⇧", .shift, .maskShift, 56),
            ("⌘", .command, .maskCommand, 55),
        ]
        var changed = true
        while changed {
            changed = false
            for (sym, ns, cg, _) in modPairs {
                if remaining.hasPrefix(sym) {
                    remaining = String(remaining.dropFirst())
                    nsFlags.insert(ns)
                    cgFlags.insert(cg)
                    changed = true
                }
            }
        }
        guard !remaining.isEmpty else { return nil }

        // Find the keyCode that produces this label.
        let keyCode = keyCodeForLabel(remaining, modifiers: nsFlags, layout: layout)
        guard let kc = keyCode else { return nil }

        // Build keyLabel with charLabel so it matches a normally recorded label.
        let keyLabel = charLabel(keyCode: kc, modifiers: nsFlags, layout: layout)
        return ButtonBinding(
            kind: .keyCombo, keyCode: kc,
            modifierFlags: cgFlags.rawValue, keyLabel: keyLabel)
    }

    /// Reverse lookup: given a display string and modifier state, find a virtual key code.
    /// Checks the static symbol table first, then scans keyCodes 0–127 via `charLabel`.
    private static func keyCodeForLabel(_ label: String, modifiers: NSEvent.ModifierFlags, layout: Data?)
        -> UInt16?
    {
        // Static reverse table for special keys (same set as charLabel).
        let specialKeys: [String: UInt16] = [
            "↩": 36, "⇥": 48, "Space": 49, "⌫": 51, "⎋": 53,
            "⌧": 71, "⌅": 76, "↖": 115, "⇞": 116, "⌦": 117,
            "↘": 119, "⇟": 121, "←": 123, "→": 124, "↓": 125, "↑": 126,
            "F1": 122, "F2": 120, "F3": 99, "F4": 118, "F5": 96,
            "F6": 97, "F7": 98, "F8": 100, "F9": 101, "F10": 109,
            "F11": 103, "F12": 111,
        ]
        if let kc = specialKeys[label] { return kc }

        // Scan printable key range: this build's labels, then older builds',
        // which showed what the modifiers typed (⌥Ω for ⌥Z).
        for kc: UInt16 in 0..<128 where charLabel(keyCode: kc, modifiers: modifiers, layout: layout) == label {
            return kc
        }
        for kc: UInt16 in 0..<128 where translateKeyCode(kc, modifiers: modifiers, layout: layout) == label {
            return kc
        }
        return nil
    }

    // MARK: Key label lookup

    /// Display label for a key, as macOS menus show shortcuts: the key's own
    /// character, with modifiers drawn apart (⌥Z, not ⌥Ω; ⇧3, not ⇧#). With
    /// ⌘ held it's the character ⌘ types, so Dvorak – QWERTY ⌘ shows ⌘C as
    /// "C", not "J". `layout` stands in for the keyboard layout in tests.
    static func charLabel(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, layout: Data? = nil) -> String {
        // Non-printing / navigation keys don't go through UCKeyTranslate.
        switch Int(keyCode) {
        case 36: return "↩"  // Return
        case 48: return "⇥"  // Tab
        case 49: return "Space"
        case 51: return "⌫"  // Delete
        case 53: return "⎋"  // Escape
        case 71: return "⌧"  // Clear
        case 76: return "⌅"  // Enter (numpad)
        case 115: return "↖"  // Home
        case 116: return "⇞"  // Page Up
        case 117: return "⌦"  // Forward Delete
        case 119: return "↘"  // End
        case 121: return "⇟"  // Page Down
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 122: return "F1"
        case 120: return "F2"
        case 99: return "F3"
        case 118: return "F4"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        case 105: return "F13"
        case 107: return "F14"
        case 113: return "F15"
        case 106: return "F16"
        case 64: return "F17"
        case 79: return "F18"
        case 80: return "F19"
        default: break
        }

        let layout = layout ?? shortcutLayout()
        if modifiers.contains(.command), let ch = translateKeyCode(keyCode, modifiers: .command, layout: layout) {
            return ch
        }
        return translateKeyCode(keyCode, modifiers: [], layout: layout) ?? "?"
    }

    /// The key table of the layout macOS types shortcuts with: the current
    /// one, or when that can't type Latin letters (Russian, Japanese Kana),
    /// the Latin layout it falls back to.
    private static func shortcutLayout() -> Data? {
        var source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
        if let current = source,
            let ascii = TISGetInputSourceProperty(current, kTISPropertyInputSourceIsASCIICapable),
            !CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(ascii).takeUnretainedValue())
        {
            source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() ?? current
        }
        guard let source, let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        return Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
    }

    /// Calls `UCKeyTranslate` with `layout` and returns the printable
    /// character for the given keyCode + modifier combination,
    /// or `nil` if the result is empty or a control character.
    private static func translateKeyCode(
        _ keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        layout: Data?
    ) -> String? {
        guard let layout else { return nil }

        // Build the Carbon modifier key state for UCKeyTranslate.
        // Each constant is the old Mac OS modifier bit >> 8:
        //   cmdKey = 0x0100, shiftKey = 0x0200, alphaLock = 0x0400,
        //   optionKey = 0x0800, controlKey = 0x1000
        var carbonMods: UInt32 = 0
        if modifiers.contains(.command) { carbonMods |= 1 }
        if modifiers.contains(.shift) { carbonMods |= 2 }
        if modifiers.contains(.capsLock) { carbonMods |= 4 }
        if modifiers.contains(.option) { carbonMods |= 8 }
        if modifiers.contains(.control) { carbonMods |= 16 }

        var chars: [UniChar] = [0, 0, 0, 0]
        var charCount: Int = 0
        var deadState: UInt32 = 0

        let status = layout.withUnsafeBytes { raw -> OSStatus in
            guard let table = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(
                table,
                keyCode,
                UInt16(kUCKeyActionDown),
                carbonMods,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask),  // the mask; the bit number is 0
                &deadState,
                4,
                &charCount,
                &chars
            )
        }
        guard status == noErr, charCount > 0 else { return nil }

        let str = String(
            chars.prefix(Int(charCount)).compactMap { Unicode.Scalar($0).map(Character.init) })
        // Discard control characters (some layouts return e.g. ETX for ⌘C
        // when Command is not in their modifier table).
        guard str.unicodeScalars.allSatisfy({ $0.value >= 0x20 }) else { return nil }
        // Capitals, as on key caps, unless that changes the text (ß to SS).
        let upper = str.uppercased()
        return upper.count == str.count ? upper : str
    }
}

// MARK: - Require Contact

/// Side-button actions that wait for tip contact and end when the tip lifts,
/// as Wacom's Click & Tap. The rest act while hovering. Left Click isn't
/// offered: waiting would only repeat the tip's own click.
struct RequireContactActions: OptionSet, Equatable {
    let rawValue: Int

    static let rightClick = RequireContactActions(rawValue: 1 << 0)
    static let middleClick = RequireContactActions(rawValue: 1 << 1)
    static let panView = RequireContactActions(rawValue: 1 << 2)
    static let doubleClick = RequireContactActions(rawValue: 1 << 3)

    /// The offered actions, in display order.
    static let choices: [(action: RequireContactActions, kind: ButtonBinding.Kind)] = [
        (.rightClick, .rightClick), (.middleClick, .middleClick), (.doubleClick, .doubleClick),
        (.panView, .scrollDrag),
    ]

    /// Whether a side button bound to `kind` waits for the tip.
    func includes(_ kind: ButtonBinding.Kind) -> Bool {
        let kind = kind == .middleClickWithTip ? .middleClick : kind
        return Self.choices.contains { $0.kind == kind && contains($0.action) }
    }

    /// Kind names of the checked actions, for diagnostics.
    var kindNames: [String] {
        Self.choices.filter { contains($0.action) }.map(\.kind.rawValue)
    }
}

extension ButtonBinding {
    /// A jump-to-mode binding named by what the mode does ("Right Ring:
    /// Zoom"), or `nil` for any other binding or an unknown mode.
    /// `modeNames` holds one list per independent ring or dial.
    func modeFunctionLabel(modeNames: [[String]], isMechanicalDial: Bool) -> String? {
        let control: Int
        switch kind {
        case .ringSelectSlot: control = 0
        case .ringSelectSlot2: control = 1
        default: return nil
        }
        let slot = Int(keyCode)
        guard modeNames.indices.contains(control), modeNames[control].indices.contains(slot) else { return nil }
        let name = modeNames[control][slot]
        switch (isMechanicalDial, modeNames.count > 1, control) {
        case (true, _, 0):
            return String(localized: "Dial: \(name)", comment: "Button action: switch a dial to the named mode, e.g. 'Dial: Zoom'")
        case (true, _, _):
            return String(localized: "Dial 2: \(name)", comment: "Button action: switch the second dial to the named mode")
        case (false, true, 0):
            return String(localized: "Left Ring: \(name)", comment: "Button action: switch the left touch ring to the named mode, e.g. 'Left Ring: Zoom'")
        case (false, true, _):
            return String(localized: "Right Ring: \(name)", comment: "Button action: switch the right touch ring to the named mode")
        default:
            return String(localized: "Ring: \(name)", comment: "Button action: switch the touch ring to the named mode, e.g. 'Ring: Zoom'")
        }
    }
}
