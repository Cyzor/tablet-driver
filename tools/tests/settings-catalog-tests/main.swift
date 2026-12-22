// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

// Checks the settings catalog in SettingKey.swift three ways:
// - the catalog itself: unique names, defaults of the right type and in range;
// - the source: every settings key the app names is in the catalog, and every
//   current catalog key is still named somewhere;
// - stored domains, when given as arguments: every key in an exported
//   defaults domain is in the catalog, with a value of the catalog's kind.
//
// Usage: settings-catalog-tests ROOT [DOMAIN.plist ...]

import Foundation

let arguments = CommandLine.arguments.dropFirst()
guard let root = arguments.first else {
    FileHandle.standardError.write(Data("usage: settings-catalog-tests ROOT [DOMAIN.plist ...]\n".utf8))
    exit(2)
}
let domains = Array(arguments.dropFirst())

// MARK: - The catalog itself

var seen = Set<String>()
for key in SettingKey.all {
    expect(seen.insert(key.name).inserted, "\(key.name) is listed twice")
    if let value = key.defaultValue {
        let matches: Bool
        switch (value, key.kind) {
        case (.bool, .bool), (.int, .int), (.double, .double), (.string, .string): matches = true
        default: matches = false
        }
        expect(matches, "\(key.name)'s default \(value) isn't a \(key.kind)")
    }
    if let clamp = key.clamp {
        expect(key.kind == .double || key.kind == .int, "\(key.name) has a range but holds \(key.kind)")
        switch key.defaultValue {
        case .double(let d)?: expect(clamp.contains(d), "\(key.name)'s default \(d) is outside \(clamp)")
        case .int(let i)?: expect(clamp.contains(Double(i)), "\(key.name)'s default \(i) is outside \(clamp)")
        default: break
        }
        if key.kind == .int {
            expect(clamp.lowerBound.rounded() == clamp.lowerBound && clamp.upperBound.rounded() == clamp.upperBound,
                   "\(key.name)'s range \(clamp) has fractional ends")
        }
    }
    expect(!(key.retired && key.defaultValue != nil), "retired \(key.name) has a default")
    if !key.isFamily {
        expect(!SettingKey.all.contains { $0.isFamily && key.name.hasPrefix($0.name) },
               "\(key.name) falls inside a family")
    }
}
expectEqual(SettingKey.dragThreshold.defaultDouble, TouchdownGuard.defaultRadius,
            "Drag Threshold's default matches TouchdownGuard")

// Double-Click Distance: stops, default, and values carried from screen points.
let stops = SettingKey.doubleClickTravelStops
expectEqual(stops.count, 5, "Double-Click Distance has five stops")
expectEqual(SettingKey.doubleClickTravel.defaultDouble, stops[2], "Double-Click Distance defaults to Medium")
for stop in stops { expect(SettingKey.doubleClickTravel.clamp!.contains(stop), "stop \(stop) is in range") }
for (points, stop) in [(-1.0, 0.0), (0, 0), (0.1, 2), (7.9, 2), (8, 4), (10, 4), (12.9, 4),
                       (13, 6), (16.9, 6), (17, 9), (20, 9), (200, 9)] {
    expectEqual(SettingKey.doubleClickTravel(fromScreenPoints: points), stop, "\(points) screen points carry to \(stop)")
}
expectEqual(SettingKey.doubleClickTravel(fromScreenPoints: .nan), stops[2], "a damaged value carries to Medium")
for (travel, index) in [(-2.0, 0), (0, 0), (1, 0), (2, 1), (3, 1), (4, 2), (5, 2), (6, 3), (8, 4), (36, 4)] {
    expectEqual(SettingKey.doubleClickStop(nearest: travel), index, "\(travel) points sits at stop \(index)")
}
do {
    var layer: [String: Any] = ["doubleClickDistance": 15]
    SettingKey.carryDoubleClickDistance(in: &layer)
    expect(layer["doubleClickTravel"] as? Double == 6 && layer["doubleClickDistance"] as? Int == 15,
           "a layer's screen-point value carries to pen travel and stays")
    var both: [String: Any] = ["doubleClickDistance": 20.0, "doubleClickTravel": 2.0]
    SettingKey.carryDoubleClickDistance(in: &both)
    expect(both["doubleClickTravel"] as? Double == 2, "a layer that holds pen travel keeps it")
    var neither: [String: Any] = ["dragThreshold": 5.0]
    SettingKey.carryDoubleClickDistance(in: &neither)
    expect(neither["doubleClickTravel"] == nil, "a layer without either gains nothing")
    var text: [String: Any] = ["doubleClickDistance": "far"]
    SettingKey.carryDoubleClickDistance(in: &text)
    expect(text["doubleClickTravel"] == nil, "a value that isn't a number carries nothing")
}

// Clamping matches the expression it replaced, including at the ends.
for (value, expected) in [(-1.0, 0.0), (0.5, 0.5), (2.0, 1.0)] {
    expectEqual(SettingKey.activeAreaX.clamped(value), expected, "activeAreaX clamps \(value)")
}
for (value, expected) in [(-5, -1), (12, 12), (99, 40)] {
    expectEqual(SettingKey.penDeadBand.clamped(value), expected, "penDeadBand clamps \(value)")
}
expectEqual(SettingKey.smoothingStrength.clamped(1.1), 1, "Steadiness stops where the filter is still stable")
expectEqual(SettingKey.doubleClickDistance.clamped(1e9), 1e9, "keys without a range don't clamp")

// MARK: - The source

func swiftFiles(under dir: String) -> [String] {
    let enumerator = FileManager.default.enumerator(atPath: dir)
    var files: [String] = []
    while let path = enumerator?.nextObject() as? String {
        if path.hasSuffix(".swift") { files.append(dir + "/" + path) }
    }
    return files.sorted()
}

func matches(_ pattern: String, in text: String) -> [String] {
    let regex = try! NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
    let ns = text as NSString
    return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
        let range = match.range(at: 1)
        return range.location == NSNotFound ? nil : ns.substring(with: range)
    }
}

// Places the app names a settings key as a literal.
let keyPatterns = [
    #"forKey:\s*"([^"]+)""#,
    #"forKey:\s*[A-Za-z_.]+\s*\+\s*"([^"]+)""#,
    #"(?:devicePrefix|prefix)\s*\+\s*"([^"]+)""#,
    #"\b(?:loadDouble|loadBool|loadInt|loadString|persist|freshString|valueSource|unreadableKind|readPrefixes)\(\s*"([^"]+)""#,
    #"resolveLayer\(for:\s*"([^"]+)""#,
    #"@AppStorage\(\s*"([^"]+)""#,
    #"\b(?:\w*Key|key)\s*(?::\s*String)?\s*=\s*"([^"]+)""#,
    // Helpers that take a key: turns, profile summaries, and migration.
    #"\b(?:changed\(\\\.\w+,|bindings\(|put\(|binding\(|list\(|data\(for:|defaultsKey:)\s*"([^"]+)""#,
    // Domain dictionaries read by configuration import and export.
    #"\b(?:values|domain)\[(?:\w+\s*\+\s*)?"([^"]+)"\]"#,
    // Registry keys added onto a prefix.
    #"\+\s*"(_[A-Za-z]\w*)""#,
    // The binding table captures record.
    #"\("\w+",\s*"(\w+)",\s*tool\."#,
]
let listPattern = #"static let \w*Keys\s*(?::\s*(?:\[String\]|Set<String>|\[\(String, String\)\]))?\s*=\s*\[([^\]]*)\]"#
let identifier = try! NSRegularExpression(pattern: #"^[A-Za-z_][A-Za-z0-9_]*$"#)

// Literals the patterns catch that aren't keys in MockTab's domain.
let notSettings: [String: String] = [
    "glide": "a Core Animation key",
    "com.apple.swipescrolldirection": "read from the global domain",
    "overriddenKeys": "a field of a profile or app override list entry",
]

let catalogFile = "\(root)/MockTab/Settings/SettingKey.swift"
let sources = swiftFiles(under: "\(root)/MockTab").filter { $0 != catalogFile }
var named: [String: Set<String>] = [:]
var allText = ""
for file in sources {
    guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { continue }
    allText += text
    let short = String(file.dropFirst(root.count + 1))
    var found = keyPatterns.flatMap { matches($0, in: text) }
    for list in matches(listPattern, in: text) { found += matches(#""([^"]+)""#, in: list) }
    for name in found where notSettings[name] == nil {
        let isIdentifier = identifier.firstMatch(in: name, range: NSRange(location: 0, length: (name as NSString).length)) != nil
        guard isIdentifier else { continue }
        named[name, default: []].insert(short)
    }
}
expect(named.count > 90, "the scan found \(named.count) keys; the patterns may have stopped matching")
for (name, files) in named.sorted(by: { $0.key < $1.key }) {
    guard let key = SettingKey.named(name) else {
        expect(false, "\(name) (in \(files.sorted().joined(separator: ", "))) isn't in SettingKey.all")
        continue
    }
    // Reading old configuration files is what retired keys are kept for.
    let readers = files.subtracting(["MockTab/Settings/Serialization/LegacyConfigurationReader.swift"])
    expect(!key.retired || readers.isEmpty, "\(name) is retired but \(readers.sorted().joined(separator: ", ")) still names it")
}
for key in SettingKey.all where !key.retired {
    let literal = key.isFamily ? "\"\(key.name)" : "\"\(key.name)\""
    let used = allText.contains(literal) || allText.contains(".\(key.name))") || allText.contains("SettingKey.\(key.name)")
    expect(used, "\(key.name) is in the catalog but no source names it")
}

// Every setting an app can override is in exactly one pane's list, so a chip's
// dot and Reset Pane to Defaults cover all of them.
if let bar = try? String(contentsOfFile: "\(root)/MockTab/UI/Shared/AppOverrideBar.swift", encoding: .utf8) {
    let lists = matches(listPattern, in: bar)
    let listed = lists.flatMap { matches(#""([^"]+)""#, in: $0) }
    let overridable = SettingKey.all.filter { !$0.retired && ($0.group == .tablet || $0.group == .pen) }.map(\.name)
    expect(lists.count == 5, "found \(lists.count) pane key lists; the pattern may have stopped matching")
    expect(Set(listed).count == listed.count, "a setting is in more than one pane key list")
    for name in Set(overridable).subtracting(listed).sorted() { expect(false, "\(name) is in no pane key list") }
    for name in Set(listed).subtracting(overridable).sorted() { expect(false, "\(name) can't be overridden but is in a pane key list") }
} else {
    expect(false, "can't read AppOverrideBar.swift")
}

// Every SettingKey the catalog file declares is in `all`.
if let catalogText = try? String(contentsOfFile: catalogFile, encoding: .utf8) {
    let declared = Set(matches(#"SettingKey\(\s*"([^"]+)""#, in: catalogText))
    let listed = Set(SettingKey.all.map(\.name))
    for name in declared.subtracting(listed).sorted() { expect(false, "\(name) is declared but missing from all") }
    expect(declared.count == listed.count, "declared \(declared.count), listed \(listed.count)")
} else {
    expect(false, "can't read \(catalogFile)")
}

// MARK: - Stored domains

/// A stored key's setting name, without its tablet, profile, override, and pen prefixes.
func settingName(_ stored: String) -> String {
    var name = stored
    func strip(_ pattern: String) -> Bool {
        guard let range = name.range(of: pattern, options: .regularExpression) else { return false }
        name.removeSubrange(range)
        return true
    }
    _ = strip(#"^device-(0x[0-9A-Fa-f]+(#[^.]+)?|default)\."#)
    while strip(#"^preset-[0-9A-Fa-f-]{36}\."#) || strip(#"^tool-[^.]+\."#) {}
    // Bundle IDs hold dots and setting names don't.
    if name.hasPrefix("appOverride-"), let dot = name.lastIndex(of: ".") {
        name = String(name[name.index(after: dot)...])
        while strip(#"^tool-[^.]+\."#) {}
    }
    return name
}

func kind(of value: Any) -> SettingKind? {
    switch value {
    case let number as NSNumber:
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool }
        return CFNumberIsFloatType(number) ? .double : .int
    case is String: return .string
    case is Data: return .data
    case is [Any]: return .array
    case is [String: Any]: return .dictionary
    case is Date: return .date
    default: return nil
    }
}

for path in domains {
    guard let data = FileManager.default.contents(atPath: path),
          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    else {
        expect(false, "can't read \(path)")
        continue
    }
    var unknown: [String: Int] = [:], wrongKind: [String: String] = [:], retired: [String: Int] = [:]
    var appKit = 0
    for (stored, value) in plist {
        let name = settingName(stored)
        guard let key = SettingKey.named(name) else {
            // AppKit keeps its own state in the app's domain.
            if name.hasPrefix("NS") { appKit += 1 } else { unknown[name, default: 0] += 1 }
            continue
        }
        if key.retired { retired[name, default: 0] += 1 }
        let found = kind(of: value)
        let fits = found == key.kind || (key.kind == .double && found == .int)
        if !fits { wrongKind[name] = "\(found.map(\.rawValue) ?? "?") for \(key.kind)" }
    }
    let label = (path as NSString).lastPathComponent
    for (name, count) in unknown.sorted(by: { $0.key < $1.key }) {
        expect(false, "\(label): \(name) (\(count)×) isn't in the catalog")
    }
    for (name, detail) in wrongKind.sorted(by: { $0.key < $1.key }) {
        expect(false, "\(label): \(name) holds \(detail)")
    }
    let retiredCount = retired.values.reduce(0, +)
    print("\(label): \(plist.count) keys, \(retiredCount) retired in \(retired.count) names, \(appKit) AppKit")
}

finish()
