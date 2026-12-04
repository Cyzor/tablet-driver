// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

// Checks SettingsMigration on generated domains and on exported ones: every
// setting in every context reads the same value after migration as before.
// "Before" comes from the frozen legacy routing code (settings-store-tests'
// oracle.swift); "after" from a reader written here, apart from the app's.
//
// Usage: settings-migration-tests [ROUNDS] [DOMAIN.plist ...]

import Foundation

var arguments = Array(CommandLine.arguments.dropFirst())
let rounds = arguments.first.flatMap(Int.init) ?? 200
if arguments.first.flatMap(Int.init) != nil { arguments.removeFirst() }

struct SplitMix {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func chance(_ p: Double) -> Bool { Double(next() % 10_000) / 10_000 < p }
    mutating func pick<T>(_ items: [T]) -> T { items[Int(next() % UInt64(items.count))] }
}

func equal(_ a: Any?, _ b: Any?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (a?, b?): return (a as AnyObject).isEqual(b)
    default: return false
    }
}

// MARK: - Reading a domain, independently of the app

struct Tablet {
    let prefix: String
    var profiles: [(id: String, keys: Set<String>)] = []
    var overrides: [(id: String, keys: Set<String>)] = []
    var pens: [String] = []
    var active: String?

    init(prefix: String, _ d: [String: Any]) {
        self.prefix = prefix
        func list(_ k: String) -> [[String: Any]] {
            (d[prefix + k] as? Data).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
        }
        for p in list("_presets") {
            if let id = (p["id"] as? String)?.uppercased(), !profiles.contains(where: { $0.id == id }) {
                profiles.append((id, Set(p["overriddenKeys"] as? [String] ?? [])))
            }
        }
        for o in list("_appOverrides") {
            if let id = o["bundleID"] as? String, !overrides.contains(where: { $0.id == id }) {
                overrides.append((id, Set(o["overriddenKeys"] as? [String] ?? [])))
            }
        }
        var pens = Set(list("_knownTools").compactMap { $0["id"] as? String })
        for k in d.keys where k.hasPrefix(prefix + "tool-") {
            let rest = k.dropFirst(prefix.count + 5)
            if let dot = rest.firstIndex(of: ".") { pens.insert(String(rest[..<dot])) }
        }
        self.pens = pens.subtracting(["stylus", "eraser", "mouse"]).sorted()
        let a = (d[prefix + "_activeProfile"] as? String)?.uppercased()
        active = profiles.contains { $0.id == a } ? a : nil
    }

    func pp(_ id: String) -> String { "\(prefix)preset-\(id)." }
    func op(_ id: String) -> String { "\(prefix)appOverride-\(id)." }
    func tp(_ id: String) -> String { "\(prefix)tool-\(id)." }
}

/// Before: the legacy rules, through the frozen oracle.
func oldRead(_ key: String, _ t: Tablet, _ d: [String: Any], profile: Int?, app: Int?, pen: String?) -> Any? {
    let ud = Domain(d)
    let o = app.map { OracleLayer(prefix: t.op(t.overrides[$0].id), keys: t.overrides[$0].keys) }
    let p = profile.map { OracleLayer(prefix: t.pp(t.profiles[$0].id), keys: t.profiles[$0].keys) }
    switch key {
    case "touchRingSlotsJSON":
        return d[Oracle.touchRingSlotsLayer(device: t.prefix, override: o, profile: p) + key]
    case "rotariesJSON":
        return d[Oracle.rotariesLayer(ud.defaults, device: t.prefix, override: o, profile: p, seeds: false).prefix + key] as? Data
    case "targetDisplayUUID":
        let a = Oracle.resolveLayer(ud.defaults, key: key, device: t.prefix, override: o, profile: p)
        let b = Oracle.resolveLayer(ud.defaults, key: "targetDisplayIndex", device: t.prefix, override: o, profile: p)
        return a == b ? a.flatMap { d[$0 + key] } : nil
    default: break
    }
    if SettingKey.named(key)?.group == .pen {
        let layers = Oracle.readPrefixes(key, prefix: pen.map(t.tp) ?? t.prefix, fallbackPrefix: pen == nil ? nil : t.prefix,
                                         overridePrefix: o?.prefix, profilePrefix: p?.prefix, profileKeys: p?.keys ?? [])
        if key == "pressureCurve" { return Oracle.penCurveData(ud.defaults, layers: layers) }
        return layers.lazy.compactMap { d[$0 + key] }.first
    }
    return Oracle.resolveLayer(ud.defaults, key: key, device: t.prefix, override: o, profile: p).flatMap { d[$0 + key] }
}

/// After: the layout 2 rules, written out plainly.
func newRead(_ key: String, _ t: Tablet, _ d: [String: Any], profile: String?, app: String?, pen: String?) -> Any? {
    let group = SettingKey.named(key)?.group
    if group == .hardware { return d[t.prefix + key] }
    if group == .appWide { return d[t.prefix + key] ?? d[key] }
    var chain: [String] = []
    if let app {
        if let profile { chain.append(t.pp(profile) + "appOverride-\(app).") }
        chain.append(t.op(app))
    }
    if let profile { chain.append(t.pp(profile)) }
    chain.append(t.prefix)
    func first(_ k: String) -> String? { chain.first { d[$0 + k] != nil } }
    switch key {
    case "touchRingSlotsJSON": return d[(first(key) ?? t.prefix) + key]
    case "rotariesJSON": return first(key).flatMap { d[$0 + key] as? Data }
    case "targetDisplayUUID":
        return first(key) == first("targetDisplayIndex") ? first(key).flatMap { d[$0 + key] } : nil
    default: break
    }
    if group == .pen {
        let layers = pen.map { pen in chain.flatMap { ["\($0)tool-\(pen).", $0] } } ?? chain
        if key == "pressureCurve" { return layers.lazy.compactMap { d[$0 + key] as? Data }.first }
        return layers.lazy.compactMap { d[$0 + key] }.first
    }
    return first(key).flatMap { d[$0 + key] }
}

/// A throwaway UserDefaults suite holding `d`, for the oracle's signatures.
final class Domain {
    static let suite = "com.cyzor.mocktab.settings-migration-tests"
    static var current: [String: Any]?
    let defaults: UserDefaults
    init(_ d: [String: Any]) {
        defaults = UserDefaults(suiteName: Self.suite)!
        if Self.current.map({ NSDictionary(dictionary: $0).isEqual(to: d) }) != true {
            defaults.removePersistentDomain(forName: Self.suite)
            defaults.setPersistentDomain(d, forName: Self.suite)
            Self.current = d
        }
    }
}

// MARK: - The check

func check(_ before: [String: Any], label: String) {
    let (after, report) = SettingsMigration.migrate(before)
    expectEqual(after[SettingsMigration.layoutKey] as? Int, SettingsMigration.currentLayout, "\(label): layout marker")
    expect(!SettingsMigration.needsMigration(after), "\(label): migrated domain needs no migration")
    for (k, v) in before where !k.hasPrefix("device-0x") {
        expect(equal(after[k], v), "\(label): \(k) outside tablets changed")
    }
    // New tablet keys are only pins, facts, and profiles' override lists.
    let allowed: Set<SettingGroup> = [.tablet, .pen, .hardware]
    for k in after.keys where k.hasPrefix("device-0x") && before[k] == nil {
        let name = String(k.split(separator: ".").last ?? "")
        let ok = name == "_appOverrides" || name == "touchOnsetDelayMs" || name == "touchTapStabilizationPt"
            || SettingKey.named(name).map { allowed.contains($0.group) } == true
        expect(ok, "\(label): migration added \(k)")
    }
    var compared = 0, differ = 0
    for prefix in SettingsMigration.tabletPrefixes(in: before) {
        let t = Tablet(prefix: prefix, before)
        let keys = SettingKey.all.filter {
            (!$0.retired || SettingsMigration.carriedForward.contains($0.name))
                && !$0.isFamily && ($0.group == .tablet || $0.group == .pen)
        }
        for setting in keys {
            let pens: [String?] = setting.group == .pen ? [nil] + t.pens.map(Optional.some) : [nil]
            for p in [nil] + Array(t.profiles.indices).map(Optional.some) {
                for a in [nil] + Array(t.overrides.indices).map(Optional.some) {
                    for n in pens {
                        // Layout 3 reads the old distance as pen travel.
                        let old = setting.name == SettingKey.doubleClickTravel.name
                            ? oldRead(SettingKey.doubleClickDistance.name, t, before, profile: p, app: a, pen: n)
                                .flatMap { ($0 as? NSNumber)?.doubleValue }
                                .map(SettingKey.doubleClickTravel(fromScreenPoints:))
                            : oldRead(setting.name, t, before, profile: p, app: a, pen: n)
                        let new = newRead(setting.name, t, after, profile: p.map { t.profiles[$0].id },
                                          app: a.map { t.overrides[$0].id }, pen: n)
                        compared += 1
                        if !equal(old, new) {
                            differ += 1
                            if differ <= 5 {
                                expect(false, "\(label): \(prefix)\(setting.name) profile \(p.map { t.profiles[$0].id } ?? "-") app \(a.map { t.overrides[$0].id } ?? "-") pen \(n ?? "-"): \(String(describing: old)) became \(String(describing: new))")
                            }
                        }
                    }
                }
            }
        }
        // Facts: the value in effect, on the tablet, and nowhere else.
        let activeIndex = t.profiles.firstIndex { $0.id == t.active }
        for setting in SettingKey.all where setting.group == .hardware && !setting.isFamily && !setting.retired {
            let inEffect = oldRead(setting.name, t, before, profile: activeIndex, app: nil, pen: nil)
            if inEffect != nil { expect(equal(after[prefix + setting.name], inEffect), "\(label): \(prefix)\(setting.name) in effect") }
            let copies = after.keys.filter { $0.hasPrefix(prefix) && $0 != prefix + setting.name && $0.hasSuffix("." + setting.name) }
            expect(copies.isEmpty, "\(label): \(setting.name) copies left at \(copies.prefix(2))")
        }
    }
    if differ > 5 { expect(false, "\(label): \(differ - 5) more contexts differ") }
    expect(report.unresolved.isEmpty, "\(label): migration reports \(report.unresolved.count) unresolved, e.g. \(report.unresolved.prefix(2))")
    print("\(label): \(compared) contexts compared, \(differ) differ; " +
          report.counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
}

// MARK: - Generated domains

var rng = SplitMix(state: 42)
// Domains before layout 3 never held pen travel.
let settingNames = SettingKey.all
    .filter { !$0.isFamily && $0.group != .registry && $0 != .doubleClickTravel }.map(\.name)

func value(for name: String) -> Any {
    if name == SettingKey.doubleClickDistance.name { return rng.pick([0, 3, 8, 10, 12.5, 13, 16, 17, 20.0]) }
    let kind = SettingKey.named(name)?.kind ?? .string
    switch kind {
    case .bool: return rng.chance(0.5)
    case .int: return Int(rng.next() % 5)
    case .double: return Double(rng.next() % 400) / 100
    case .data: return Data("{\"v\":\(rng.next() % 6)}".utf8)
    default: return "v\(rng.next() % 6)"
    }
}

func generated() -> [String: Any] {
    var d: [String: Any] = ["showInDock": true]
    let tablet = rng.pick(["device-0xFA.", "device-0x358.", "device-0x358#AB12."])
    let profileIDs = (0..<Int(rng.next() % 3)).map { _ in UUID().uuidString }
    let apps = (0..<Int(rng.next() % 3)).map { "com.example.App\($0)" }
    let pens = (0..<Int(rng.next() % 3)).map { String(format: "0x%08X", $0 + 0x1000) }
    func keys() -> [String] { settingNames.filter { _ in rng.chance(0.3) } }
    func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }
    let profileKeys = profileIDs.map { _ in keys() }, appKeys = apps.map { _ in keys() }
    d[tablet + "_presets"] = json(zip(profileIDs, profileKeys).map { ["id": $0, "name": "P", "overriddenKeys": $1] })
    d[tablet + "_appOverrides"] = json(zip(apps, appKeys).map { ["bundleID": $0, "appName": "A", "overriddenKeys": $1] })
    d[tablet + "_knownTools"] = json((pens + ["stylus"]).map { ["id": $0, "nickname": "", "kind": "Pen"] })
    if let active = profileIDs.first, rng.chance(0.6) { d[tablet + "_activeProfile"] = active }
    var layers = [tablet] + profileIDs.map { "\(tablet)preset-\($0)." } + apps.map { "\(tablet)appOverride-\($0)." }
    layers += pens.map { "\(tablet)tool-\($0)." }
    layers.append("\(tablet)preset-\(UUID().uuidString).")  // a deleted profile's leftovers
    for layer in layers {
        for name in settingNames where rng.chance(0.25) { d[layer + name] = value(for: name) }
        // A display's UUID was only ever saved beside its index.
        if d[layer + "targetDisplayUUID"] != nil && d[layer + "targetDisplayIndex"] == nil {
            d[layer + "targetDisplayIndex"] = value(for: "targetDisplayIndex")
        }
    }
    for name in settingNames where rng.chance(0.03) { d[name] = value(for: name) }  // bare keys
    // Listing a ring or rotary layout always came with its value; reading
    // those, the old rules stop at the listing layer even when it's empty.
    let listed = Array(zip(profileIDs.map { "\(tablet)preset-\($0)." }, profileKeys))
        + Array(zip(apps.map { "\(tablet)appOverride-\($0)." }, appKeys))
    for (layer, names) in listed {
        for name in ["touchRingSlotsJSON", "rotariesJSON"] where names.contains(name) && d[layer + name] == nil {
            d[layer + name] = value(for: name)
        }
    }
    return d
}

for round in 0..<rounds { check(generated(), label: "generated \(round)") }

for path in arguments {
    guard let data = FileManager.default.contents(atPath: path),
          let d = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    else { expect(false, "can't read \(path)"); continue }
    check(d, label: (path as NSString).lastPathComponent)
}
// At launch: the migration applies in place, after the copy, and only once.
do {
    let suite = Domain.suite + ".launch"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    let d = generated()
    defaults.setPersistentDomain(d, forName: suite)
    var copies = 0
    let first = SettingsMigration.migrateIfNeeded(domain: suite, defaults: defaults) { copies += 1; return true }
    let expected = SettingsMigration.migrate(d).domain
    let applied = defaults.persistentDomain(forName: suite) ?? [:]
    expect(first != nil && copies == 1, "launch migration runs once, after a copy")
    expect(Set(applied.keys) == Set(expected.keys) && expected.allSatisfy { equal(applied[$0.key], $0.value) },
           "launch migration leaves the domain as migrate() does")
    expect(SettingsMigration.migrateIfNeeded(domain: suite, defaults: defaults) { copies += 1; return true } == nil
           && copies == 1, "a second launch does nothing")
    defaults.removePersistentDomain(forName: suite)
    let failed = SettingsMigration.migrateIfNeeded(domain: suite, defaults: defaults) { false }
    expect(failed?.backedUp == false && defaults.integer(forKey: SettingsMigration.layoutKey) == SettingsMigration.currentLayout,
           "a failed copy is reported and migration goes ahead")
    defaults.removePersistentDomain(forName: suite)
}

// Layout 2 to 3: only the double-click carry runs.
do {
    let t = "device-0x358.", profile = "8C0D3C9E-2B7A-4F25-9A61-0D4C1B5E7F00", unlisted = UUID().uuidString
    let old = SettingKey.doubleClickDistance.name, new = SettingKey.doubleClickTravel.name
    let before: [String: Any] = [
        SettingsMigration.layoutKey: 2,
        t + "_presets": try! JSONSerialization.data(withJSONObject: [["id": profile, "name": "P", "overriddenKeys": [String]()]]),
        t + old: 10.0,
        t + "preset-\(profile)." + old: 20.0,
        t + "appOverride-com.example.A." + old: 0.0,
        t + "preset-\(profile).appOverride-com.example.A." + old: 5,
        t + "appOverride-com.example.B." + old: 15.0,
        t + "appOverride-com.example.B." + new: 1.0,
        t + "preset-\(unlisted).smoothingStrength": 0.5,
        old: 12.0,
    ]
    let (after, report) = SettingsMigration.migrate(before)
    let expected: [String: Double] = [
        t + new: 4,
        t + "preset-\(profile)." + new: 9,
        t + "appOverride-com.example.A." + new: 0,
        t + "preset-\(profile).appOverride-com.example.A." + new: 2,
        t + "appOverride-com.example.B." + new: 1,
    ]
    for (key, travel) in expected { expectEqual(after[key] as? Double, travel, "layout 2: \(key)") }
    for (key, value) in before where key != SettingsMigration.layoutKey {
        expect(equal(after[key], value), "layout 2: \(key) kept")
    }
    expect(after[new] == nil, "layout 2: the bare distance stays bare")
    expectEqual(after.count, before.count + 4, "layout 2: four keys added")
    expectEqual(report.counts, ["double-click distances carried to pen travel": 4], "layout 2: only the carry runs")
    expectEqual(after[SettingsMigration.layoutKey] as? Int, 3, "layout 2: marker moves to 3")
    var again = after
    again[SettingsMigration.layoutKey] = 2
    expect(NSDictionary(dictionary: SettingsMigration.migrate(again).domain).isEqual(to: after), "layout 2: the carry is idempotent")
}

UserDefaults(suiteName: Domain.suite)?.removePersistentDomain(forName: Domain.suite)
finish()
