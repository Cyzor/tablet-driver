// Checks that ButtonBinding/TouchRingMode's machine-readable encodings
// round-trip independent of the display label, since the old exporter and
// LegacyConfigurationReader previously relied on `displayLabel` (a localized string)
// for import decoding — correct only when the app ran in English at both
// export and import time. See ConfigurationArchive.swift / LegacyConfigurationReader.swift.

import AppKit
import Carbon
import CoreGraphics
import Foundation

// MARK: - ButtonBinding: encoded/decode round-trip for every representative kind

let sampleBindings: [ButtonBinding] = [
    .none,
    .leftClick,
    .rightClick,
    .middleClick,
    .eraser,
    ButtonBinding(kind: .displayToggle),
    ButtonBinding(kind: .doubleClick),
    ButtonBinding(kind: .spacebar),
    ButtonBinding(kind: .ringCycle),
    ButtonBinding(kind: .ringSelectSlot, keyCode: 2),
    .scrollDrag,
    ButtonBinding(kind: .relativeModeToggle),
    ButtonBinding(kind: .spanDisplaysToggle),
    ButtonBinding(kind: .keyCombo, keyCode: 6, modifierFlags: CGEventFlags.maskCommand.rawValue, keyLabel: "Z"),
    ButtonBinding(kind: .keyCombo, keyCode: 105, keyLabel: "F13"),
    ButtonBinding(kind: .showSettings),
    ButtonBinding(opening: URL(fileURLWithPath: "/Applications/Preview.app")),
    ButtonBinding(opening: URL(string: "kmtrigger://macro=Radial%20Menu&value=pen")!),
]

expect(ButtonBinding.charLabel(keyCode: 80, modifiers: []) == "F19", "F19 should have its label")

for binding in sampleBindings {
    let encoded = binding.encoded
    expect(!encoded.isEmpty, "encoded() produced an empty string for \(binding)")
    let decoded = ButtonBinding.decode(encoded)
    expect(decoded == binding, "round-trip mismatch: \(binding) -> \(encoded) -> \(String(describing: decoded))")
}

// MARK: - Only Open writes a target, so older saved values encode as before

let preTargetEncoding = #"{"kind":"keyCombo","keyCode":6,"modifierFlags":1048576,"keyLabel":"Z"}"#
func jsonObject(_ s: String?) -> NSDictionary? {
    s.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
}
expect(
    jsonObject(ButtonBinding.decode(preTargetEncoding)?.encoded) == jsonObject(preTargetEncoding),
    "a binding with no target should re-encode with the same fields")
expect(
    ButtonBinding(kind: .showSettings).encoded.contains("target") == false,
    "a binding with no target shouldn't write one")
let openLink = ButtonBinding(opening: URL(string: "btt://trigger_named/?trigger_name=Ring")!)
expect(
    openLink.openURL?.absoluteString == "btt://trigger_named/?trigger_name=Ring",
    "an Open binding should keep its link verbatim")
let macroLink = ButtonBinding(
    opening: URL(string: "kmtrigger://macro=99FA2E4B-8F93-40CB-8A4C-BCC95C49EF07")!,
    named: "BBEdit Go to Named Symbol")
expect(ButtonBinding.decode(macroLink.encoded) == macroLink, "a named Open binding should round-trip")
expect(
    macroLink.displayLabel == "Open BBEdit Go to Named Symbol",
    "a named Open binding should show its name, not the link: \(macroLink.displayLabel)")
expect(
    ButtonBinding(kind: .keyCombo, keyCode: 6).openURL == nil,
    "only Open bindings have a URL")
expect(
    ButtonBinding(opening: URL(fileURLWithPath: "/nonexistent/Nothing.app")).openTargetExists == false,
    "a missing file target should read as missing")

// A file's label never waits on Finder: the path names it first.
let previewPath = "/System/Applications/Preview.app"
let openPreview = ButtonBinding(opening: URL(fileURLWithPath: previewPath))
expect(openPreview.displayLabel == "Open Preview", "a file's name should come from its path at first")
expect(
    ButtonBinding(opening: URL(fileURLWithPath: "/nonexistent/notes.txt")).displayLabel == "Open notes.txt",
    "a document should keep its extension")
let finderLabel = "Open " + FileManager.default.displayName(atPath: previewPath)
let lookupDeadline = Date(timeIntervalSinceNow: 5)
while openPreview.displayLabel != finderLabel, Date() < lookupDeadline { usleep(10_000) }
expect(openPreview.displayLabel == finderLabel, "a file's label should settle on Finder's name")

// MARK: - Retired Middle Click + Tip loads as Middle Click

let legacyMiddleWithTip = #"{"kind":"middleClickWithTip","keyCode":0,"modifierFlags":0,"keyLabel":""}"#
expect(
    ButtonBinding.decode(legacyMiddleWithTip) == .middleClick,
    "a saved middleClickWithTip binding should load as .middleClick")
expect(
    ButtonBinding.fromDisplayLabel("Middle Click + Tip") == .middleClick,
    "an exported \"Middle Click + Tip\" label should import as .middleClick")

// A mode number no key code can hold crashed the import.
for label in ["Ring: Mode 70000", "Dial 2: Mode 70000", "Ring: Mode 65537"] {
    expect(ButtonBinding.fromDisplayLabel(label) == .none, "\(label) reads as no action")
}
expect(ButtonBinding.fromDisplayLabel("Ring: Mode 2") == ButtonBinding(kind: .ringSelectSlot, keyCode: 1), "Ring: Mode 2 still imports")

// MARK: - The actual bug this guards against: a foreign-language label must
// not silently decode when a machine key is present (import prefers the key).

// The importer's choice for one action, as LegacyConfigurationReader calls it.
func decodePenButtonKeyBranch(key: String?, label: String) -> ButtonBinding {
    ButtonBinding.importedValue(key: key, label: label).flatMap(ButtonBinding.decode) ?? .none
}

let germanLabelForRightClick = "Rechtsklick"  // not decodable by fromDisplayLabel (English-only)
expect(
    ButtonBinding.fromDisplayLabel(germanLabelForRightClick) == .none,
    "sanity check failed: fromDisplayLabel unexpectedly decoded a German label — the bug this test guards against may already be fixed differently"
)
let resolvedViaKey = decodePenButtonKeyBranch(key: ButtonBinding.rightClick.encoded, label: germanLabelForRightClick)
expect(
    resolvedViaKey == .rightClick,
    "key-preferred decode failed: expected .rightClick from the key field despite a German label, got \(resolvedViaKey)"
)

// MARK: - An action this build can't read survives export and import

// Exporting used to write no machine value for it, and importing its raw
// text as a label made it None.
let futureAction = #"{"kind":"futureAction","keyCode":0,"modifierFlags":0,"keyLabel":""}"#
let garbled = #"{"kind":"leftClick"}"#  // missing required fields
for stored in [futureAction, garbled] {
    let key = ButtonBinding.exportedKey(stored: stored, effective: .rightClick)
    let imported = ButtonBinding.importedValue(key: key, label: "Right Click")
    // An unknown kind decodes unequal to a real None; a garbled one not at all.
    expect(
        imported != nil && imported.flatMap(ButtonBinding.decode) != ButtonBinding.none,
        "an unreadable action should not import as None: \(stored)")
}
let futureKey = ButtonBinding.exportedKey(stored: futureAction, effective: .rightClick)
expect(
    ButtonBinding.decode(futureKey)?.unrecognizedKindName == "futureAction",
    "an unknown action should export with its kind")
expect(
    ButtonBinding.importedValue(key: futureKey, label: "Right Click")
        .flatMap(ButtonBinding.decode)?.unrecognizedKindName == "futureAction",
    "an unknown action should import with its kind")
expect(
    ButtonBinding.exportedKey(stored: garbled, effective: .rightClick) == garbled
        && ButtonBinding.importedValue(key: garbled, label: nil) == garbled,
    "an action that doesn't decode should export and import verbatim")
expect(
    ButtonBinding.importedValue(key: nil, label: futureAction) == futureAction,
    "an older export's raw action in the label's place should import verbatim")
expect(
    ButtonBinding.decode(ButtonBinding.exportedKey(stored: "", effective: .rightClick)) == .rightClick,
    "nothing stored should export the action in effect")
expect(
    ButtonBinding.importedValue(key: nil, label: nil) == nil
        && ButtonBinding.importedValue(key: "", label: "") == nil,
    "a file without the action should import nothing")
expect(
    ButtonBinding.importedValue(key: ButtonBinding.none.encoded, label: "None")
        .flatMap(ButtonBinding.decode) == ButtonBinding.none,
    "a saved None should still import as None")

// MARK: - TouchRingMode: rawValue round-trip (the export/import contract for touchRingKey)

for mode in TouchRingMode.allCases {
    let decoded = TouchRingMode(rawValue: mode.rawValue)
    expect(decoded == mode, "TouchRingMode rawValue round-trip failed for \(mode)")
}
expect(TouchRingMode(rawValue: "Scrollen") == nil, "sanity check: a German label should not parse as a TouchRingMode rawValue")

// MARK: - Key labels: macOS's convention on any keyboard layout

func layout(_ id: String) -> Data? {
    let list = TISCreateInputSourceList([kTISPropertyInputSourceID: "com.apple.keylayout." + id] as CFDictionary, true)?
        .takeRetainedValue() as? [TISInputSource]
    guard let source = list?.first, let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
    return Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
}

if let us = layout("US"), let german = layout("German"), let dvorak = layout("DVORAK-QWERTYCMD") {
    func label(_ code: UInt16, _ mods: NSEvent.ModifierFlags, _ data: Data) -> String {
        ButtonBinding.charLabel(keyCode: code, modifiers: mods, layout: data)
    }
    expect(label(6, .option, us) == "Z" && label(20, .shift, us) == "3" && label(8, .command, us) == "C",
           "U.S. labels name the key, as macOS menus do: ⌥Z, ⇧3, ⌘C")
    expect(label(8, .command, dvorak) == "C" && label(8, [], dvorak) == "J",
           "Dvorak – QWERTY ⌘ labels the character ⌘ types")
    expect(label(23, .option, german) == "5" && label(16, .command, german) == "Z",
           "German labels: ⌥5 for [, and z where U.S. has y")
    expect(label(10, [], german) == "^" && label(27, [], german) == "ß", "A dead key and ß keep their characters")
    let imported = ButtonBinding(kind: .keyCombo, keyCode: 6, modifierFlags: CGEventFlags.maskAlternate.rawValue, keyLabel: "Z")
    expect(ButtonBinding.fromDisplayLabel("⌥Z", layout: us) == imported, "⌥Z imports")
    expect(ButtonBinding.fromDisplayLabel("⌥Ω", layout: us) == imported, "An older file's ⌥Ω imports as ⌥Z")
    expect(ButtonBinding.fromDisplayLabel("⇧#", layout: us).keyCode == 20
           && ButtonBinding.fromDisplayLabel("⇧3", layout: us).keyCode == 20, "⇧3 imports from either label")
    expect(ButtonBinding.fromDisplayLabel("⌘Z", layout: dvorak).keyCode == 6, "⌘Z on Dvorak – QWERTY ⌘ is QWERTY's Z key")
} else {
    expect(false, "U.S., German, and Dvorak – QWERTY ⌘ layouts installed")
}

finish()
