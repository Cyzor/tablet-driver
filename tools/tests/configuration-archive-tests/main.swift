// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

// Checks ConfigurationArchive: a configuration file exported, then imported
// after the settings change, brings back every setting it holds, and a
// second import changes nothing. Also checks matching, unknown, and damaged
// values, calibration per display, product ID folding, and files from older
// builds. Exported domains passed as arguments get the same round trips.

import Foundation

typealias A = ConfigurationArchive

func apply(_ w: A.Writes, to d: inout [String: Any]) {
    for k in w.removes { d.removeValue(forKey: k) }
    for (k, v) in w.sets { d[k] = v }
}

func same(_ a: Any?, _ b: Any?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (x?, y?): return (x as AnyObject).isEqual(y)
    default: return false
    }
}

func names(_ group: SettingGroup) -> [String] {
    SettingKey.all.filter { $0.group == group && !$0.retired && !$0.isFamily }.map(\.name).sorted()
}
let tabletNames = names(.tablet), penNames = names(.pen), factNames = names(.hardware)
let calibration = SettingKey.calibrationJSON.name

/// Keys an import should bring back exactly: known and unknown settings in
/// listed layers. Calibration merges rather than replaces, so it's checked
/// on its own.
func restorable(_ d: [String: Any]) -> [String: Any] {
    var out: [String: Any] = [:]
    for t in A.localTablets(d) {
        for c in A.containers(tablet: t.prefix, domain: d) {
            for (key, _, name) in A.storedKeys(of: c, tablet: t.prefix, domain: d)
            where !A.isRetired(name) && name != calibration { out[key] = d[key] }
        }
    }
    return out
}

func importAll(_ file: A.File, into d: inout [String: Any], dateLabel: String = "Dec 2",
               canonical: (Int, Int?) -> Int = { pid, _ in pid }) {
    let rows = A.plan(file, domain: d, canonical: canonical).map { r -> A.Row in
        var r = r
        r.selected = true
        return r
    }
    apply(A.writes(file, rows: rows, domain: d, dateLabel: dateLabel), to: &d)
}

func roundTrip(_ name: String, original: [String: Any], change: (inout [String: Any]) -> Void,
               then: ([String: Any]) -> Void = { _ in }) {
    do {
        let file = try A.read(A.export(domain: original, build: "harness"))
        var d = original
        change(&d)
        importAll(file, into: &d)
        let want = restorable(original), got = restorable(d)
        let wrong = want.keys.filter { !same(want[$0], got[$0]) }.sorted()
        expect(wrong.isEmpty, "\(name): \(wrong.count) of \(want.count) values differ: \(wrong.prefix(3))")
        var d2 = d
        importAll(file, into: &d2)
        let drift = Set(d.keys).union(d2.keys).filter { !same(d[$0], d2[$0]) }.sorted()
        expect(drift.isEmpty, "\(name): a second import changes \(drift.prefix(3))")
        then(d)
    } catch {
        expect(false, "\(name): \(error)")
    }
}

/// Every stored setting changed, removed, or joined by new ones.
func roundTrips(_ label: String, _ original: [String: Any]) {
    roundTrip("\(label), unchanged", original: original) { _ in }
    roundTrip("\(label), every value changed", original: original) { d in
        for (k, v) in restorable(d) {
            if let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { d[k] = !n.boolValue }
            else if let n = v as? NSNumber { d[k] = n.doubleValue + 1 }
            else if v is String { d[k] = "changed" }
            else if v is Data { d[k] = Data("[]".utf8) }
        }
    }
    roundTrip("\(label), every value removed", original: original) { d in
        for k in restorable(d).keys { d.removeValue(forKey: k) }
    }
    var addedProfile = ""
    roundTrip("\(label), values added after", original: original, change: { d in
        for t in A.localTablets(d) {
            for c in A.containers(tablet: t.prefix, domain: d) {
                let cp = c.prefix(in: t.prefix)
                for name in tabletNames + penNames where d[cp + name] == nil { d[cp + name] = 0.5 }
                d[cp + "tool-0xADDED.pressureThreshold"] = 3.0
            }
        }
        guard let t = A.localTablets(d).first else { return }
        addedProfile = UUID().uuidString
        var list = A.jsonList(d[t.prefix + "_presets"])
        list.append(["id": addedProfile, "name": "Added later", "overriddenKeys": ["smoothingStrength"]])
        d[t.prefix + "_presets"] = A.jsonData(list)
        d[t.prefix + "preset-\(addedProfile).smoothingStrength"] = 0.25
    }, then: { d in
        guard let t = A.localTablets(d).first else { return }
        expect(same(d[t.prefix + "preset-\(addedProfile).smoothingStrength"], 0.25),
               "\(label): a profile added later keeps its values")
        expect(A.jsonList(d[t.prefix + "_presets"]).contains { $0["id"] as? String == addedProfile },
               "\(label): a profile added later stays listed")
    })
}

// MARK: - A small tablet

func tabletDomainWithAccent() -> [String: Any] {
    var d = tabletDomain()
    d["_knownTablets"] = A.jsonData([["id": 0xFA, "nickname": "Café 22HD", "modelName": "Cintiq 22HD", "usbSerial": "RIG00001"]])
    return d
}

let kid = "11111111-2222-3333-4444-555555555555"
let kidPrefix = "device-0xFA.preset-\(kid)."
let twinID = "22222222-2222-3333-4444-555555555555"

func tabletDomain() -> [String: Any] {
    let p = "device-0xFA."
    return [
        "_knownTablets": A.jsonData([["id": 0xFA, "nickname": "Desk 22HD", "modelName": "Cintiq 22HD", "usbSerial": "RIG00001"]]),
        "_instanceClaims": try! JSONSerialization.data(withJSONObject: ["FA": "RIG00001"]),
        p + "tool-0xB523D239.pressureCurve": Data("{\"p1\":[0,0.9]}".utf8),
        p + "tool-0xB523D239.smoothingStrength": 0.6,
        p + "_presets": A.jsonData([["id": kid, "name": "Kid", "overriddenKeys": []]]),
        p + "_appOverrides": A.jsonData([["bundleID": "com.apple.TextEdit", "appName": "TextEdit", "overriddenKeys": []]]),
        p + "_knownTools": A.jsonData([["id": "0xB523D239", "kind": "pen", "nickname": "Grip Pen"]]),
    ]
}

roundTrips("small tablet", tabletDomain())

roundTrip("empty profile and app override", original: tabletDomain(), change: { d in
    d[kidPrefix + "tool-0xB523D239.pressureCurve"] = Data("{\"p1\":[0.5,0.5]}".utf8)
    d[kidPrefix + "smoothingStrength"] = 0.9
    d["device-0xFA.appOverride-com.apple.TextEdit.penButton2Binding"] = "rightClick"
}, then: { d in
    expect(d[kidPrefix + "tool-0xB523D239.pressureCurve"] == nil && d[kidPrefix + "smoothingStrength"] == nil,
           "empty profile: pen feel set after the export is cleared")
    expect(d["device-0xFA.appOverride-com.apple.TextEdit.penButton2Binding"] == nil,
           "empty app override: a value set after the export is cleared")
})

do {
    let data = try A.export(domain: tabletDomain(), build: "harness")
    let env = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    expectEqual(env["format"] as? String, "mocktab-configuration", "format name")
    expectEqual(env["version"] as? Int, 3, "format version")
    expect(ConfigurationText.object(from: data).flatMap(A.shape) == .current, "an export reads as the current format")
} catch { expect(false, "envelope: \(error)") }

// MARK: - Unknown settings and older writers

do {
    var orig = tabletDomain()
    orig["device-0xFA.futureSetting"] = "from a newer build"
    let file = try A.read(A.export(domain: orig, build: "harness"))
    var d = orig
    d.removeValue(forKey: "device-0xFA.futureSetting")
    d["device-0xFA.otherFutureSetting"] = 7
    apply(A.writes(file, rows: A.plan(file, domain: d), domain: d, dateLabel: "x"), to: &d)
    expect(same(d["device-0xFA.futureSetting"], "from a newer build"), "an unknown setting in the file comes back")
    expect(same(d["device-0xFA.otherFutureSetting"], 7), "an unknown setting here and not in the file stays")

    var older = file
    older.writerKnew.remove("dragThreshold")
    var d2 = orig
    d2["device-0xFA.dragThreshold"] = 12
    d2["device-0xFA.tipUpAssistDelay"] = 30
    apply(A.writes(older, rows: A.plan(older, domain: d2), domain: d2, dateLabel: "x"), to: &d2)
    expect(same(d2["device-0xFA.dragThreshold"], 12), "a setting the writer didn't know stays")
    expect(d2["device-0xFA.tipUpAssistDelay"] == nil, "a setting the writer knew and left out is cleared")
} catch { expect(false, "unknown settings: \(error)") }

// MARK: - Double-Click Distance in pen travel

do {
    let old = SettingKey.doubleClickDistance.name, new = SettingKey.doubleClickTravel.name
    let tablet = "device-0xFA.", textEdit = "device-0xFA.appOverride-com.apple.TextEdit."

    // An earlier build's file: the distance in screen points, and no travel.
    var source = tabletDomain()
    source[tablet + new] = 20.0
    source[kidPrefix + new] = 5.0
    var env = try JSONSerialization.jsonObject(with: A.export(domain: source, build: "0.6.2")) as! [String: Any]
    env["knows"] = (env["knows"] as! [String]).filter { $0 != new } + [old]
    func renamed(_ d: [String: Any]) -> [String: Any] {
        var d = d, settings = d["settings"] as? [String: Any] ?? [:]
        if let v = settings.removeValue(forKey: new) { settings[old] = v }
        d["settings"] = settings
        return d
    }
    var t = renamed((env["tablets"] as! [[String: Any]])[0])
    t["profiles"] = (t["profiles"] as! [[String: Any]]).map(renamed)
    env["tablets"] = [t]
    let file = try A.read(JSONSerialization.data(withJSONObject: env))
    expect(file.writerKnew.contains(new), "earlier file: a writer that knew the distance knew travel")
    expectEqual(file.tablets[0].base.layer.settings[new] as? Double, 9, "earlier file: 20 pt reads as Max")
    expectEqual(file.tablets[0].profiles[0].arrangement.layer.settings[new] as? Double, 2, "earlier file: 5 pt reads as Low")

    var d = tabletDomain()
    d[kidPrefix + new] = 6.0
    d[textEdit + new] = 4.0
    importAll(file, into: &d)
    expectEqual(d[tablet + new] as? Double, 9, "earlier file: the tablet's travel")
    expectEqual(d[kidPrefix + new] as? Double, 2, "earlier file: the profile's travel replaces this Mac's")
    expect(d[textEdit + new] == nil, "earlier file: travel in a layer the file leaves without a distance is cleared")
    expectEqual(d[tablet + old] as? Double, 20, "earlier file: the distance stays for earlier builds")
    let held = A.jsonList(d[tablet + "_presets"]).first?["overriddenKeys"] as? [String] ?? []
    expect(held.contains(new), "earlier file: the profile lists the travel it holds")

    // This build's file: travel only, so an earlier build keeps its own distance.
    var both = tabletDomain()
    both[tablet + new] = 2.0
    both[tablet + old] = 7.0
    let ours = try JSONSerialization.jsonObject(with: A.export(domain: both, build: "harness")) as! [String: Any]
    let settings = (ours["tablets"] as! [[String: Any]])[0]["settings"] as? [String: Any] ?? [:]
    expect(settings[old] == nil && same(settings[new], 2.0), "export: travel without the distance")
    expect(!(ours["knows"] as! [String]).contains(old), "export: knows leaves the distance out")
    var here = tabletDomain()
    here[kidPrefix + old] = 15.0
    importAll(try A.read(A.export(domain: both, build: "harness")), into: &here)
    expectEqual(here[kidPrefix + old] as? Double, 15, "this build's file: a distance stored here stays")
} catch { expect(false, "double-click travel: \(error)") }

// MARK: - Matching and names

do {
    let file = try A.read(A.export(domain: tabletDomain(), build: "harness"))
    var empty: [String: Any] = [:]
    let rows = A.plan(file, domain: empty)
    expect(rows.count == 1 && rows[0].match == .none && rows[0].selected && rows[0].prefix == "device-0xFA.",
           "another Mac: the tablet waits under its model's prefix, checked")
    apply(A.writes(file, rows: rows, domain: empty, dateLabel: "x"), to: &empty)
    let known = A.jsonList(empty["_knownTablets"])
    expect(known.count == 1 && known[0]["nickname"] as? String == "Desk 22HD" && known[0]["usbSerial"] as? String == "RIG00001",
           "another Mac: a known-tablet row with nickname and serial")
    expect(same(empty["device-0xFA.tool-0xB523D239.smoothingStrength"], 0.6), "another Mac: pen values stored")

    var other = tabletDomain()
    other["_knownTablets"] = A.jsonData([["id": 0xFA, "nickname": "Other 22HD", "modelName": "Cintiq 22HD", "usbSerial": "OTHER01"]])
    other["_instanceClaims"] = try JSONSerialization.data(withJSONObject: ["FA": "OTHER01"])
    let r2 = A.plan(file, domain: other)
    expect(r2[0].match == .model && !r2[0].selected && r2[0].local?.nickname == "Other 22HD",
           "another unit: model match names the tablet here, unchecked")

    var leftover = tabletDomain()
    leftover.removeValue(forKey: "_knownTablets")
    leftover.removeValue(forKey: "_instanceClaims")
    let r4 = A.plan(file, domain: leftover)
    expect(r4[0].match == .none && r4[0].selected && r4[0].prefix == "device-0xFA.",
           "leftover settings with no listed tablet: the file's tablet takes their place, checked")
    apply(A.writes(file, rows: r4, domain: leftover, dateLabel: "x"), to: &leftover)
    expect(A.jsonList(leftover["_knownTablets"]).first?["nickname"] as? String == "Desk 22HD",
           "leftover settings: the tablet is listed with its nickname")

    let r3 = A.plan(file, domain: tabletDomain())
    expect(r3[0].match == .serial && r3[0].selected, "same unit: serial match, checked")

    var clash = tabletDomain()
    clash["device-0xFA._presets"] = A.jsonData([["id": UUID().uuidString, "name": "Kid", "overriddenKeys": []]])
    apply(A.writes(file, rows: A.plan(file, domain: clash), domain: clash, dateLabel: "Dec 2"), to: &clash)
    let profileNames = A.jsonList(clash["device-0xFA._presets"]).compactMap { $0["name"] as? String }.sorted()
    expectEqual(profileNames, ["Kid", "Kid (Dec 2)"], "a recreated profile of the same name: the file's copy gets the date")

    // The file's Kid, imported under a dated name, keeps it the second time.
    apply(A.writes(file, rows: A.plan(file, domain: clash), domain: clash, dateLabel: "Dec 3"), to: &clash)
    expectEqual(A.jsonList(clash["device-0xFA._presets"]).compactMap { $0["name"] as? String }.sorted(),
                ["Kid", "Kid (Dec 2)"], "importing again leaves both names alone")
} catch { expect(false, "matching: \(error)") }

do {
    // Two tablets of one model in the file, one of them known here.
    let env: [String: Any] = ["format": "mocktab-configuration", "version": 3, "tablets": ["Travel", "Desk"].map {
        ["identity": ["productID": "0xFA", "model": "Cintiq 22HD", "nickname": $0, "serial": "S-" + $0],
         "settings": ["dragThreshold": $0 == "Desk" ? 1 : 2]]
    }]
    let file = try A.read(JSONSerialization.data(withJSONObject: env))
    let d: [String: Any] = [
        "_knownTablets": A.jsonData([["id": 0xFA, "nickname": "Desk", "modelName": "Cintiq 22HD", "usbSerial": "S-Desk"]]),
        "device-0xFA.dragThreshold": 9,
    ]
    let rows = A.plan(file, domain: d)
    let desk = rows.first { $0.tablet.nickname == "Desk" }, travel = rows.first { $0.tablet.nickname == "Travel" }
    expect(desk?.match == .serial && desk?.prefix == "device-0xFA." && desk?.selected == true,
           "the tablet that's here matches itself, though listed second")
    expect(travel?.match == A.Row.Match.none && travel?.prefix != desk?.prefix, "the other one is new")
} catch { expect(false, "two of one model: \(error)") }

// MARK: - Many tablets

do {
    // Four units of one model, no tokens: each gets its own place.
    var tablets: [[String: Any]] = []
    for i in 0..<4 {
        tablets.append(["identity": ["productID": "0xFA", "model": "Cintiq 22HD", "nickname": "Unit \(i)", "serial": "U\(i)"],
                        "settings": ["dragThreshold": i]])
    }
    let env: [String: Any] = ["format": "mocktab-configuration", "version": 3, "tablets": tablets]
    let file = try A.read(JSONSerialization.data(withJSONObject: env))
    var d: [String: Any] = [:]
    let rows = A.plan(file, domain: d)
    expectEqual(Set(rows.map(\.prefix)).count, 4, "four units of one model get four places")
    importAll(file, into: &d)
    expectEqual(A.localTablets(d).count, 4, "four units listed after import")
    let byName = Dictionary(uniqueKeysWithValues: A.localTablets(d).map { ($0.nickname, ($0.prefix, d[$0.prefix + "dragThreshold"] as? Int)) })
    expectEqual(byName.mapValues { $0.1 ?? -1 }, ["Unit 0": 0, "Unit 1": 1, "Unit 2": 2, "Unit 3": 3], "each unit keeps its own settings")
} catch { expect(false, "many tablets: \(error)") }

// MARK: - Known pens

do {
    // A pen known here keeps what this Mac learned and takes the file's
    // nickname; a new pen joins; an entry the pen list can't read stays out.
    var env = try JSONSerialization.jsonObject(with: A.export(domain: tabletDomain(), build: "h")) as! [String: Any]
    var tablets = env["tablets"] as! [[String: Any]]
    tablets[0]["knownPens"] = [
        ["id": "0xB523D239", "kind": "Grip Pen", "nickname": "Studio Grip", "isSupported": true],
        ["id": "0x11111111", "kind": "Art Pen", "nickname": "Art", "isSupported": true, "serial": 286331153, "toolCode": 2052],
        ["id": "0x22222222", "nickname": "No kind given"],
        ["kind": "No ID"],
        ["id": "0x33333333", "kind": "Bad numbers", "serial": -1, "toolCode": 1e9],
    ]
    env["tablets"] = tablets
    let file = try A.read(JSONSerialization.data(withJSONObject: env))
    expectEqual(file.skippedSettings, 1, "a pen with no ID is skipped and counted")
    var d = tabletDomain()
    var local = A.jsonList(d["device-0xFA._knownTools"])
    local[0]["toolCode"] = 2050
    local[0]["serial"] = 3_038_999_097
    local[0]["isSupported"] = true
    d["device-0xFA._knownTools"] = A.jsonData(local)
    importAll(file, into: &d)
    let pens = A.jsonList(d["device-0xFA._knownTools"])
    let byID = Dictionary(uniqueKeysWithValues: pens.map { ($0["id"] as! String, $0) })
    expectEqual(pens.count, 4, "known pens: one kept, three added")
    expect(byID["0xB523D239"]?["nickname"] as? String == "Studio Grip" && byID["0xB523D239"]?["toolCode"] as? Int == 2050,
           "a pen known here takes the file's nickname and keeps its tool code")
    expect(byID["0x11111111"]?["toolCode"] as? Int == 2052, "a new pen keeps its tool code")
    expect(byID["0x22222222"]?["kind"] as? String == "No kind given", "a pen with no kind takes its name as kind")
    expect(byID["0x33333333"]?["serial"] == nil && byID["0x33333333"]?["toolCode"] == nil,
           "numbers out of range are left out rather than breaking the list")
    expect(pens.filter { $0["id"] as? String != "0xB523D239" }.allSatisfy { $0["isSupported"] is Bool },
           "every added pen carries what the pen list needs")
} catch { expect(false, "known pens: \(error)") }

// MARK: - Product IDs

do {
    // A file written over Bluetooth names the model's other product ID.
    var env = try JSONSerialization.jsonObject(with: A.export(domain: tabletDomain(), build: "h")) as! [String: Any]
    var tablets = env["tablets"] as! [[String: Any]]
    var id = tablets[0]["identity"] as! [String: Any]
    id["productID"] = "0x3F5"
    id["vendorID"] = 0x56A
    tablets[0]["identity"] = id
    env["tablets"] = tablets
    let file = try A.read(JSONSerialization.data(withJSONObject: env))
    var vendors: [Int?] = []
    let fold: (Int, Int?) -> Int = { pid, vid in vendors.append(vid); return pid == 0x3F5 ? 0xFA : pid }
    var d = tabletDomain()
    d["device-0xFA.tool-0xB523D239.smoothingStrength"] = 0.1
    let rows = A.plan(file, domain: d, canonical: fold)
    expect(rows[0].prefix == "device-0xFA." && rows[0].match == .serial, "the other product ID folds onto the model's settings")
    expectEqual(vendors, [0x56A], "folding gets the file's vendor")
    apply(A.writes(file, rows: rows, domain: d, dateLabel: "x"), to: &d)
    expect(same(d["device-0xFA.tool-0xB523D239.smoothingStrength"], 0.6), "folded import writes under the model's prefix")
    expect(!d.keys.contains { $0.hasPrefix("device-0x3F5") }, "nothing written under the other product ID")
    expectEqual(A.jsonList(d["_knownTablets"]).count, 1, "no second known-tablet row")
} catch { expect(false, "product IDs: \(error)") }

// MARK: - Calibration

func calibrationJSON(_ entries: [(String, String, Double)]) -> String {
    let list = entries.map { ["key": ["orientation": $0.0, "displayUUID": $0.1], "scale": $0.2] as [String: Any] }
    return String(decoding: try! JSONSerialization.data(withJSONObject: list, options: [.sortedKeys]), as: UTF8.self)
}
func calibrationEntries(_ v: Any?) -> [String: Double] {
    guard let s = v as? String,
          let list = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [[String: Any]] else { return [:] }
    var out: [String: Double] = [:]
    for e in list {
        let k = e["key"] as? [String: Any] ?? [:]
        out["\(k["orientation"] ?? "")|\(k["displayUUID"] ?? "")"] = e["scale"] as? Double
    }
    return out
}

do {
    let key = "device-0xFA." + calibration
    var orig = tabletDomain()
    orig[key] = calibrationJSON([("up", "DISPLAY-A", 1.0), ("left", "DISPLAY-A", 1.5)])
    let file = try A.read(A.export(domain: orig, build: "h"))

    var d = tabletDomain()
    d[key] = calibrationJSON([("up", "DISPLAY-A", 9.0), ("up", "DISPLAY-B", 2.0)])
    importAll(file, into: &d)
    expectEqual(calibrationEntries(d[key]), ["up|DISPLAY-A": 1.0, "left|DISPLAY-A": 1.5, "up|DISPLAY-B": 2.0],
                "calibration: the file's replace the same display's; another display's stay")

    var none = tabletDomain()
    importAll(file, into: &none)
    expectEqual(calibrationEntries(none[key]), ["up|DISPLAY-A": 1.0, "left|DISPLAY-A": 1.5], "calibration: arrives on a Mac with none")

    let bare = try A.read(A.export(domain: tabletDomain(), build: "h"))
    var kept = tabletDomain()
    kept[key] = calibrationJSON([("up", "DISPLAY-B", 2.0)])
    importAll(bare, into: &kept)
    expectEqual(calibrationEntries(kept[key]), ["up|DISPLAY-B": 2.0], "calibration: a file without any never clears it")
} catch { expect(false, "calibration: \(error)") }

// MARK: - Files from older builds

do {
    // An older file holds only some settings, matches profiles by name, and clears nothing.
    var t = A.Tablet(productID: 0xFA, token: nil, serial: "RIG00001", model: "Cintiq 22HD", nickname: "Desk 22HD", vendorID: nil)
    t.base.layer.settings = ["dragThreshold": 4, "smoothingStrength": 0.7]
    t.base.layer.pens["0xB523D239"] = ["smoothingStrength": 0.3]
    t.profiles = [A.Profile(id: nil, name: "Kid", entry: ["name": "Kid"],
                            arrangement: A.Arrangement(layer: A.Layer(settings: ["smoothingStrength": 0.7]))),
                  A.Profile(id: nil, name: "New", entry: ["name": "New"],
                            arrangement: A.Arrangement(layer: A.Layer(settings: ["dragThreshold": 8])))]
    t.activeProfileIndex = 0
    let file = A.File(created: nil, build: "", partial: true, writerKnew: [], tablets: [t])

    var d = tabletDomain()
    d["device-0xFA.smoothingStrength"] = 0.2
    d["device-0xFA.tipUpAssistDelay"] = 30
    d[kidPrefix + "pressureThreshold"] = 2.0
    d["device-0xFA.tool-0xB523D239.dragThreshold"] = 11
    d["device-0xFA.tool-0xB523D239.tipUpAssistDelay"] = 50
    importAll(file, into: &d)
    expect(d["device-0xFA.tool-0xB523D239.dragThreshold"] == nil, "older file: a value it kept for every pen reaches a pen with its own")
    expect(same(d["device-0xFA.tool-0xB523D239.tipUpAssistDelay"], 50), "older file: a pen's setting it doesn't hold stays")
    expect(same(d["device-0xFA.dragThreshold"], 4), "older file: its tablet setting arrives")
    expect(same(d["device-0xFA.smoothingStrength"], 0.2), "older file: a value the active profile leaked stays the tablet's")
    expect(same(d["device-0xFA.tipUpAssistDelay"], 30), "older file: a setting it doesn't hold stays")
    expect(same(d["device-0xFA.tool-0xB523D239.smoothingStrength"], 0.3), "older file: pen values arrive")
    expect(same(d[kidPrefix + "smoothingStrength"], 0.7) && same(d[kidPrefix + "pressureThreshold"], 2.0),
           "older file: a profile matched by name gets its values and keeps its own")
    let list = A.jsonList(d["device-0xFA._presets"])
    expectEqual(list.compactMap { $0["name"] as? String }.sorted(), ["Kid", "New"], "older file: one new profile added")
    let kidHeld = Set(list.first { $0["name"] as? String == "Kid" }?["overriddenKeys"] as? [String] ?? [])
    expect(kidHeld.contains("smoothingStrength"), "older file: the matched profile lists what it now holds")
    expectEqual((d["device-0xFA._activeProfile"] as? String)?.uppercased(), kid.uppercased(), "older file: active profile by name")
    expect(same(d["device-0xFA.tool-0xB523D239.pressureCurve"], Data("{\"p1\":[0,0.9]}".utf8)), "older file: other pen values stay")
}

do {
    // Shared names in an older file or here: nothing overwritten, nothing lost.
    func older(_ names: [String], active: Int?) -> A.File {
        var t = A.Tablet(productID: 0xFA, token: nil, serial: "RIG00001", model: "Cintiq 22HD", nickname: "Desk 22HD", vendorID: nil)
        t.profiles = names.enumerated().map { i, name in
            A.Profile(id: nil, name: name, entry: ["name": name],
                      arrangement: A.Arrangement(layer: A.Layer(settings: ["dragThreshold": 10 + i])))
        }
        t.activeProfileIndex = active
        return A.File(created: nil, build: "", partial: true, writerKnew: [], tablets: [t])
    }
    func names(_ d: [String: Any]) -> [String] {
        A.jsonList(d["device-0xFA._presets"]).compactMap { $0["name"] as? String }.sorted()
    }

    var d = tabletDomain()
    d[kidPrefix + "dragThreshold"] = 3
    importAll(older(["Kid", "Kid", "Kid"], active: 1), into: &d)
    expect(same(d[kidPrefix + "dragThreshold"], 3), "older file, a name twice: the profile here keeps its values")
    expectEqual(names(d), ["Kid", "Kid (Dec 2)", "Kid (Dec 2) (2)", "Kid (Dec 2) (3)"],
                "older file, a name twice: each copy arrives under its own name")
    let active = (d["device-0xFA._activeProfile"] as? String ?? "").uppercased()
    let activeEntry = A.jsonList(d["device-0xFA._presets"]).first { ($0["id"] as? String ?? "").uppercased() == active }
    expect(same(d["device-0xFA.preset-\(active).dragThreshold"], 11) && activeEntry?["name"] as? String != "Kid",
           "older file, a name twice: the active copy is the one active in the file")

    var two = tabletDomain()
    var list = A.jsonList(two["device-0xFA._presets"])
    let twin = UUID().uuidString
    list.append(["id": twin, "name": "Kid", "overriddenKeys": ["dragThreshold"]])
    two["device-0xFA._presets"] = A.jsonData(list)
    two[kidPrefix + "dragThreshold"] = 3
    two["device-0xFA.preset-\(twin).dragThreshold"] = 5
    importAll(older(["Kid"], active: nil), into: &two)
    expect(same(two[kidPrefix + "dragThreshold"], 3) && same(two["device-0xFA.preset-\(twin).dragThreshold"], 5),
           "older file, a name here twice: neither profile is overwritten")
    expectEqual(names(two), ["Kid", "Kid", "Kid (Dec 2)"], "older file, a name here twice: the file's copy arrives")
}

// MARK: - Refusals and damage

do {
    var bad = tabletDomain()
    bad["device-0xFA.smoothingStrength"] = Date()
    _ = try A.export(domain: bad, build: "harness")
    expect(false, "export refuses a value it can't write")
} catch { expect(error is A.Failure, "export refuses a value it can't write: \(error)") }

do {
    var env = try JSONSerialization.jsonObject(with: A.export(domain: tabletDomain(), build: "h")) as! [String: Any]
    var tablets = env["tablets"] as! [[String: Any]]
    var pens = tablets[0]["pens"] as! [String: [String: Any]]
    pens["0xB523D239"]!["smoothingStrength"] = "high"
    tablets[0]["pens"] = pens
    env["tablets"] = tablets
    let file = try A.read(JSONSerialization.data(withJSONObject: env))
    var d = tabletDomain()
    d["device-0xFA.tool-0xB523D239.smoothingStrength"] = 0.2
    importAll(file, into: &d)
    expect(file.skippedSettings == 1 && same(d["device-0xFA.tool-0xB523D239.smoothingStrength"], 0.2)
           && same(d["device-0xFA.tool-0xB523D239.pressureCurve"], Data("{\"p1\":[0,0.9]}".utf8)),
           "a damaged value is skipped and counted; the value here stays and the rest arrives")

    tablets.append(["identity": ["productID": "nonsense"]])
    env["tablets"] = tablets
    let f2 = try A.read(JSONSerialization.data(withJSONObject: env))
    expect(f2.skippedTablets == 1 && f2.tablets.count == 1, "a damaged tablet is skipped and counted; the other arrives")
} catch { expect(false, "damaged parts: \(error)") }

func refusal(_ data: Data, _ want: A.Failure, _ what: String) {
    do {
        _ = try A.read(data)
        expect(false, "\(what): read anyway")
    } catch let e as A.Failure {
        expectEqual(e, want, what)
    } catch {
        expect(false, "\(what): \(error)")
    }
}
let good = try! A.export(domain: tabletDomain(), build: "h")
refusal(Data("hello".utf8), .notConfiguration, "not JSON")
refusal(Data("{\"name\": \"package\"}".utf8), .notConfiguration, "JSON of another kind")
refusal(good.prefix(good.count / 2), .damaged, "cut short")
refusal(Data(String(decoding: good, as: UTF8.self).replacingOccurrences(of: "\"h\",", with: "\"h\",,").utf8), .damaged,
        "two commas in a row")
refusal(Data([0xEF, 0xBB, 0xBF]) + good.prefix(good.count / 2), .damaged, "cut short after a byte-order mark")
refusal(Data("{\"format\":\"mocktab-configuration\",\"version\":\"4\",\"build\":\"9.9\",\"tablets\":[]}".utf8),
        .newer("9.9"), "a newer format with its version as text")
refusal(Data("{\"format\":\"mocktab-configuration\",\"version\":3,\"tablets\":[]}".utf8), .noTablets, "no tablets")
refusal(Data("{\"format\":\"mocktab-configuration\",\"version\":3,\"tablets\":[{\"identity\":{}}]}".utf8), .damaged,
        "only damaged tablets")
refusal(Data("{\"format\":\"mocktab-configuration\",\"version\":4,\"build\":\"9.9\",\"tablets\":[]}".utf8), .newer("9.9"),
        "a newer format")
// A version no Int can hold reads as missing instead of crashing.
for version in ["1e300", "-1e300", "\"inf\"", "\"nan\"", "\"1e300\""] {
    refusal(Data("{\"format\":\"mocktab-configuration\",\"version\":\(version),\"tablets\":[]}".utf8), .noTablets,
            "version \(version)")
}

// MARK: - App overrides without a usable name

do {
    var file = try A.read(good)
    var skipped = 0
    file.tablets[0].base.apps = A.readApps([
        ["bundleID": "com.apple.TextEdit", "entry": ["appName": 5]],
        ["bundleID": "com.example.a", "entry": ["bundleID": "com.example.a", "later": 1]],
        ["bundleID": "com.example.b"],
        ["bundleID": "com.example.c", "entry": ["appName": "C"]],
    ], skipped: &skipped)
    var d = tabletDomain()
    apply(A.writes(file, rows: A.plan(file, domain: d), domain: d, dateLabel: "x"), to: &d)
    let list = A.jsonList(d["device-0xFA._appOverrides"])
    expectEqual(list.map { $0["appName"] as? String ?? "-" }, ["TextEdit", "com.example.a", "com.example.b", "C"],
                "an app without a name keeps the one here, or goes by its bundle ID")
    expect(list.count == 4 && same(list[1]["later"], 1), "an entry keeps what this build doesn't know")
    expectEqual(skipped, 0, "none is skipped")
} catch { expect(false, "app names: \(error)") }

// MARK: - Damaged parts

/// A current-format file for the harness tablet, with `parts` beside its identity.
func damagedFile(_ parts: String, after: String = "") -> Data {
    Data("""
        {"format": "mocktab-configuration", "version": 3, "tablets": [{
          "identity": {"productID": "0xFA", "serial": "RIG00001", "model": "Cintiq 22HD"}, \(parts)}\(after)]}
        """.utf8)
}

/// The harness tablet's settings after importing that file, and what it skipped.
func importDamaged(_ parts: String, after: String = "", into start: [String: Any] = tabletDomain()) throws
    -> (d: [String: Any], file: A.File) {
    let file = try A.read(damagedFile(parts, after: after))
    var d = start
    apply(A.writes(file, rows: A.plan(file, domain: d), domain: d, dateLabel: "x"), to: &d)
    return (d, file)
}

do {
    let p = "device-0xFA."
    let penCurve = p + "tool-0xB523D239.pressureCurve", penSmoothing = p + "tool-0xB523D239.smoothingStrength"

    // Infinity and NaN in a list entry crashed the import.
    for value in ["Infinity", "-Infinity", "NaN", "[1, NaN]"] {
        let (d, file) = try importDamaged("""
            "apps": [{"bundleID": "com.example.a", "entry": {"appName": "A", "later": \(value), "more": 1}}],
            "profiles": [{"id": "\(kid)", "name": "Kid", "entry": {"later": \(value), "more": 1}}]
            """)
        let app = A.jsonList(d[p + "_appOverrides"]).first { $0["bundleID"] as? String == "com.example.a" }
        let profile = A.jsonList(d[p + "_presets"]).first
        expect(app?["later"] == nil && same(app?["more"], 1) && app?["appName"] as? String == "A", "\(value) in an app's entry")
        expect(profile?["later"] == nil && same(profile?["more"], 1), "\(value) in a profile's entry")
        expectEqual(file.skippedSettings, 2, "\(value) is counted")
    }

    // Numbers no setting could hold.
    var start = tabletDomain()
    start[p + "tipUpAssistDelay"] = 30
    for value in ["1e300", "9223372036854775807", "-1e12"] {
        let (d, file) = try importDamaged("""
            "settings": {"tipUpAssistDelay": \(value), "displayColorMode": \(value),
                         "touchRingActiveSlotIndex": \(value), "dragThreshold": 4}
            """, into: start)
        expect(same(d[p + "tipUpAssistDelay"], 30) && d[p + "displayColorMode"] == nil
               && d[p + "touchRingActiveSlotIndex"] == nil, "\(value) is left out, and what's here stays")
        expect(same(d[p + "dragThreshold"], 4), "\(value): the rest of its layer arrives")
        expectEqual(file.skippedSettings, 3, "\(value) is counted")
    }

    // Garbled data leaves the value here alone.
    for text in ["eyJwMSI6WzAu*Sw", "eyJwM"] {
        let (d, file) = try importDamaged("""
            "settings": {}, "pens": {"0xB523D239": {"pressureCurve": {"$data": "\(text)"}, "smoothingStrength": 0.5}}
            """)
        expect(d[penCurve] != nil && same(d[penSmoothing], 0.5), "garbled data: the pen's curve here stays, the rest arrives")
        expectEqual(file.skippedSettings, 1, "garbled data is counted")
    }

    // Damaged pens leave the ones here alone.
    for (what, pens) in [("a pen that's null", #"{"0xB523D239": null, "0x802": {"smoothingStrength": 0.4}}"#),
                         ("a pen that's text", #"{"0xB523D239": "x", "0x802": {"smoothingStrength": 0.4}}"#)] {
        let (d, file) = try importDamaged("\"settings\": {}, \"pens\": \(pens)")
        expect(d[penCurve] != nil && same(d[penSmoothing], 0.6), "\(what): its settings here stay")
        expect(same(d[p + "tool-0x802.smoothingStrength"], 0.4), "\(what): the other pen arrives")
        expectEqual(file.skippedSettings, 1, "\(what) is counted")
    }
    for pens in ["null", "[]", "5"] {
        let (d, file) = try importDamaged("\"settings\": {}, \"pens\": \(pens)")
        expect(d[penCurve] != nil && same(d[penSmoothing], 0.6), "pens as \(pens): every pen here stays")
        expectEqual(file.skippedSettings, 1, "pens as \(pens) is counted")
    }
    let (kept, _) = try importDamaged("\"settings\": null, \"pens\": {}", into: start)
    expect(same(kept[p + "tipUpAssistDelay"], 30), "settings as null: the ones here stay")
    expect(kept[penCurve] == nil, "settings as null: pens the file left out are still cleared")

    // One bad item no longer takes its list with it.
    let (d, file) = try importDamaged("""
        "apps": [null, {"bundleID": "com.example.a"}], "profiles": [3, {"id": "\(twinID)", "name": "New"}],
        "knownPens": ["x", {"id": "0x802", "kind": "pen"}]
        """, after: ", null")
    expect(A.jsonList(d[p + "_appOverrides"]).contains { $0["bundleID"] as? String == "com.example.a" }, "null among apps")
    expect(A.jsonList(d[p + "_presets"]).contains { $0["name"] as? String == "New" }, "a number among profiles")
    expect(A.jsonList(d[p + "_knownTools"]).contains { $0["id"] as? String == "0x802" }, "text among pens")
    expectEqual(file.skippedSettings, 3, "each bad item is counted")
    expectEqual(file.skippedTablets, 1, "null among tablets is counted")
} catch { expect(false, "damaged parts: \(error)") }

// MARK: - What editors and sync tools do to the text

do {
    let good = try A.export(domain: tabletDomainWithAccent(), build: "h")
    let text = String(decoding: good, as: UTF8.self)
    func r(_ a: String, _ b: String) -> Data { Data(text.replacingOccurrences(of: a, with: b).utf8) }
    let variants: [(String, Data)] = [
        ("CRLF line endings", r("\n", "\r\n")),
        ("CR line endings", r("\n", "\r")),
        ("a UTF-8 byte-order mark", Data([0xEF, 0xBB, 0xBF]) + good),
        ("UTF-16 with a byte-order mark", text.data(using: .utf16)!),
        ("UTF-16 little-endian without one", text.data(using: .utf16LittleEndian)!),
        ("UTF-16 big-endian without one", text.data(using: .utf16BigEndian)!),
        ("Windows Latin-1", text.data(using: .windowsCP1252)!),
        ("zero bytes after the end", good + Data(repeating: 0, count: 8)),
        ("a stray paste after the end", Data((text + "\nhello } {").utf8)),
        ("the file twice", good + good),
        ("a comment", r("{\n", "{\n  // saved for the studio Mac\n")),
        ("a trailing comma", r("\n}", ",\n}")),
        ("TextEdit's curly quotes", Data(text.replacingOccurrences(of: "\"", with: "“").utf8)),
        ("tabs", r("  ", "\t")),
        ("version as text", r("\"version\" : 3", "\"version\" : \"3\"")),
        ("the label in capitals", r("mocktab-configuration", "MockTab-Configuration")),
        ("the prototype's label", r("mocktab-configuration", "mocktab-backup")),
        ("no label", r("\"format\" : \"mocktab-configuration\",", "")),
    ]
    for (what, data) in variants {
        do {
            let f = try A.read(data)
            let t = f.tablets.first
            expect(f.tablets.count == 1 && f.skippedSettings == 0
                   && same(t?.base.layer.pens["0xB523D239"]?["smoothingStrength"], 0.6)
                   && t?.nickname == "Café 22HD" && t?.serial == "RIG00001",
                   "\(what): reads with every value (nickname \(t?.nickname ?? "-"))")
        } catch {
            expect(false, "\(what): \(error)")
        }
    }
    // A name holding curly quotes keeps them when the file is otherwise clean.
    var quoted = tabletDomain()
    quoted["_knownTablets"] = A.jsonData([["id": 0xFA, "nickname": "“Kid” 22HD", "modelName": "Cintiq 22HD", "usbSerial": "RIG00001"]])
    expectEqual(try A.read(A.export(domain: quoted, build: "h")).tablets.first?.nickname, "“Kid” 22HD",
                "curly quotes inside a name stay")
    // Older files are recognized by their tablets.
    let older: [String: Any] = ["version": 2, "tablets": [["productID": "0xFA", "settings": [:]]]]
    expect(A.shape(of: older) == .older, "an older file is recognized by productID on its tablets")
    expect(A.shape(of: ["version": "2", "tablets": []]) == .older, "an older file with no tablets")
    expect(A.shape(of: ["name": "package", "version": 2]) == nil, "JSON of another kind isn't a configuration")
} catch { expect(false, "text variants: \(error)") }

// MARK: - Generated settings

/// SplitMix64, seeded, so a failure repeats.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
var rng = Seeded(state: 20261202)

func randomValue(_ name: String) -> Any {
    switch SettingKey.named(name)?.kind {
    case .bool?: return Bool.random(using: &rng)
    case .string?: return "s\(Int.random(in: 0...9, using: &rng))"
    case .data?: return Data("[\(Int.random(in: 0...9, using: &rng))]".utf8)
    default: return Double(Int.random(in: 0...100, using: &rng)) / 4
    }
}

func generated() -> [String: Any] {
    var d: [String: Any] = [:]
    var rows: [[String: Any]] = []
    for pid in [0xFA, 0x358].shuffled(using: &rng).prefix(Int.random(in: 1...2, using: &rng)) {
        let p = A.prefix(productID: pid, instance: nil)
        rows.append(["id": pid, "nickname": "T\(pid)", "modelName": "M\(pid)", "usbSerial": "S\(pid)"])
        let pens = (0..<Int.random(in: 0...3, using: &rng)).map { "0x\($0)AB" }
        var profiles: [[String: Any]] = []
        for _ in 0..<Int.random(in: 0...4, using: &rng) {
            profiles.append(["id": UUID().uuidString, "name": "P\(Int.random(in: 0...3, using: &rng))", "overriddenKeys": []])
        }
        d[p + "_presets"] = A.jsonData(profiles)
        let apps = ["com.a.one", "com.b.two.three", "com.c"].filter { _ in Bool.random(using: &rng) }
        d[p + "_appOverrides"] = A.jsonData(apps.map { ["bundleID": $0, "appName": $0, "overriddenKeys": []] })
        var layers = [p] + apps.map { p + "appOverride-\($0)." }
        for prof in profiles {
            let pp = p + "preset-\(prof["id"]!)."
            layers.append(pp)
            let papps = ["com.a.one", "com.d"].filter { _ in Bool.random(using: &rng) }
            d[pp + "_appOverrides"] = A.jsonData(papps.map { ["bundleID": $0, "appName": $0, "overriddenKeys": []] })
            layers += papps.map { pp + "appOverride-\($0)." }
        }
        for c in layers {
            for name in tabletNames + (c == p ? factNames : []) where Int.random(in: 0..<6, using: &rng) == 0 {
                d[c + name] = randomValue(name)
            }
            for pen in [nil] + pens.map(Optional.some) {
                for name in penNames where Int.random(in: 0..<6, using: &rng) == 0 {
                    d[c + (pen.map { "tool-\($0)." } ?? "") + name] = randomValue(name)
                }
            }
        }
    }
    d["_knownTablets"] = A.jsonData(rows)
    return d
}

for i in 0..<300 {
    let before = failures
    roundTrip("generated \(i)", original: generated()) { d in
        for k in restorable(d).keys.sorted() where Bool.random(using: &rng) {
            if Bool.random(using: &rng) { d.removeValue(forKey: k) }
            else { d[k] = randomValue(String(k.split(separator: ".").last!)) }
        }
        for t in A.localTablets(d) {
            for c in A.containers(tablet: t.prefix, domain: d) where Bool.random(using: &rng) {
                let name = tabletNames.randomElement(using: &rng)!
                d[c.prefix(in: t.prefix) + name] = randomValue(name)
            }
        }
    }
    if failures > before + 3 { break }
}

// MARK: - Exported domains

for path in CommandLine.arguments.dropFirst() {
    guard let domain = NSDictionary(contentsOfFile: path) as? [String: Any] else {
        expect(false, "couldn't read \(path)")
        continue
    }
    print("\(path): \(domain.count) keys, \(A.localTablets(domain).count) tablets")
    roundTrips((path as NSString).lastPathComponent, domain)
}

finish()
