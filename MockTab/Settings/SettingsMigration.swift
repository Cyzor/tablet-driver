// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Moves a settings domain to the current layout.
///
/// Layout 2 replaces the legacy rules without changing what any context
/// reads. It keeps every value the legacy rules read, removes the ones they
/// never read, settles each hardware fact on the value in effect, then
/// compares every setting in every context, old against new, and writes the
/// old value where the two differ.
///
/// Layout 3 measures Double-Click Distance in pen travel. Each layer's value
/// in screen points carries into `doubleClickTravel` beside it, and the old
/// value stays for older builds.
///
/// A build without layouts can still run on a migrated domain and change it
/// by the legacy rules, leaving the marker as it was. When the build that ran
/// last was one, migration runs again from the legacy layout, so settings
/// read as that build showed them. A legacy domain reads as such a build
/// reads it, without the settings only layouts write.
enum SettingsMigration {
    static let layoutKey = "_settingsLayout"
    static let currentLayout = 3

    /// Retired settings a later layout carries into a new key, so the move
    /// to layout 2 keeps them like current ones.
    static let carriedForward: Set<String> = [SettingKey.doubleClickDistance.name]

    /// Settings only builds with layouts write. A legacy build never reads
    /// them, so after one runs they no longer say what the user saw.
    static let layoutOnlySettings: Set<String> = [SettingKey.doubleClickTravel.name]

    /// Where a setting belonged in the builds migration reads after. They
    /// kept `oncePerTablet` on the tablet, and pens still start from there.
    static func group(of setting: SettingKey) -> SettingGroup {
        SettingKey.oncePerTablet.contains(setting) ? .tablet : setting.group
    }

    static func isPerPen(_ setting: SettingKey) -> Bool { group(of: setting) == .pen }

    /// The earliest build stamp of code that knows layouts. Snapshot
    /// 20261201T0129Z was the last build published without them, and they
    /// arrived 12-02. A doubtful build counts as knowing them, since
    /// migrating again after one could undo its changes.
    static let firstLayoutStamp = "20261201T0200Z"

    struct Report: Equatable {
        /// What migration did, by kind, for the log.
        var counts: [String: Int] = [:]
        /// Contexts whose value still differs, which no write could fix.
        var unresolved: [String] = []

        mutating func count(_ what: String, _ n: Int = 1) { counts[what, default: 0] += n }
    }

    static func needsMigration(_ domain: [String: Any]) -> Bool {
        ((domain[layoutKey] as? Int) ?? 0) < currentLayout
    }

    /// Whether `build`, a version label such as "0.6.2" or
    /// "0.6.2-snapshot-20261203T1459Z", reads settings by the legacy rules:
    /// every release through 0.6.2, and snapshots stamped before layouts. An
    /// unreadable label doesn't count.
    static func predatesLayouts(_ build: String) -> Bool {
        let parts = build.components(separatedBy: "-snapshot-")
        let numbers = parts[0].split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count <= 2, numbers.count == 3, !numbers.contains(nil) else { return false }
        let version = numbers.compactMap { $0 }
        if version.lexicographicallyPrecedes([0, 6, 2]) { return true }
        return version == [0, 6, 2] && (parts.count == 1 || parts[1] < firstLayoutStamp)
    }

    /// `domain` as a legacy build reads it: no layout marker, and none of the
    /// settings only builds with layouts write.
    static func legacyView(of domain: [String: Any]) -> [String: Any] {
        domain.filter { key, _ in
            guard key != layoutKey else { return false }
            guard key.hasPrefix("device-0x"), let name = key.split(separator: ".").last else { return true }
            return !layoutOnlySettings.contains(String(name))
        }
    }

    /// Removes the layout marker when the build that ran last predates
    /// layouts, so migration starts again from the legacy layout. Runs first
    /// at launch: once the build copy records this build, only the missing
    /// marker says a legacy build ran, and it outlasts a crash. Returns
    /// whether it removed the marker.
    static func unmarkIfLegacyBuildRan(domain name: String, defaults: UserDefaults = .standard) -> Bool {
        let domain = defaults.persistentDomain(forName: name) ?? [:]
        guard (domain[layoutKey] as? Int ?? 0) >= 2,
              let previous = domain[SettingsBackup.lastBuildKey] as? String, predatesLayouts(previous)
        else { return false }
        defaults.removeObject(forKey: layoutKey)
        return true
    }

    /// Migrates the settings in `defaults` in place, after `backUp` saves a
    /// copy, when they predate the current layout. Runs before anything reads
    /// settings. A failed copy is logged and migration goes ahead, since this
    /// build reads only the current layout. Also records `build` as the last
    /// one launched, so after a failed build copy the next launch can't take
    /// the domain for one a legacy build left. Returns nil when nothing
    /// needed migrating.
    static func migrateIfNeeded(
        domain name: String, defaults: UserDefaults = .standard, build: String? = nil, backUp: () -> Bool
    ) -> (report: Report, backedUp: Bool)? {
        let domain = defaults.persistentDomain(forName: name) ?? [:]
        guard needsMigration(domain) else { return nil }
        let backedUp = backUp()
        let result = migrate(domain)
        var migrated = result.domain
        if let build { migrated[SettingsBackup.lastBuildKey] = build }
        for (key, value) in writes(from: domain, to: migrated) {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        return (result.report, backedUp)
    }

    /// The writes that turn `domain` into `migrated`; a nil value removes the
    /// key. New values come first, so each fact reaches the tablet before its
    /// copies go, then removals, then the build and the marker. A crash can
    /// stop them anywhere: the marker stays old, and migrating what's left
    /// reads the same as migrating `domain`.
    static func writes(from domain: [String: Any], to migrated: [String: Any]) -> [(key: String, value: Any?)] {
        let last = [SettingsBackup.lastBuildKey, layoutKey]
        let changed = migrated.filter { !same(domain[$0.key], $0.value) }
        let sets: [(key: String, value: Any?)] = changed.filter { !last.contains($0.key) }.map { ($0.key, $0.value) }
        let removals: [(key: String, value: Any?)] = domain.keys.filter { migrated[$0] == nil }.map { ($0, nil) }
        let ending: [(key: String, value: Any?)] = last.compactMap { key in changed[key].map { (key, $0) } }
        return sets + removals + ending
    }

    /// The migrated domain and what migration did. Keys outside tablet
    /// namespaces come through unchanged, apart from the layout marker.
    static func migrate(_ domain: [String: Any]) -> (domain: [String: Any], report: Report) {
        let layout = (domain[layoutKey] as? Int) ?? 0
        let domain = layout < 2 ? legacyView(of: domain) : domain
        var out = domain
        var report = Report()
        if layout < 2 {
            for prefix in tabletPrefixes(in: domain) {
                let tablet = LegacyTablet(prefix: prefix, domain: domain)
                tablet.migrate(into: &out, report: &report)
            }
        }
        if layout < 3 { carryDoubleClickDistance(in: &out, report: &report) }
        out[layoutKey] = currentLayout
        return (out, report)
    }

    /// Layout 3: every tablet layer's Double-Click Distance, in screen
    /// points, gains a `doubleClickTravel` beside it, unless the layer holds
    /// one already. A bare key stays as it is; layout 2 never reads it.
    static func carryDoubleClickDistance(in out: inout [String: Any], report: inout Report) {
        let old = SettingKey.doubleClickDistance.name
        for key in out.keys where key.hasPrefix("device-0x") && key.hasSuffix("." + old) {
            let travel = String(key.dropLast(old.count)) + SettingKey.doubleClickTravel.name
            guard out[travel] == nil, let points = (out[key] as? NSNumber)?.doubleValue else { continue }
            out[travel] = SettingKey.doubleClickTravel(fromScreenPoints: points)
            report.count("double-click distances carried to pen travel")
        }
    }

    static func tabletPrefixes(in domain: [String: Any]) -> [String] {
        let pattern = try! NSRegularExpression(pattern: #"^device-0x[0-9A-Fa-f]+(#[^.]+)?\."#)
        var prefixes = Set<String>()
        for key in domain.keys {
            let range = NSRange(key.startIndex..., in: key)
            if let match = pattern.firstMatch(in: key, range: range), let r = Range(match.range, in: key) {
                prefixes.insert(String(key[r]))
            }
        }
        return prefixes.sorted()
    }

    static let genericPens: Set<String> = ["stylus", "eraser", "mouse"]

    /// Settings that live on the tablet alone and that the legacy rules read
    /// per tablet: hardware facts, and the two app-wide keys the tablet's
    /// loader reads. Other app-wide keys never had a tablet value.
    static let tabletOnlySettings: [SettingKey] =
        SettingKey.all.filter { $0.group == .hardware && !$0.retired && !$0.isFamily }
        + [.touchOnsetDelayMs, .touchTapStabilizationPt]
}

/// One tablet's settings under the legacy rules.
private struct LegacyTablet {
    let prefix: String
    let original: StoredValues
    /// Profile ID (uppercase UUID string) → keys it holds.
    let profiles: [String: Set<String>]
    let profileOrder: [String]
    /// Bundle ID → keys the override holds.
    let overrides: [String: Set<String>]
    let overrideOrder: [String]
    let overrideNames: [String: String]
    let active: String?
    let pens: [String]

    init(prefix: String, domain: [String: Any]) {
        self.prefix = prefix
        original = StoredValues(values: domain)
        func list(_ key: String) -> [[String: Any]] {
            guard let data = domain[prefix + key] as? Data,
                  let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
            else { return [] }
            return items
        }
        var profiles: [String: Set<String>] = [:], order: [String] = []
        for item in list("_presets") {
            guard let id = (item["id"] as? String)?.uppercased(), profiles[id] == nil else { continue }
            profiles[id] = Set(item["overriddenKeys"] as? [String] ?? [])
            order.append(id)
        }
        self.profiles = profiles
        profileOrder = order
        var overrides: [String: Set<String>] = [:], names: [String: String] = [:], oorder: [String] = []
        for item in list("_appOverrides") {
            guard let id = item["bundleID"] as? String, overrides[id] == nil else { continue }
            overrides[id] = Set(item["overriddenKeys"] as? [String] ?? [])
            names[id] = item["appName"] as? String
            oorder.append(id)
        }
        self.overrides = overrides
        overrideOrder = oorder
        overrideNames = names
        let active = (domain[prefix + "_activeProfile"] as? String)?.uppercased()
        self.active = active.flatMap { profiles[$0] != nil ? $0 : nil }
        var pens = Set<String>()
        for item in list("_knownTools") { if let id = item["id"] as? String { pens.insert(id) } }
        for key in domain.keys where key.hasPrefix(prefix + "tool-") {
            let rest = key.dropFirst(prefix.count + "tool-".count)
            if let dot = rest.firstIndex(of: ".") { pens.insert(String(rest[..<dot])) }
        }
        self.pens = pens.subtracting(SettingsMigration.genericPens).sorted()
    }

    func profilePrefix(_ id: String) -> String { "\(prefix)preset-\(id)." }
    func overridePrefix(_ id: String) -> String { "\(prefix)appOverride-\(id)." }
    func penPrefix(_ id: String) -> String { "\(prefix)tool-\(id)." }

    // MARK: Contexts

    struct Context: Hashable {
        var profile: String?
        var app: String?
        var pen: String?
    }

    func contexts(pens withPens: Bool) -> [Context] {
        var out: [Context] = []
        for p in [nil] + profileOrder.map(Optional.some) {
            for a in [nil] + overrideOrder.map(Optional.some) {
                for n in withPens ? [nil] + pens.map(Optional.some) : [nil] {
                    out.append(Context(profile: p, app: a, pen: n))
                }
            }
        }
        return out
    }

    // MARK: Legacy reads

    func legacyContext(_ c: Context) -> SettingsContext {
        SettingsContext(
            tablet: prefix,
            override: c.app.map { SettingsLayer(prefix: overridePrefix($0), keys: overrides[$0] ?? []) },
            profile: c.profile.map { SettingsLayer(prefix: profilePrefix($0), keys: profiles[$0] ?? []) })
    }

    /// What `key` read in context `c` under the legacy rules; nil for the default.
    func oldValue(_ key: String, _ c: Context) -> Any? {
        let rules = LegacyRules(source: original)
        let ctx = legacyContext(c)
        switch key {
        case SettingKey.touchRingSlotsJSON.name:
            return original.object(forKey: rules.ringSlotsLayer(in: ctx) + key)
        case SettingKey.rotariesJSON.name:
            return original.object(forKey: rules.rotariesLayer(in: ctx, seedsFromShared: false).prefix + key) as? Data
        case SettingKey.targetDisplayUUID.name:
            guard rules.tabletLayer(for: key, in: ctx) == rules.tabletLayer(for: SettingKey.targetDisplayIndex.name, in: ctx)
            else { return nil }
            return rules.tabletLayer(for: key, in: ctx).flatMap { original.object(forKey: $0 + key) }
        default:
            break
        }
        if SettingKey.named(key).map(SettingsMigration.isPerPen) == true {
            let pen = PenContext(
                own: c.pen.map(penPrefix) ?? prefix, base: c.pen == nil ? nil : prefix,
                override: c.app.map(overridePrefix), profile: ctx.profile)
            if key == SettingKey.pressureCurve.name { return rules.penCurveData(in: pen) }
            return rules.penLayers(for: key, in: pen).lazy.compactMap { original.object(forKey: $0 + key) }.first
        }
        return rules.tabletLayer(for: key, in: ctx).flatMap { original.object(forKey: $0 + key) }
    }

    // MARK: New reads

    func arrangement(_ c: Context) -> Arrangement {
        Arrangement(tablet: prefix, profile: c.profile.flatMap(UUID.init(uuidString:)), app: c.app)
    }

    /// What `key` reads in context `c` under the new rules, in `values`.
    func newValue(_ key: String, _ c: Context, in values: StoredValues) -> Any? {
        let rules = SettingsRules(source: values)
        let arr = arrangement(c)
        switch key {
        case SettingKey.touchRingSlotsJSON.name:
            return values.object(forKey: rules.ringSlotsLayer(in: arr) + key)
        case SettingKey.rotariesJSON.name:
            return values.object(forKey: rules.rotariesLayer(in: arr, seedsFromShared: false).prefix + key) as? Data
        case SettingKey.targetDisplayUUID.name:
            guard rules.layer(for: key, in: arr) == rules.layer(for: SettingKey.targetDisplayIndex.name, in: arr)
            else { return nil }
            return rules.layer(for: key, in: arr).flatMap { values.object(forKey: $0 + key) }
        default:
            break
        }
        if SettingKey.named(key).map(SettingsMigration.isPerPen) == true {
            let layers = rules.penLayers(for: key, in: arr, pen: c.pen)
            if key == SettingKey.pressureCurve.name { return rules.data(for: key, in: layers) }
            return layers.lazy.compactMap { values.object(forKey: $0 + key) }.first
        }
        return rules.layer(for: key, in: arr).flatMap { values.object(forKey: $0 + key) }
    }

    // MARK: Migration

    func migrate(into out: inout [String: Any], report: inout SettingsMigration.Report) {
        // 1. Keep what the legacy rules read; remove what they never read.
        for key in out.keys where key.hasPrefix(prefix) {
            let rest = String(key.dropFirst(prefix.count))
            guard let name = rest.split(separator: ".").last.map(String.init), !name.hasPrefix("_") else { continue }
            guard let setting = SettingKey.named(name) else {
                report.count("unknown keys left as they are")
                continue
            }
            if setting.retired, !SettingsMigration.carriedForward.contains(name) {
                out[key] = nil
                report.count("retired values removed")
                continue
            }
            // Only builds with layouts give a pen its own, at any depth.
            if SettingKey.oncePerTablet.contains(setting), isPenLayer(rest.dropLast(name.count)) {
                out[key] = nil
                report.count("non-pen values under a pen removed")
                continue
            }
            if let reason = unreadReason(rest: rest, name: name, group: SettingsMigration.group(of: setting)) {
                out[key] = nil
                report.count(reason)
            }
        }

        // 2. Facts and app-wide keys: the value in effect, on the tablet.
        let inEffect = Context(profile: active, app: nil, pen: nil)
        for setting in SettingsMigration.tabletOnlySettings {
            let value = oldValue(setting.name, inEffect)
            if let value {
                if !same(out[prefix + setting.name], value) { report.count("facts set to the value in effect") }
                out[prefix + setting.name] = value
            }
            let effective = value ?? setting.defaultValue?.plain
            for c in contexts(pens: false) where !same(oldValue(setting.name, c) ?? setting.defaultValue?.plain, effective) {
                report.count("facts that differed in another context")
            }
        }

        // 3. Compare every context; write the old value where they differ.
        var createdOverrides: [String: [String]] = [:]
        let keys = SettingKey.all.filter {
            (!$0.retired || SettingsMigration.carriedForward.contains($0.name))
                && !$0.isFamily && ($0.group == .tablet || $0.group == .pen)
        }
        for setting in keys {
            let key = setting.name
            let all = contexts(pens: SettingsMigration.isPerPen(setting))
            func misses(_ values: StoredValues) -> Set<Context> {
                Set(all.filter { c in
                    let old = oldValue(key, c)
                    return old != nil && !same(newValue(key, c, in: values), old)
                })
            }
            var missing = misses(StoredValues(values: out))
            for c in all where missing.contains(c) {
                guard let old = oldValue(key, c) else { continue }
                let pinKey = key == SettingKey.targetDisplayUUID.name ? SettingKey.targetDisplayIndex.name : nil
                var placed = false
                for (layer, kind) in candidates(c, isPen: SettingsMigration.isPerPen(setting)) {
                    let saved = out[layer + key], savedPair = pinKey.map { out[layer + $0] }
                    out[layer + key] = old
                    if let pinKey { out[layer + pinKey] = oldValue(pinKey, c) }
                    let after = misses(StoredValues(values: out))
                    if !after.contains(c) && after.isSubset(of: missing) {
                        missing = after
                        placed = true
                        report.count("values pinned in \(kind)")
                        if let app = c.app, let profile = c.profile, layer.hasPrefix(overridePrefixIn(profile, app)) {
                            createdOverrides[profile, default: []].append(app)
                        }
                        break
                    }
                    out[layer + key] = saved
                    if let pinKey, let savedPair { out[layer + pinKey] = savedPair }
                }
                if !placed { report.count("contexts no write could fix") }
            }
        }

        // Profiles that gained an override for an app list it.
        for (profile, apps) in createdOverrides {
            let listKey = profilePrefix(profile) + "_appOverrides"
            var items = (out[listKey] as? Data).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
            for app in Set(apps) where !items.contains(where: { $0["bundleID"] as? String == app }) {
                items.append(["bundleID": app, "appName": overrideNames[app] ?? app, "overriddenKeys": [String]()])
            }
            out[listKey] = try? JSONSerialization.data(withJSONObject: items, options: [.sortedKeys])
        }

        // 4. Verify.
        let values = StoredValues(values: out)
        for setting in keys {
            for c in contexts(pens: SettingsMigration.isPerPen(setting)) {
                let old = oldValue(setting.name, c)
                guard old != nil, !same(newValue(setting.name, c, in: values), old) else { continue }
                report.unresolved.append("\(prefix)\(setting.name) profile \(c.profile ?? "-") app \(c.app ?? "-") pen \(c.pen ?? "-")")
            }
        }
    }

    func overridePrefixIn(_ profile: String, _ app: String) -> String { "\(profilePrefix(profile))appOverride-\(app)." }

    /// Whether `path`, a layer within the tablet's settings, belongs to one pen.
    func isPenLayer(_ path: Substring) -> Bool {
        var path = path.dropLast()  // the dot before the setting's name
        if path.hasPrefix("preset-") { path = path.drop { $0 != "." }.dropFirst() }
        // A bundle ID has dots of its own.
        if path.hasPrefix("appOverride-"), overrides[String(path.dropFirst("appOverride-".count))] != nil { return false }
        return path.split(separator: ".").last?.hasPrefix("tool-") == true
    }

    /// Why the legacy rules never read the value at `rest`, or nil when they did.
    func unreadReason(rest: String, name: String, group: SettingGroup) -> String? {
        let tabletOnly = group == .hardware || group == .appWide
        if rest.hasPrefix("preset-") {
            let id = String(rest.dropFirst("preset-".count).prefix(36)).uppercased()
            guard let keys = profiles[id] else { return "values of profiles no longer listed removed" }
            if tabletOnly { return "fact copies in profiles removed" }
            return keys.contains(name) ? nil : "profile values never read removed"
        }
        if rest.hasPrefix("appOverride-") {
            let id = String(rest.dropFirst("appOverride-".count).dropLast(name.count + 1))
            guard let keys = overrides[id] else { return "values of app overrides no longer listed removed" }
            if tabletOnly { return "fact copies in app overrides removed" }
            return group == .pen || keys.contains(name) ? nil : "app override values never read removed"
        }
        if rest.hasPrefix("tool-") {
            return group == .pen ? nil : "non-pen values under a pen removed"
        }
        return nil
    }

    /// Layers to try for an old value context `c` no longer reads, least
    /// specific first.
    func candidates(_ c: Context, isPen: Bool) -> [(String, String)] {
        let arrangement = c.profile.map(profilePrefix) ?? prefix
        let place = c.profile == nil ? "the tablet" : "a profile"
        var out = [(arrangement, place)]
        if isPen, let pen = c.pen { out.append(("\(arrangement)tool-\(pen).", "\(place)'s pen")) }
        if let app = c.app {
            let layer = "\(arrangement)appOverride-\(app)."
            out.append((layer, "\(place)'s app override"))
            if isPen, let pen = c.pen { out.append(("\(layer)tool-\(pen).", "\(place)'s app override pen")) }
        }
        return out
    }
}

extension SettingDefault {
    /// The value as UserDefaults stores it.
    var plain: Any {
        switch self {
        case .bool(let v): return v
        case .int(let v): return v
        case .double(let v): return v
        case .string(let v): return v
        }
    }
}

/// Whether two stored values are equal.
private func same(_ a: Any?, _ b: Any?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (a?, b?): return (a as AnyObject).isEqual(b)
    default: return false
    }
}
