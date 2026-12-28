// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The saved configuration file, format 3: every tablet's settings, layer by
/// layer, written out and read back exactly. Works on a plain settings
/// dictionary, so a harness can run it outside the app.
///
/// A file nests tablet → its own settings, app overrides, profiles (each
/// with its own app overrides), and pens within each. A setting the file
/// lists as null, or leaves out of a layer it holds, was never chosen there;
/// importing clears it.
enum ConfigurationArchive {
    static let format = "mocktab-configuration"
    static let version = 3

    // MARK: - Model

    /// One layer's settings: its own values and each pen's.
    struct Layer {
        var settings: [String: Any] = [:]
        var pens: [String: [String: Any]] = [:]
        /// Damaged parts that stay as they are here: a name, "tool-ID.name",
        /// "tool-ID" for a whole pen, or "settings" or "pens" for all of them.
        var keep: Set<String> = []

        func keeps(_ name: String, pen: String?) -> Bool {
            guard let pen else { return keep.contains(name) || keep.contains("settings") }
            return keep.contains("tool-\(pen).\(name)") || keep.contains("tool-\(pen)") || keep.contains("pens")
        }
    }

    struct App {
        var bundleID: String
        var entry: [String: Any]
        var layer = Layer()
    }

    struct Arrangement {
        var layer = Layer()
        var apps: [App] = []
    }

    struct Profile {
        /// Nil for an older file, which matches profiles by name.
        var id: String?
        var name: String
        var entry: [String: Any]
        var arrangement = Arrangement()
    }

    struct Tablet {
        var productID: Int
        var token: String?
        var serial: String?
        var model: String
        var nickname: String
        var vendorID: Int?
        var base = Arrangement()
        var profiles: [Profile] = []
        var activeProfile: String?
        /// For an older file: the position in `profiles` of the one active at export.
        var activeProfileIndex: Int?
        var knownPens: [[String: Any]] = []

        var label: String { nickname.isEmpty ? model : nickname }
    }

    struct File {
        var created: Date?
        var build: String
        /// An older file holds part of the settings and never clears one.
        var partial: Bool
        /// Settings the writer knew: one it knew and left out was never chosen.
        var writerKnew: Set<String>
        var tablets: [Tablet]
        /// Damaged parts skipped while reading; the sheet says so.
        var skippedSettings = 0
        var skippedTablets = 0
    }

    /// A tablet as this Mac knows it.
    struct LocalTablet {
        var prefix: String
        var productID: Int
        var instance: String?
        var token: String?
        var serial: String?
        var nickname: String
        var model: String
        /// In the known-tablet list. A tablet that isn't holds only leftover
        /// settings, with nothing to tell one unit from another.
        var listed = true
    }

    /// One tablet of the file, the local tablet it goes to, and whether it's checked.
    struct Row: Identifiable {
        enum Match { case serial, token, model, none }
        let id: Int
        var tablet: Tablet
        var prefix: String
        var local: LocalTablet?
        var match: Match
        /// A new row in the known-tablet list, with this instance token.
        var newRowInstance: String?
        var selected: Bool
    }

    enum Failure: Error, Equatable {
        /// Something other than a configuration file.
        case notConfiguration
        /// A file with nothing readable left in it.
        case damaged
        case newer(String)
        case noTablets
        /// A stored value the file can't hold; export stops.
        case unencodable(String)
        /// One part of a file; reading skips it and goes on.
        case wrongKind(String)
    }

    // MARK: - The catalog

    /// Whether `name` is a setting this build knows.
    static func knows(_ name: String) -> Bool {
        SettingKey.named(name).map { !$0.retired && $0.group != .registry } ?? false
    }

    static func isRetired(_ name: String) -> Bool { SettingKey.named(name)?.retired ?? false }

    /// The names this build writes in "knows": each setting, and each
    /// family by its prefix.
    static var knownNames: [String] {
        SettingKey.all.filter { !$0.retired && $0.group != .registry }.map(\.name).sorted()
    }

    /// Whether a writer that knew `knew` knew `name`.
    static func writer(_ knew: Set<String>, knew name: String) -> Bool {
        if knew.contains(name) { return true }
        guard let key = SettingKey.named(name), key.isFamily else { return false }
        return knew.contains(key.name)
    }

    /// Whether `name` can be a setting's name inside a layer, not a layer of
    /// its own or an item list.
    static func isSettingName(_ name: some StringProtocol) -> Bool {
        !name.isEmpty && !name.hasPrefix("_") && !name.hasPrefix("tool-")
            && !name.hasPrefix("preset-") && !name.hasPrefix("appOverride-")
    }

    // MARK: - Reading the settings dictionary

    static func prefix(productID: Int, instance: String?) -> String {
        let hex = String(productID, radix: 16, uppercase: true)
        guard let instance, !instance.isEmpty else { return "device-0x\(hex)." }
        return "device-0x\(hex)#\(instance)."
    }

    static func jsonList(_ value: Any?) -> [[String: Any]] {
        guard let data = value as? Data else { return [] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
    }

    static func jsonData(_ list: [[String: Any]]) -> Data {
        (try? JSONSerialization.data(withJSONObject: list, options: [.sortedKeys])) ?? Data("[]".utf8)
    }

    static func claims(_ domain: [String: Any]) -> [String: String] {
        guard let data = domain["_instanceClaims"] as? Data else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: String] ?? [:]
    }

    /// Tablets with stored settings or a row in the known list.
    static func localTablets(_ domain: [String: Any]) -> [LocalTablet] {
        let claimMap = claims(domain)
        var result: [String: LocalTablet] = [:]
        for row in jsonList(domain["_knownTablets"]) {
            guard let pid = row["id"] as? Int else { continue }
            let instance = (row["instance"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let p = prefix(productID: pid, instance: instance)
            let model = row["modelName"] as? String ?? ""
            result[p] = LocalTablet(
                prefix: p, productID: pid, instance: instance,
                token: instance ?? claimMap[String(pid, radix: 16, uppercase: true)],
                serial: row["usbSerial"] as? String, nickname: row["nickname"] as? String ?? model, model: model)
        }
        for key in domain.keys where key.hasPrefix("device-0x") {
            guard let dot = key.firstIndex(of: ".") else { continue }
            let p = String(key[...dot])
            guard result[p] == nil, let parsed = parsePrefix(p) else { continue }
            result[p] = LocalTablet(
                prefix: p, productID: parsed.pid, instance: parsed.instance,
                token: parsed.instance ?? claimMap[String(parsed.pid, radix: 16, uppercase: true)],
                serial: nil, nickname: "", model: "", listed: false)
        }
        return result.values.sorted { $0.prefix < $1.prefix }
    }

    static func parsePrefix(_ p: String) -> (pid: Int, instance: String?)? {
        guard p.hasPrefix("device-0x"), p.hasSuffix(".") else { return nil }
        let body = p.dropFirst(9).dropLast()
        let parts = body.split(separator: "#", maxSplits: 1)
        guard let first = parts.first, let pid = Int(first, radix: 16) else { return nil }
        return (pid, parts.count > 1 ? String(parts[1]) : nil)
    }

    /// Splits what follows a layer's prefix into a pen and a setting name.
    /// Nil for item lists and deeper layers.
    static func penAndName(_ rest: Substring) -> (pen: String?, name: String)? {
        if rest.hasPrefix("tool-") {
            let body = rest.dropFirst(5)
            guard let dot = body.firstIndex(of: "."), dot != body.startIndex else { return nil }
            let name = body[body.index(after: dot)...]
            return isSettingName(name) ? (String(body[..<dot]), String(name)) : nil
        }
        return isSettingName(rest) ? (nil, String(rest)) : nil
    }

    /// A layer of one tablet: the base, a listed profile, or a listed app
    /// override of either. Lists decide what's a layer, so a bundle ID is
    /// never parsed out of a key.
    struct Container: Hashable {
        var profile: String?
        var app: String?

        func prefix(in tablet: String) -> String {
            var p = tablet
            if let profile { p += "preset-\(profile)." }
            if let app { p += "appOverride-\(app)." }
            return p
        }
    }

    static func containers(tablet p: String, domain: [String: Any]) -> [Container] {
        var result = [Container()]
        for e in jsonList(domain[p + "_appOverrides"]) {
            if let b = e["bundleID"] as? String { result.append(Container(app: b)) }
        }
        for id in jsonList(domain[p + "_presets"]).compactMap({ $0["id"] as? String }) {
            result.append(Container(profile: id))
            for e in jsonList(domain[p + "preset-\(id)._appOverrides"]) {
                if let b = e["bundleID"] as? String { result.append(Container(profile: id, app: b)) }
            }
        }
        return result
    }

    /// Stored settings of one layer, by full key: its own and its pens'.
    static func storedKeys(of c: Container, tablet p: String, domain: [String: Any])
        -> [(key: String, pen: String?, name: String)] {
        let cp = c.prefix(in: p)
        var out: [(String, String?, String)] = []
        for key in domain.keys where key.hasPrefix(cp) {
            guard let (pen, name) = penAndName(key.dropFirst(cp.count)) else { continue }
            out.append((key, pen, name))
        }
        return out
    }

    // MARK: - Export

    static func encode(_ value: Any, key: String) throws -> Any {
        if let d = value as? Data { return ["$data": d.base64EncodedString()] }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
            if n.doubleValue.isFinite { return n }
        }
        if let s = value as? String { return s }
        throw Failure.unencodable(key)
    }

    static func decode(_ value: Any) -> Any? {
        if value is NSNull { return nil }
        if let d = value as? [String: Any], let b = d["$data"] as? String {
            // Garbled data passes through as is, which `check` turns away.
            return Data(base64Encoded: b) ?? value
        }
        return value
    }

    /// Every listed layer of every tablet, empty ones included, so importing
    /// clears what was set in them later.
    static func export(domain: [String: Any], build: String, now: Date = Date()) throws -> Data {
        var tablets: [[String: Any]] = []
        let knownRows = jsonList(domain["_knownTablets"])
        for t in localTablets(domain) {
            let p = t.prefix
            func layer(_ c: Container) throws -> [String: Any] {
                var settings: [String: Any] = [:]
                var pens: [String: [String: Any]] = [:]
                for (key, pen, name) in storedKeys(of: c, tablet: p, domain: domain) where !isRetired(name) {
                    let v = try encode(domain[key]!, key: key)
                    if let pen { pens[pen, default: [:]][name] = v } else { settings[name] = v }
                }
                return ["settings": settings, "pens": pens]
            }
            func apps(profile: String?) throws -> [[String: Any]] {
                let listKey = p + (profile.map { "preset-\($0)." } ?? "") + "_appOverrides"
                return try jsonList(domain[listKey]).compactMap { e in
                    guard let b = e["bundleID"] as? String else { return nil }
                    var entry = e
                    entry.removeValue(forKey: "overriddenKeys")
                    return ["bundleID": b, "entry": entry]
                        .merging(try layer(Container(profile: profile, app: b))) { a, _ in a }
                }
            }
            var profiles: [[String: Any]] = []
            for e in jsonList(domain[p + "_presets"]) {
                guard let id = e["id"] as? String else { continue }
                var entry = e
                entry.removeValue(forKey: "overriddenKeys")
                var d: [String: Any] = ["id": id, "name": e["name"] as? String ?? "", "entry": entry,
                                        "apps": try apps(profile: id)]
                d.merge(try layer(Container(profile: id))) { a, _ in a }
                profiles.append(d)
            }
            var identity: [String: Any] = [
                "productID": "0x" + String(t.productID, radix: 16, uppercase: true),
                "model": t.model, "nickname": t.nickname,
            ]
            if let token = t.token { identity["token"] = token }
            if let serial = t.serial, !serial.isEmpty { identity["serial"] = serial }
            if let row = knownRows.first(where: {
                $0["id"] as? Int == t.productID && (($0["instance"] as? String) ?? "") == (t.instance ?? "")
            }), let vid = row["vendorID"] as? Int { identity["vendorID"] = vid }
            var d: [String: Any] = [
                "identity": identity, "apps": try apps(profile: nil), "profiles": profiles,
                "knownPens": jsonList(domain[p + "_knownTools"]),
            ]
            d.merge(try layer(Container())) { a, _ in a }
            if let active = domain[p + "_activeProfile"] as? String { d["activeProfile"] = active }
            tablets.append(d)
        }
        let envelope: [String: Any] = [
            "format": format, "version": version, "app": "MockTab", "build": build,
            "created": ISO8601DateFormatter().string(from: now),
            "knows": knownNames,
            "tablets": tablets,
        ]
        var out = ""
        try writeJSON(envelope, indent: "", into: &out)
        return Data((out + "\n").utf8)
    }

    /// JSON with each number in its shortest exact form. `JSONSerialization`
    /// writes some doubles 1 bit off (0.04999999999999993 reads back as a
    /// different value), so a file wouldn't import them exactly.
    static func writeJSON(_ value: Any, indent: String, into out: inout String) throws {
        let inner = indent + "  "
        switch value {
        case is NSNull:
            out += "null"
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { out += n.boolValue ? "true" : "false"; return }
            if CFNumberIsFloatType(n) {
                let d = n.doubleValue
                guard d.isFinite else { throw Failure.unencodable("a number") }
                out += d == d.rounded() && abs(d) < 1e15 ? String(format: "%.1f", d) : "\(d)"
            } else {
                out += n.stringValue
            }
        case let s as String:
            let data = try JSONSerialization.data(withJSONObject: [s], options: [.fragmentsAllowed])
            out += String(decoding: data, as: UTF8.self).dropFirst().dropLast()
        case let d as [String: Any]:
            if d.isEmpty { out += "{}"; return }
            out += "{\n"
            for (i, key) in d.keys.sorted().enumerated() {
                out += inner
                try writeJSON(key, indent: inner, into: &out)
                out += " : "
                try writeJSON(d[key]!, indent: inner, into: &out)
                out += i == d.count - 1 ? "\n" : ",\n"
            }
            out += indent + "}"
        case let a as [Any]:
            if a.isEmpty { out += "[]"; return }
            out += "[\n"
            for (i, v) in a.enumerated() {
                out += inner
                try writeJSON(v, indent: inner, into: &out)
                out += i == a.count - 1 ? "\n" : ",\n"
            }
            out += indent + "]"
        default:
            throw Failure.unencodable("a value")
        }
    }

    // MARK: - Reading a file

    /// A known-pen entry in the shape MockTab's pen list reads, or nil when
    /// it has no ID or name. The list reads all or nothing, so an entry that
    /// can't be read must never join it.
    static func penEntry(_ e: [String: Any]) -> [String: Any]? {
        guard let id = e["id"] as? String, !id.isEmpty else { return nil }
        let kind = e["kind"] as? String ?? (e["nickname"] as? String ?? "")
        let nickname = e["nickname"] as? String ?? kind
        guard !kind.isEmpty else { return nil }
        var out: [String: Any] = ["id": id, "kind": kind, "nickname": nickname,
                                  "isSupported": e["isSupported"] as? Bool ?? true]
        func whole(_ v: Any?, max: Int) -> Int? {
            guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  n.doubleValue == n.doubleValue.rounded(), n.doubleValue >= 0, n.doubleValue <= Double(max) else { return nil }
            return n.intValue
        }
        if let serial = whole(e["serial"], max: Int(UInt32.max)) { out["serial"] = serial }
        if let code = whole(e["toolCode"], max: Int(UInt16.max)) { out["toolCode"] = code }
        return out
    }

    /// Which reader a file needs.
    enum Shape { case current, older }

    /// Recognizes a file by how its tablets are written, not by its label:
    /// current files give each tablet an `identity`, older ones put
    /// `productID` on the tablet itself. The label decides only when the
    /// tablets can't, such as in a file with none.
    static func shape(of root: [String: Any]) -> Shape? {
        let tablets = (root["tablets"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        if tablets.contains(where: { $0["identity"] is [String: Any] }) { return .current }
        if tablets.contains(where: { $0["productID"] != nil }) { return .older }
        let label = (root["format"] as? String)?.lowercased() ?? ""
        if label.hasPrefix("mocktab-") { return .current }
        if root["tablets"] is [Any], let v = ConfigurationText.number(root["version"]), v == 2 { return .older }
        return nil
    }

    /// Checks a value against the catalog's kind. A setting this build
    /// doesn't know, from a newer one, passes as any plain value. No setting
    /// comes near a billion, and code that uses one may not survive it.
    static func check(_ value: Any, name: String) throws -> Any {
        guard let v = decode(value) else { return NSNull() }
        guard isSettingName(name) else { throw Failure.wrongKind(name) }
        let number = v as? NSNumber
        let isBool = number.map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
        let ok: Bool
        switch SettingKey.named(name)?.kind {
        case .bool?: ok = isBool
        case .int?, .double?: ok = number != nil && !isBool && abs(number!.doubleValue) <= 1e9
        case .string?: ok = v is String
        case .data?: ok = v is Data
        case .array?, .dictionary?, .date?: ok = false
        case nil: ok = (number != nil && number!.doubleValue.isFinite) || v is String || v is Data
        }
        guard ok else { throw Failure.wrongKind(name) }
        return v
    }

    /// Reads one layer, skipping damaged values: they stay as they are here.
    static func readLayer(_ d: [String: Any], skipped: inout Int) -> Layer {
        var layer = Layer()
        func part(_ name: String) -> [String: Any] {
            guard let value = d[name] else { return [:] }
            if let part = value as? [String: Any] { return part }
            layer.keep.insert(name)
            skipped += 1
            return [:]
        }
        for (name, raw) in part("settings") {
            if let v = try? check(raw, name: name) { layer.settings[name] = v }
            else { layer.keep.insert(name); skipped += 1 }
        }
        for (pen, raw) in part("pens") {
            guard let values = raw as? [String: Any] else {
                layer.keep.insert("tool-\(pen)")
                skipped += 1
                continue
            }
            guard !pen.isEmpty, !pen.contains(".") else { skipped += values.count; continue }
            var out: [String: Any] = [:]
            for (name, raw) in values {
                if let v = try? check(raw, name: name) { out[name] = v }
                else { layer.keep.insert("tool-\(pen).\(name)"); skipped += 1 }
            }
            layer.pens[pen] = out
        }
        return layer
    }

    /// Carries each layer's Double-Click Distance in screen points, from a
    /// file an earlier build wrote, into pen travel beside it.
    static func carryDoubleClickDistance(in tablet: inout Tablet) {
        func carryArrangement(_ a: inout Arrangement) {
            SettingKey.carryDoubleClickDistance(in: &a.layer.settings)
            for i in a.apps.indices { SettingKey.carryDoubleClickDistance(in: &a.apps[i].layer.settings) }
        }
        carryArrangement(&tablet.base)
        for i in tablet.profiles.indices { carryArrangement(&tablet.profiles[i].arrangement) }
    }

    /// The objects in a list, skipping anything else.
    static func objects(_ list: Any?, skipped: inout Int) -> [[String: Any]] {
        guard let list else { return [] }
        guard let items = list as? [Any] else { skipped += 1; return [] }
        let objects = items.compactMap { $0 as? [String: Any] }
        skipped += items.count - objects.count
        return objects
    }

    /// A list entry without the values JSON can't hold, such as the Infinity
    /// a hand edit may leave: writing one back would crash.
    static func storable(_ entry: [String: Any], skipped: inout Int) -> [String: Any] {
        let kept = entry.filter { JSONSerialization.isValidJSONObject([$0.value]) }
        skipped += entry.count - kept.count
        return kept
    }

    static func readApps(_ list: Any?, skipped: inout Int) -> [App] {
        var apps: [App] = []
        for a in objects(list, skipped: &skipped) {
            guard let b = a["bundleID"] as? String, !b.isEmpty, !b.contains("#") else { skipped += 1; continue }
            let entry = a["entry"] as? [String: Any] ?? ["bundleID": b]
            apps.append(App(bundleID: b, entry: storable(entry, skipped: &skipped), layer: readLayer(a, skipped: &skipped)))
        }
        return apps
    }

    /// Reads a file, skipping what's damaged and counting it. Throws only
    /// when nothing in it can be imported.
    static func read(_ data: Data) throws -> File {
        guard let env = ConfigurationText.object(from: data) else {
            throw ConfigurationText.looksLikeJSON(data) ? Failure.damaged : Failure.notConfiguration
        }
        guard shape(of: env) == .current else { throw Failure.notConfiguration }
        return try read(root: env)
    }

    /// Reads a current-format file's top-level object.
    static func read(root env: [String: Any]) throws -> File {
        if let v = ConfigurationText.number(env["version"]), v > Double(version) {
            throw Failure.newer(env["build"] as? String ?? "\(Int(v))")
        }
        guard let tablets = env["tablets"] as? [Any] else { throw Failure.damaged }
        var file = File(
            created: (env["created"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) },
            build: env["build"] as? String ?? "", partial: false,
            writerKnew: Set(env["knows"] as? [String] ?? knownNames), tablets: [])
        // A writer that knew Double-Click Distance in screen points chose
        // pen travel through it.
        if file.writerKnew.contains(SettingKey.doubleClickDistance.name) {
            file.writerKnew.insert(SettingKey.doubleClickTravel.name)
        }
        for item in tablets {
            guard let t = item as? [String: Any], let id = t["identity"] as? [String: Any], let pidText = id["productID"] as? String,
                  pidText.hasPrefix("0x"), let pid = Int(pidText.dropFirst(2), radix: 16),
                  !((id["token"] as? String)?.contains(".") ?? false)
            else { file.skippedTablets += 1; continue }
            var bt = Tablet(
                productID: pid, token: id["token"] as? String, serial: id["serial"] as? String,
                model: id["model"] as? String ?? pidText, nickname: id["nickname"] as? String ?? "",
                vendorID: id["vendorID"] as? Int)
            bt.base = Arrangement(layer: readLayer(t, skipped: &file.skippedSettings),
                                  apps: readApps(t["apps"], skipped: &file.skippedSettings))
            for p in objects(t["profiles"], skipped: &file.skippedSettings) {
                guard let pid = p["id"] as? String, UUID(uuidString: pid) != nil else {
                    file.skippedSettings += 1
                    continue
                }
                bt.profiles.append(Profile(
                    id: pid, name: p["name"] as? String ?? "",
                    entry: storable(p["entry"] as? [String: Any] ?? ["id": pid], skipped: &file.skippedSettings),
                    arrangement: Arrangement(
                        layer: readLayer(p, skipped: &file.skippedSettings),
                        apps: readApps(p["apps"], skipped: &file.skippedSettings))))
            }
            bt.activeProfile = t["activeProfile"] as? String
            for entry in objects(t["knownPens"], skipped: &file.skippedSettings) {
                if let pen = penEntry(entry) { bt.knownPens.append(pen) } else { file.skippedSettings += 1 }
            }
            carryDoubleClickDistance(in: &bt)
            file.tablets.append(bt)
        }
        guard !file.tablets.isEmpty else { throw tablets.isEmpty ? Failure.noTablets : Failure.damaged }
        return file
    }

    // MARK: - Planning

    /// Matches each tablet in the file to a tablet here: by serial, then
    /// unit token, then model. A model match onto a different unit starts
    /// unchecked; its row names the tablet the settings go to. `canonical`
    /// folds a model's other product IDs, such as its Bluetooth one, into
    /// the one its settings live under, given the vendor when the file names it.
    static func plan(_ file: File, domain: [String: Any], canonical: (Int, Int?) -> Int = { pid, _ in pid }) -> [Row] {
        let locals = localTablets(domain)
        var used: Set<String> = []
        var rows: [Row] = []
        let tablets = file.tablets.map { t in
            var t = t
            t.productID = canonical(t.productID, t.vendorID)
            return t
        }
        // Every tablet that's here for certain takes its place before any
        // goes by model, or two of one model would trade settings.
        var certain: [Int: (Row.Match, LocalTablet)] = [:]
        func claim(_ kind: Row.Match, _ matches: (Tablet, LocalTablet) -> Bool) {
            for (i, t) in tablets.enumerated() where certain[i] == nil {
                guard let l = locals.first(where: { $0.productID == t.productID && !used.contains($0.prefix) && matches(t, $0) })
                else { continue }
                certain[i] = (kind, l)
                used.insert(l.prefix)
            }
        }
        claim(.serial) { t, l in
            guard let s = t.serial, !s.isEmpty else { return false }
            return l.serial?.caseInsensitiveCompare(s) == .orderedSame
        }
        claim(.token) { t, l in t.token != nil && l.token == t.token }
        for (i, t) in tablets.enumerated() {
            let same = locals.filter { $0.productID == t.productID && !used.contains($0.prefix) }
            var match = Row.Match.none
            var local: LocalTablet?
            if let known = certain[i] {
                (match, local) = (known.0, known.1)
            } else if let l = same.first(where: { $0.instance == nil }) ?? same.first {
                // Leftover settings with no listed unit aren't another tablet:
                // the file's takes their place, checked.
                (match, local) = (l.listed ? .model : .none, l)
            }
            var prefix = local?.prefix ?? prefix(productID: t.productID, instance: nil)
            var newRow: String?
            if local == nil {
                let legacyTaken = used.contains(prefix) || locals.contains { $0.prefix == prefix }
                // A unit without a token, as in a hand-made file, goes by its serial.
                if legacyTaken, let tok = t.token ?? t.serial.flatMap({ $0.isEmpty ? nil : $0 }) {
                    prefix = Self.prefix(productID: t.productID, instance: tok)
                    newRow = tok
                } else {
                    newRow = ""
                }
            }
            used.insert(prefix)
            rows.append(Row(id: i, tablet: t, prefix: prefix, local: local, match: match,
                            newRowInstance: newRow, selected: match != .model))
        }
        return rows
    }

    // MARK: - Writing

    struct Writes {
        var sets: [String: Any] = [:]
        var removes: Set<String> = []
        /// Every key this import may touch, for Undo.
        var touched: Set<String> { removes.union(sets.keys) }
    }

    /// Calibrations kept per display and orientation: the file's replace
    /// the ones here for the same display, and the ones here for any other
    /// display stay, since the file can't describe a display it never saw.
    static func mergedCalibration(file: Any?, local: Any?) -> Any? {
        func entries(_ v: Any?) -> [[String: Any]]? {
            guard let s = v as? String else { return nil }
            if s.isEmpty { return [] }
            return (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [[String: Any]]
        }
        func key(_ e: [String: Any]) -> String {
            let k = e["key"] as? [String: Any] ?? [:]
            return "\(k["orientation"] ?? "")|\(k["displayUUID"] ?? "")"
        }
        guard let here = entries(local), !here.isEmpty else { return file }
        guard let theirs = entries(file ?? "") else { return file }
        let replaced = Set(theirs.map(key))
        let merged = theirs + here.filter { !replaced.contains(key($0)) }
        guard let data = try? JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys]) else { return file }
        return String(decoding: data, as: UTF8.self)
    }

    static func writes(_ file: File, rows: [Row], domain: [String: Any], dateLabel: String) -> Writes {
        var w = Writes()
        var knownRows = jsonList(domain["_knownTablets"])
        for row in rows where row.selected {
            let t = row.tablet, p = row.prefix
            // Profiles: by ID, or by name in an older file. A name matches
            // only when one profile on each side has it; anything else
            // arrives as a new profile rather than overwrite a guess.
            var localProfiles = jsonList(domain[p + "_presets"])
            var profileIDs: [Int: String] = [:]
            func count(_ name: String, in list: [[String: Any]]) -> Int {
                list.filter { $0["name"] as? String == name }.count
            }
            for (i, prof) in t.profiles.enumerated() {
                if let id = prof.id {
                    profileIDs[i] = id.uppercased()
                } else if count(prof.name, in: localProfiles) == 1,
                          t.profiles.filter({ $0.id == nil && $0.name == prof.name }).count == 1,
                          let id = localProfiles.first(where: { $0["name"] as? String == prof.name })?["id"] as? String {
                    profileIDs[i] = id.uppercased()
                } else {
                    profileIDs[i] = UUID().uuidString
                }
            }
            func localID(_ e: [String: Any]) -> String { (e["id"] as? String ?? "").uppercased() }

            // Values, layer by layer.
            func apply(_ layer: Layer, at c: Container, skipping skip: Set<String> = []) {
                let cp = c.prefix(in: p)
                if !file.partial {
                    for (key, pen, name) in storedKeys(of: c, tablet: p, domain: domain)
                    where writer(file.writerKnew, knew: name)
                        && !layer.keeps(name, pen: pen) {
                        let wanted = pen.map { layer.pens[$0]?[name] } ?? layer.settings[name]
                        if wanted == nil || wanted is NSNull { w.removes.insert(key) }
                    }
                }
                for (name, v) in layer.settings where !skip.contains(name) {
                    var v: Any? = v is NSNull ? nil : v
                    if name == SettingKey.calibrationJSON.name, c == Container() {
                        v = mergedCalibration(file: v, local: domain[cp + name])
                    }
                    if let v { w.sets[cp + name] = v; w.removes.remove(cp + name) } else { w.removes.insert(cp + name) }
                    // The older format kept these for all of a tablet's pens,
                    // so its value goes ahead of any a pen holds here.
                    if file.partial, SettingKey.oncePerTablet.contains(where: { $0.name == name }) {
                        for (key, pen, held) in storedKeys(of: c, tablet: p, domain: domain)
                        where pen != nil && held == name { w.removes.insert(key) }
                    }
                }
                if c == Container(), w.removes.contains(cp + SettingKey.calibrationJSON.name) {
                    w.removes.remove(cp + SettingKey.calibrationJSON.name)
                }
                for (pen, values) in layer.pens {
                    for (name, v) in values {
                        let k = cp + "tool-\(pen)." + name
                        if v is NSNull { w.removes.insert(k) } else { w.sets[k] = v; w.removes.remove(k) }
                    }
                }
            }
            func applyApps(_ apps: [App], profile: String?) {
                let listKey = p + (profile.map { "preset-\($0)." } ?? "") + "_appOverrides"
                var list = jsonList(domain[listKey])
                for app in apps {
                    apply(app.layer, at: Container(profile: profile, app: app.bundleID))
                    var entry = app.entry
                    entry["bundleID"] = app.bundleID
                    var held = Set(app.layer.settings.filter { !($0.value is NSNull) }.keys)
                    let local = list.firstIndex { $0["bundleID"] as? String == app.bundleID }
                    // One entry without a name would make the whole stored list unreadable.
                    if !(entry["appName"] is String) {
                        entry["appName"] = local.flatMap { list[$0]["appName"] as? String } ?? app.bundleID
                    }
                    if let i = local {
                        if file.partial { held.formUnion(list[i]["overriddenKeys"] as? [String] ?? []) }
                        entry["overriddenKeys"] = held.sorted()
                        list[i] = entry
                    } else {
                        entry["overriddenKeys"] = held.sorted()
                        list.append(entry)
                    }
                }
                if !apps.isEmpty { w.sets[listKey] = jsonData(list) }
            }

            // Values the active profile held were exported as the tablet's
            // own by an older file; the tablet keeps its own for those.
            var leaked: Set<String> = []
            if file.partial, let i = t.activeProfileIndex, t.profiles.indices.contains(i) {
                leaked = Set(t.profiles[i].arrangement.layer.settings.keys)
            }
            apply(t.base.layer, at: Container(), skipping: leaked)
            applyApps(t.base.apps, profile: nil)

            for (i, prof) in t.profiles.enumerated() {
                let id = profileIDs[i]!
                apply(prof.arrangement.layer, at: Container(profile: id))
                applyApps(prof.arrangement.apps, profile: id)
                var entry = prof.entry
                entry["id"] = id
                var held = Set(prof.arrangement.layer.settings.filter { !($0.value is NSNull) }.keys)
                if let j = localProfiles.firstIndex(where: { localID($0) == id }) {
                    if file.partial { held.formUnion(localProfiles[j]["overriddenKeys"] as? [String] ?? []) }
                    // A name a profile only this Mac has took since stays its own.
                    let isTaken = localProfiles.contains {
                        $0["name"] as? String == prof.name && !profileIDs.values.contains(localID($0))
                    }
                    entry["name"] = isTaken ? localProfiles[j]["name"] : prof.name
                    entry["overriddenKeys"] = held.sorted()
                    localProfiles[j] = entry
                } else {
                    var name = prof.name
                    func taken(_ n: String) -> Bool { localProfiles.contains { $0["name"] as? String == n } }
                    if taken(name) { name = "\(prof.name) (\(dateLabel))" }
                    var n = 2
                    while taken(name) { name = "\(prof.name) (\(dateLabel)) (\(n))"; n += 1 }
                    entry["name"] = name
                    entry["overriddenKeys"] = held.sorted()
                    localProfiles.append(entry)
                }
            }
            if !t.profiles.isEmpty { w.sets[p + "_presets"] = jsonData(localProfiles) }

            if file.partial {
                if let i = t.activeProfileIndex, let id = profileIDs[i] {
                    w.sets[p + "_activeProfile"] = id
                }
            } else if let active = t.activeProfile {
                w.sets[p + "_activeProfile"] = active
            } else if domain[p + "_activeProfile"] != nil {
                w.removes.insert(p + "_activeProfile")
            }

            // A pen known here keeps what this Mac learned about it and takes
            // the file's nickname; a pen new here joins the list.
            if !t.knownPens.isEmpty {
                var pens = jsonList(domain[p + "_knownTools"])
                for pen in t.knownPens {
                    if let i = pens.firstIndex(where: { $0["id"] as? String == pen["id"] as? String }) {
                        pens[i]["nickname"] = pen["nickname"]
                    } else {
                        pens.append(pen)
                    }
                }
                w.sets[p + "_knownTools"] = jsonData(pens)
            }

            // The known-tablet list: a tablet that isn't here yet shows, with its name.
            let instance = row.local?.instance ?? row.newRowInstance.flatMap { $0.isEmpty ? nil : $0 }
            if let i = knownRows.firstIndex(where: {
                $0["id"] as? Int == t.productID && (($0["instance"] as? String) ?? "") == (instance ?? "")
            }) {
                if !t.nickname.isEmpty { knownRows[i]["nickname"] = t.nickname }
                if knownRows[i]["usbSerial"] == nil, let s = t.serial { knownRows[i]["usbSerial"] = s }
            } else {
                var r: [String: Any] = ["id": t.productID, "nickname": t.label, "modelName": t.model]
                if let instance { r["instance"] = instance }
                if let s = t.serial { r["usbSerial"] = s }
                if let v = t.vendorID { r["vendorID"] = v }
                knownRows.append(r)
            }
        }
        if rows.contains(where: \.selected) { w.sets["_knownTablets"] = jsonData(knownRows) }
        return w
    }

    /// The values `keys` hold now, for Undo.
    static func snapshot(_ keys: Set<String>, domain: [String: Any]) -> [String: Any] {
        domain.filter { keys.contains($0.key) }
    }
}
