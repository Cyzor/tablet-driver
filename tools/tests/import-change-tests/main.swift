// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

// Checks ImportChange, the part of importing a configuration file that
// ConfigurationImport.apply writes to UserDefaults: stamps on checked tablets
// only, removes before sets, Undo back to the settings before the import,
// Redo forward again, and the result line.

import Foundation

typealias A = ConfigurationArchive

func same(_ a: Any?, _ b: Any?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (x?, y?): return (x as AnyObject).isEqual(y)
    default: return false
    }
}

func differing(_ a: [String: Any], _ b: [String: Any]) -> [String] {
    Set(a.keys).union(b.keys).filter { !same(a[$0], b[$0]) }.sorted()
}

/// A dictionary standing in for UserDefaults.
final class Store {
    var d: [String: Any]
    init(_ d: [String: Any]) { self.d = d }
    func set(_ k: String, _ v: Any) { d[k] = v }
    func remove(_ k: String) { d.removeValue(forKey: k) }
}

let fa = "device-0xFA.", fb = "device-0xFB."

/// Two tablets with a pen each.
func original() -> [String: Any] {
    [
        "_knownTablets": A.jsonData([
            ["id": 0xFA, "nickname": "Desk 22HD", "modelName": "Cintiq 22HD", "usbSerial": "RIG00001"],
            ["id": 0xFB, "nickname": "Travel", "modelName": "Cintiq 24HD", "usbSerial": "RIG00002"],
        ]),
        fa + "tool-0xB523D239.smoothingStrength": 0.6,
        fa + "tool-0xB523D239.pressureCurve": Data("{\"p1\":[0,0.9]}".utf8),
        fb + "tool-0xB523D239.smoothingStrength": 0.3,
    ]
}

func prepared(_ file: A.File, domain: [String: Any], select: Set<String>,
              connected: Set<String>) -> PreparedImport {
    let rows = A.plan(file, domain: domain, canonical: { pid, _ in pid }).map { r -> A.Row in
        var r = r
        r.selected = select.contains(r.prefix)
        return r
    }
    return PreparedImport(file: file, rows: rows, dateLabel: "Dec 2", dateText: nil, connected: connected)
}

// MARK: - Nothing checked writes nothing

do {
    let d = original()
    let file = try A.read(A.export(domain: d, build: "harness"))
    let p = prepared(file, domain: d, select: [], connected: [])
    expect(ImportChange(p, domain: d, now: Date()) == nil, "no checked row makes no change")
} catch {
    expect(false, "nothing checked: \(error)")
}

// MARK: - Import, Undo, Redo

do {
    let start = original()
    let file = try A.read(A.export(domain: start, build: "harness"))

    // Settings drift after the export: one changed, one removed, and one
    // the file's writer knew added, which the import must clear.
    var here = start
    here[fa + "tool-0xB523D239.smoothingStrength"] = 0.1
    here.removeValue(forKey: fa + "tool-0xB523D239.pressureCurve")
    here[fa + "activeAreaX"] = 0.25
    here[fb + "tool-0xB523D239.smoothingStrength"] = 0.9

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let p = prepared(file, domain: here, select: [fa], connected: [fa, fb])
    guard let change = ImportChange(p, domain: here, now: now) else {
        expect(false, "a checked row makes a change")
        throw CocoaError(.featureUnsupported)
    }

    let stamp = change.writes.sets[fa + ImportChange.lastImportKey] as? [String: Any]
    expect(same(stamp?["date"], now), "the checked tablet's stamp carries the import time")
    expectEqual(stamp?["format"] as? String, "current", "a format-3 file stamps as current")
    expect(change.writes.sets[fb + ImportChange.lastImportKey] == nil, "an unchecked tablet gets no stamp")
    expect(!change.keys.contains { $0.hasPrefix(fb) }, "an unchecked tablet's keys stay untouched")
    expect(change.writes.removes.contains(fa + "activeAreaX") && change.writes.sets[fa + "activeAreaX"] == nil,
           "a setting the file left out is only removed")
    expect(differing(change.before, A.snapshot(change.keys, domain: here)).isEmpty,
           "before holds the touched keys' values from before the import")

    let store = Store(here)
    change.write(set: store.set, remove: store.remove)
    let after = store.d
    for k in [fa + "tool-0xB523D239.smoothingStrength", fa + "tool-0xB523D239.pressureCurve"] {
        expect(same(after[k], start[k]), "import brings back \(k)")
    }
    expect(after[fa + "activeAreaX"] == nil, "import clears a setting the file left out")
    expect(same(after[fb + "tool-0xB523D239.smoothingStrength"], 0.9), "the unchecked tablet keeps its value")
    expect(!differing(after, here).isEmpty, "the import changed something")

    ImportChange.restore(change.before, keys: change.keys, set: store.set, remove: store.remove)
    expect(differing(store.d, here).isEmpty, "Undo puts back every setting: \(differing(store.d, here).prefix(3))")

    let afterSnapshot = A.snapshot(change.keys, domain: after)
    ImportChange.restore(afterSnapshot, keys: change.keys, set: store.set, remove: store.remove)
    expect(differing(store.d, after).isEmpty, "Redo matches the import: \(differing(store.d, after).prefix(3))")
} catch {
    if !(error is CocoaError) { expect(false, "import, Undo, Redo: \(error)") }
}

// MARK: - A key both removed and set ends up set

do {
    var w = A.Writes()
    w.removes = ["k", "j"]
    w.sets = ["k": 1]
    let store = Store(["k": 0, "j": 0, "other": 2])
    ImportChange(writes: w, before: [:]).write(set: store.set, remove: store.remove)
    expect(same(store.d["k"], 1), "a key removed and set ends up set")
    expect(store.d["j"] == nil, "a removed key is gone")
    expect(same(store.d["other"], 2), "an untouched key stays")
}

// MARK: - Result line

do {
    let d = original()
    var file = try A.read(A.export(domain: d, build: "harness"))
    let plain = prepared(file, domain: d, select: [fa], connected: [fa])
    expectEqual(ImportChange.resultLine(plain), "Imported.", "current file, connected tablet")

    let away = prepared(file, domain: d, select: [fa, fb], connected: [fa])
    expect(ImportChange.resultLine(away).hasSuffix("gets its settings when it connects."),
           "a checked tablet that isn't connected adds the reminder")

    let unchecked = prepared(file, domain: d, select: [fa], connected: [fa])
    expectEqual(ImportChange.resultLine(unchecked), "Imported.",
                "an unchecked tablet that isn't connected adds nothing")

    file.partial = true
    let older = prepared(file, domain: d, select: [fa], connected: [fa])
    expectEqual(ImportChange.resultLine(older), "Imported the settings this older file holds.", "older file")
    let stamp = ImportChange(older, domain: d, now: Date())?.writes.sets[fa + ImportChange.lastImportKey]
    expectEqual((stamp as? [String: Any])?["format"] as? String, "older", "an older file stamps as older")
} catch {
    expect(false, "result line: \(error)")
}

finish()
