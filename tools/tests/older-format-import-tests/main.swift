// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

// Checks the import path for files written before format 3: the reader's
// plan, its conversion into a file that holds only some settings, and what
// importing that file writes. Covers retired and damaged values, pen
// serials, the active profile by position, profile names shared with this
// Mac, and missing fields.

import Foundation

typealias A = ConfigurationArchive

func same(_ a: Any?, _ b: Any?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (x?, y?): return (x as AnyObject).isEqual(y)
    default: return false
    }
}

let older = #"""
{
  "version": 2,
  "exportedAt": "2026-03-04T05:06:07Z",
  "tablets": [
    {
      "productID": "0xFA",
      "modelName": "Cintiq 22HD",
      "nickname": "Desk 22HD",
      "usbSerial": "RIG00001",
      "settings": { "smoothing": 0.4, "doubleClickDistance": 10 },
      "profiles": [
        { "name": "Kid", "settings": { "dragThreshold": 4 } },
        { "name": "Kid", "active": true,
          "settings": { "dragThreshold": 9, "touchRingMode": "Scroll" } },
        { "name": "Paint", "active": false,
          "settings": { "pressureThreshold": 2.5, "naturalScrolling": "yes" } }
      ],
      "appOverrides": [
        { "bundleID": "com.apple.TextEdit", "app": "TextEdit",
          "settings": { "dragThreshold": 2, "waitForTip": 1 } }
      ],
      "tools": [
        { "id": "0xB523D239", "kind": "Pro Pen 2", "nickname": "Main",
          "settings": { "smoothingStrength": 0.3 } },
        { "id": "0x802", "kind": "Grip Pen" },
        { "id": "0xGGGGGGGG", "kind": "Art Pen" },
        { "id": "0x0000000A" }
      ]
    },
    {
      "productID": "0x357",
      "profiles": [ { "name": "Only" } ]
    }
  ]
}
"""#

@MainActor
func plan(_ text: String) throws -> ImportPlan {
    let root = ConfigurationText.object(from: Data(text.utf8))!
    return try LegacyConfigurationReader.parse(root: root, registry: DeviceRegistry())
}

/// What the reader and the conversion make of the file.
@MainActor
func checkConversion() throws {
    let p = try plan(older)
    expectEqual(A.shape(of: ConfigurationText.object(from: Data(older.utf8))!), .older, "shape: a format-2 file reads as older")
    let file = A.fromOlderFormat(p)
    expect(file.partial, "file: an older file holds only some settings")
    expectEqual(file.build, "", "file: no build named")
    expectEqual(file.created, ISO8601DateFormatter().date(from: "2026-03-04T05:06:07Z"), "file: export date carried")
    expectEqual(file.tablets.count, 2, "file: both tablets arrive")
    let t = file.tablets[0]
    expectEqual(t.serial, "RIG00001", "tablet: USB serial carried for matching")

    // Retired settings leave quietly; a damaged one is counted.
    expect(p.entries[0].profiles[1].values["touchRingMode"] != nil
           && p.entries[0].overrides[0].values["waitForTip"] != nil,
           "retired: the reader passes retired settings on")
    expect(t.profiles[1].arrangement.layer.settings["touchRingMode"] == nil, "retired: a profile's retired setting is skipped")
    expect(t.base.apps[0].layer.settings["waitForTip"] == nil, "retired: an app override's retired setting is skipped")
    expect(t.base.layer.settings["doubleClickDistance"] == nil, "retired: Double-Click Distance itself is skipped")
    expect(t.base.layer.settings["doubleClickTravel"] != nil, "retired: Double-Click Distance carries into pen travel")
    expect(t.profiles[2].arrangement.layer.settings["naturalScrolling"] == nil, "damaged: a value of the wrong kind is skipped")
    expect(same(t.profiles[2].arrangement.layer.settings["pressureThreshold"], 2.5), "damaged: the rest of its layer arrives")
    expectEqual(file.skippedSettings, 1, "damaged: only the damaged value is counted, not retired ones")

    // Pens: every one is listed; only a 10-character hex ID is a serial.
    func pen(_ id: String) -> [String: Any]? { t.knownPens.first { $0["id"] as? String == id } }
    expectEqual(t.knownPens.count, 4, "pens: every pen in the file is listed")
    expect(same(pen("0xB523D239")?["serial"], 0xB523D239), "pens: a serial pen's ID gives its serial")
    expect(same(pen("0xB523D239")?["nickname"], "Main"), "pens: nickname carried")
    expect(pen("0x802")?["serial"] == nil, "pens: a short ID is no serial")
    expect(same(pen("0x802")?["nickname"], "Grip Pen"), "pens: a pen without a nickname goes by its kind")
    expect(pen("0xGGGGGGGG") != nil && pen("0xGGGGGGGG")?["serial"] == nil, "pens: a 10-character ID that isn't hex is no serial")
    expect(same(pen("0x0000000A")?["serial"], 10) && same(pen("0x0000000A")?["kind"], "0x0000000A"),
           "pens: a pen without a kind goes by its ID")
    expect(same(t.base.layer.pens["0xB523D239"]?["smoothingStrength"], 0.3), "pens: a pen's values join the tablet's layer")

    expectEqual(t.base.apps.map(\.bundleID), ["com.apple.TextEdit"], "apps: the override arrives")
    expect(same(t.base.apps[0].entry["appName"], "TextEdit") && same(t.base.apps[0].layer.settings["dragThreshold"], 2),
           "apps: its name and values arrive")

    // The active profile is the one active at export, by position.
    expectEqual(t.profiles.map(\.name), ["Kid", "Kid", "Paint"], "profiles: all arrive in order, shared names too")
    expect(t.profiles.allSatisfy { $0.id == nil }, "profiles: none carries an ID")
    expectEqual(t.activeProfileIndex, 1, "profiles: the second of two with one name is the active one")

    // Missing fields: names fall back, an empty profile still arrives.
    let bare = file.tablets[1]
    expectEqual(bare.productID, 0x357, "missing fields: product ID read")
    expectEqual(bare.model, "0x357", "missing fields: model falls back to the product ID")
    expectEqual(bare.nickname, "0x357", "missing fields: nickname falls back to the model")
    expect(bare.serial == nil && bare.knownPens.isEmpty && bare.base.apps.isEmpty, "missing fields: nothing invented")
    expectEqual(bare.profiles.map(\.name), ["Only"], "missing fields: a profile without settings arrives")
    expect(bare.activeProfileIndex == nil, "missing fields: no active profile when none was")
}

/// Importing: shared names never overwrite a guess, and the active copy wins.
@MainActor
func checkImport() throws {
    let kid = "11111111-2222-3333-4444-555555555555"
    let paint = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
    let p = "device-0xFA."
    var d: [String: Any] = [
        "_knownTablets": A.jsonData([["id": 0xFA, "nickname": "Desk 22HD", "modelName": "Cintiq 22HD", "usbSerial": "RIG00001"]]),
        p + "_presets": A.jsonData([["id": kid, "name": "Kid", "overriddenKeys": ["dragThreshold"]],
                                    ["id": paint, "name": "Paint", "overriddenKeys": ["smoothingStrength"]]]),
        p + "preset-\(kid).dragThreshold": 3.0,
        p + "preset-\(paint).smoothingStrength": 0.8,
        p + "_knownTools": A.jsonData([["id": "0x802", "kind": "Grip Pen", "nickname": "Old", "toolCode": 0x802]]),
    ]
    let file = A.fromOlderFormat(try plan(older))
    let rows = A.plan(file, domain: d)
    expectEqual(rows.first?.match, .serial, "import: the tablet matches by serial")
    let w = A.writes(file, rows: rows.filter { $0.tablet.productID == 0xFA }, domain: d, dateLabel: "Dec 2")
    for k in w.removes { d.removeValue(forKey: k) }
    for (k, v) in w.sets { d[k] = v }

    let list = A.jsonList(d[p + "_presets"])
    expectEqual(list.compactMap { $0["name"] as? String }.sorted(), ["Kid", "Kid (Dec 2)", "Kid (Dec 2) (2)", "Paint"],
                "import: a name the file holds twice arrives as new profiles")
    expect(same(d[p + "preset-\(kid).dragThreshold"], 3.0), "import: the profile here with a shared name keeps its values")
    expect(same(d[p + "preset-\(paint).pressureThreshold"], 2.5) && same(d[p + "preset-\(paint).smoothingStrength"], 0.8),
           "import: a name on one profile each side matches and merges")
    let held = Set(list.first { $0["id"] as? String == paint }?["overriddenKeys"] as? [String] ?? [])
    expectEqual(held, ["pressureThreshold", "smoothingStrength"], "import: the matched profile lists both sides' settings")

    let active = (d[p + "_activeProfile"] as? String ?? "").uppercased()
    expect(active != kid.uppercased() && same(d[p + "preset-\(active).dragThreshold"], 9),
           "import: the active profile is the copy active in the file")

    let pens = A.jsonList(d[p + "_knownTools"])
    expect(same(pens.first { $0["id"] as? String == "0xB523D239" }?["serial"], 0xB523D239), "import: a new pen joins with its serial")
    let grip = pens.first { $0["id"] as? String == "0x802" }
    expect(same(grip?["nickname"], "Grip Pen") && same(grip?["toolCode"], 0x802),
           "import: a pen known here takes the file's name and keeps what it learned")
    expect(same(d[p + "appOverride-com.apple.TextEdit.dragThreshold"], 2) && d[p + "appOverride-com.apple.TextEdit.waitForTip"] == nil,
           "import: the app override writes its values and no retired one")
}

/// With a profile in use, older versions kept orientation and calibration in
/// it, and a pen's own settings came before the profile's.
@MainActor func checkProfileInUse() throws {
    let file = A.fromOlderFormat(try plan(#"""
    { "version": 2, "exportedAt": "2026-03-04T05:06:07Z", "tablets": [ {
      "productID": "0xFA", "modelName": "Cintiq 22HD", "usbSerial": "RIG00001",
      "settings": { "doubleClickDistance": 0 },
      "profiles": [
        { "name": "Work", "active": true,
          "settings": { "tabletOrientation": "Portrait", "tabletOrientationKey": 1, "calibrationJSON": "[]", "smoothingStrength": 0.1, "dragThreshold": 4 } },
        { "name": "Spare", "settings": { "tabletOrientation": "Landscape", "tabletOrientationKey": 2, "dragThreshold": 5 } } ],
      "tools": [ { "id": "0xB523D239", "kind": "Pro Pen 2", "settings": { "smoothingStrength": 0.6 } } ]
    } ] }
    """#))
    let tablet = file.tablets[0], base = tablet.base.layer.settings
    let work = tablet.profiles[0].arrangement.layer, spare = tablet.profiles[1].arrangement.layer
    expect(same(base["tabletOrientation"], 1) && base["calibrationJSON"] is String, "the profile in use sets the tablet's orientation and calibration")
    expect(work.settings["tabletOrientation"] == nil && spare.settings["tabletOrientation"] == nil, "no profile holds them")
    expect(same(work.settings["dragThreshold"], 4) && same(spare.settings["dragThreshold"], 5), "profiles keep the rest")
    expect(same(work.pens["0xB523D239"]?["smoothingStrength"], 0.6) && spare.pens.isEmpty, "the pen's own value still comes first")
    expect(base["doubleClickTravel"] != nil, "a Double-Click Distance of Off arrives: \(base)")
}

MainActor.assumeIsolated {
    do { try checkProfileInUse() } catch { expect(false, "profile in use: \(error)") }
    do { try checkConversion() } catch { expect(false, "older file: \(error)") }
    do { try checkImport() } catch { expect(false, "older import: \(error)") }
    // A version no Int can hold is refused instead of crashing.
    for version in ["1e300", "\"inf\"", "\"nan\""] {
        expect((try? plan("{\"version\":\(version),\"tablets\":[{\"productID\":\"0x357\"}]}")) == nil, "version \(version)")
    }
}

finish()
