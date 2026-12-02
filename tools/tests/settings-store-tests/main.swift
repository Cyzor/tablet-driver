// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

// Compares SettingsStore with the routing rules it replaced (oracle.swift)
// on generated domains: random values in every layer, held lists that
// disagree with what's stored, bare keys, serial and generic pens, values
// of the wrong type, and data that doesn't decode.
//
// Usage: settings-store-tests [ROUNDS] [SEED]

import Foundation

let rounds = CommandLine.arguments.count > 1 ? Int(CommandLine.arguments[1]) ?? 400 : 400
var rng = SplitMix(seed: CommandLine.arguments.count > 2 ? UInt64(CommandLine.arguments[2]) ?? 1 : 1)

struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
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

let suiteName = "com.cyzor.mocktab.settings-store-tests"
guard let ud = UserDefaults(suiteName: suiteName) else { fatalError("no suite") }
let store = SettingsStore(defaults: ud)

let tablet = "device-0xFA."
let overridePrefix = tablet + "appOverride-com.example.Paint."
let profilePrefix = tablet + "preset-11111111-2222-3333-4444-555555555555."
let penPrefix = tablet + "tool-0xB523D239."
let layerPrefixes = ["", tablet, overridePrefix, profilePrefix, penPrefix]

let keys = SettingKey.all.filter { !$0.isFamily && !$0.retired && $0.group != .registry && $0.group != .appWide }
    .map(\.name) + ["touchOnsetDelayMs"]

func randomValue(for name: String) -> Any {
    let kind = SettingKey.named(name)?.kind ?? .string
    // Sometimes the wrong type, and sometimes data that doesn't decode.
    if rng.chance(0.1) { return rng.pick([Data("{bad".utf8), "text", 3, true, 0.5] as [Any]) }
    switch kind {
    case .bool: return rng.chance(0.5)
    case .int: return Int(rng.next() % 7) - 1
    case .double: return Double(rng.next() % 1000) / 100
    case .data: return Data("{\"v\":\(rng.next() % 9)}".utf8)
    default: return "v\(rng.next() % 9)"
    }
}

func randomKeys() -> Set<String> {
    Set(keys.filter { _ in rng.chance(0.35) })
}

func snapshot() -> [String: String] {
    var out: [String: String] = [:]
    for (k, v) in ud.persistentDomain(forName: suiteName) ?? [:] { out[k] = "\(v)" }
    return out
}

var compared = 0
for round in 0..<rounds {
    ud.removePersistentDomain(forName: suiteName)
    for prefix in layerPrefixes {
        for key in keys where rng.chance(prefix.isEmpty ? 0.08 : 0.4) {
            ud.set(randomValue(for: key), forKey: prefix + key)
        }
    }
    let override: OracleLayer? = rng.chance(0.6) ? OracleLayer(prefix: overridePrefix, keys: randomKeys()) : nil
    let profile: OracleLayer? = rng.chance(0.6) ? OracleLayer(prefix: profilePrefix, keys: randomKeys()) : nil
    let context = SettingsContext(
        tablet: tablet,
        override: override.map { SettingsLayer(prefix: $0.prefix, keys: $0.keys) },
        profile: profile.map { SettingsLayer(prefix: $0.prefix, keys: $0.keys) })

    // Tablet reads.
    for key in keys {
        let old = Oracle.resolveLayer(ud, key: key, device: tablet, override: override, profile: profile)
        expectEqual(store.legacy.tabletLayer(for: key, in: context), old, "round \(round): tablet layer for \(key)")
        compared += 1
    }
    expectEqual(store.legacy.ringSlotsLayer(in: context),
                Oracle.touchRingSlotsLayer(device: tablet, override: override, profile: profile),
                "round \(round): ring slots layer")
    for seeds in [false, true] {
        let old = Oracle.rotariesLayer(ud, device: tablet, override: override, profile: profile, seeds: seeds)
        let new = store.legacy.rotariesLayer(in: context, seedsFromShared: seeds)
        expect(new.prefix == old.prefix && new.seeds == old.seedsFromShared,
               "round \(round): rotaries layer (seeds \(seeds)) — got \(new), expected \(old)")
    }
    expectEqual(store.legacy.tabletCurveData(in: context),
                Oracle.tabletCurveData(ud, device: tablet, override: override, profile: profile),
                "round \(round): tablet curve")
    expectEqual(store.legacy.tabletWriteTarget(in: context).prefix,
                Oracle.tabletWritePrefix(device: tablet, override: override, profile: profile),
                "round \(round): tablet write")
    compared += 5

    // Pen reads and writes, for a serial pen and the generic pen.
    for serial in [false, true] {
        let own = serial ? penPrefix : tablet
        let fallback: String? = serial ? tablet : nil
        let pen = PenContext(own: own, base: fallback, override: override?.prefix,
                             profile: profile.map { SettingsLayer(prefix: $0.prefix, keys: $0.keys) })
        for key in keys {
            let old = Oracle.readPrefixes(key, prefix: own, fallbackPrefix: fallback,
                                          overridePrefix: override?.prefix, profilePrefix: profile?.prefix,
                                          profileKeys: profile?.keys ?? [])
            expectEqual(store.legacy.penLayers(for: key, in: pen), old, "round \(round): pen layers for \(key), serial \(serial)")
            compared += 1
        }
        let oldLayers = Oracle.readPrefixes("pressureCurve", prefix: own, fallbackPrefix: fallback,
                                            overridePrefix: override?.prefix, profilePrefix: profile?.prefix,
                                            profileKeys: profile?.keys ?? [])
        expectEqual(store.legacy.penCurveData(in: pen), Oracle.penCurveData(ud, layers: oldLayers),
                    "round \(round): pen curve, serial \(serial)")
        let (oldPrefix, oldMark) = Oracle.penWrite(prefix: own, fallbackPrefix: fallback,
                                                   overridePrefix: override?.prefix, profilePrefix: profile?.prefix)
        let target = store.legacy.penWriteTarget(in: pen)
        let mark: Int
        switch target {
        case .override: mark = 1
        case .profile: mark = 2
        case .base: mark = 0
        }
        expect(target.prefix == oldPrefix && mark == oldMark,
               "round \(round): pen write, serial \(serial) — got \(target), expected \(oldPrefix) mark \(oldMark)")
        compared += 2
    }

    // A write through the store changes exactly the key the old code wrote.
    let key = rng.pick(keys)
    let value = randomValue(for: key)
    let before = snapshot()
    store.set(value, forKey: key, in: store.legacy.tabletWriteTarget(in: context))
    let written = Oracle.tabletWritePrefix(device: tablet, override: override, profile: profile) + key
    var after = snapshot(), others = before
    after[written] = nil
    others[written] = nil
    expectEqual(after, others, "round \(round): other keys after writing \(key)")
    expect((ud.object(forKey: written) as? NSObject)?.isEqual(value) == true,
           "round \(round): \(written) holds \(String(describing: ud.object(forKey: written))), expected \(value)")
    compared += 1
}
ud.removePersistentDomain(forName: suiteName)

// The current rules against a hand-written table.
do {
    let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    let p = tablet + "preset-\(id.uuidString).", o = tablet + "appOverride-com.example.Paint."
    let po = p + "appOverride-com.example.Paint."
    let none = Arrangement(tablet: tablet), inProfile = Arrangement(tablet: tablet, profile: id)
    let inApp = Arrangement(tablet: tablet, app: "com.example.Paint")
    let both = Arrangement(tablet: tablet, profile: id, app: "com.example.Paint")
    expectEqual(none.chain, [tablet], "chain: tablet alone")
    expectEqual(inProfile.chain, [p, tablet], "chain: profile")
    expectEqual(inApp.chain, [o, tablet], "chain: app override")
    expectEqual(both.chain, [po, o, p, tablet], "chain: profile and app override")
    expectEqual([none, inProfile, inApp, both].map(\.writeLayer), [tablet, p, o, po], "write layers")

    let rules = SettingsRules(source: StoredValues(values: [
        tablet + "activeAreaX": 0.1, p + "activeAreaX": 0.2, o + "proportionalMapping": false,
        p + "tabletOrientation": 1, tablet + "penDeadBand": 3,
        "touchOnsetDelayMs": 50.0, p + "touchOnsetDelayMs": 20.0,
        "activeAreaY": 0.5,
        tablet + "tool-0xA.smoothingStrength": 0.3, p + "smoothingStrength": 0.4,
    ]))
    expectEqual(rules.layer(for: "activeAreaX", in: both), p, "first stored layer")
    expectEqual(rules.layer(for: "activeAreaX", in: none), tablet, "tablet without a profile")
    expectEqual(rules.layer(for: "proportionalMapping", in: both), o, "tablet's override under a profile")
    expectEqual(rules.layer(for: "proportionalMapping", in: inProfile), nil, "override unread outside its app")
    expectEqual(rules.layer(for: "tabletOrientation", in: inProfile), nil, "facts read the tablet only")
    expectEqual(rules.layer(for: "penDeadBand", in: both), tablet, "facts read the tablet")
    expectEqual(rules.layer(for: "touchOnsetDelayMs", in: inProfile), "", "app-wide keys: tablet, then bare")
    expectEqual(rules.layer(for: "activeAreaY", in: none), nil, "no bare fallback for tablet keys")
    expectEqual(rules.penLayers(for: "smoothingStrength", in: inProfile, pen: "0xA"),
                [p + "tool-0xA.", p, tablet + "tool-0xA.", tablet], "pen layers: own first within each")
    expectEqual(rules.penLayers(for: "smoothingStrength", in: inProfile, pen: nil), [p, tablet], "generic pen layers")
    expectEqual(rules.writeLayer(for: "tabletOrientation", in: both), tablet, "facts write to the tablet")
    expectEqual(rules.writeLayer(for: "touchOnsetDelayMs", in: both), tablet, "app-wide keys write to the tablet")
    expectEqual(rules.writeLayer(for: "smoothingStrength", in: both, pen: "0xA"), po + "tool-0xA.", "pen keys to the pen's layer")
    expectEqual(rules.writeLayer(for: "activeAreaX", in: both, pen: "0xA"), po, "tablet keys never under a pen")
    compared += 21
}
print("\(rounds) domains, \(compared) comparisons")
finish()
