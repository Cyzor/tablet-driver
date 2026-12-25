// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Plans an encoded tablet's changes to a settings domain, the keys to remove
// and to set, and applies them. Planning only reads; applying writes through
// UserDefaults, never the plist file.
//
// For the tablet's claimed unit (`device-0x{PID}.`), it writes the encoded
// tablet, pen, and app settings over MockTab's and clears the active profile.
// Other settings stay, including apps the import doesn't set. The app and pen
// lists keep fields this tool doesn't know.

import Foundation

struct WritePlan {
    var remove: [String] = []
    var set: [String: Any] = [:]
    var notes: [String] = []
}

enum WriteError: Error, CustomStringConvertible, Equatable {
    case unknownTablet(Int)
    case unreadableList(String)

    var description: String {
        switch self {
        case .unknownTablet(let pid):
            return String(format: "MockTab hasn't seen tablet 0x%04X yet. Connect it once with MockTab running, then quit MockTab.", pid)
        case .unreadableList(let key):
            return "\(key) holds data this tool can't read, likely from a newer MockTab. Nothing written."
        }
    }
}

enum WacomWriter {
    static func prefix(_ productID: Int) -> String {
        "device-0x\(String(productID, radix: 16, uppercase: true))."
    }

    /// `current` is the domain as it stands: `UserDefaults.persistentDomain(forName:)`.
    static func plan(_ e: EncodedTablet, current: [String: Any]) throws -> WritePlan {
        var plan = WritePlan()
        let p = prefix(e.productID)
        func removeIfPresent(_ key: String) { if current[key] != nil { plan.remove.append(key) } }

        // MockTab must already know the tablet.
        var tablets = try list(current["_knownTablets"], key: "_knownTablets")
        let units = tablets.indices.filter { tablets[$0]["id"] as? Int == e.productID }
        guard let unit = units.first(where: { (tablets[$0]["instance"] as? String ?? "").isEmpty }) else {
            throw WriteError.unknownTablet(e.productID)
        }
        if units.count > 1 { plan.notes.append("MockTab knows more than one of this model; this changes only the first.") }
        if let nickname = e.nickname, tablets[unit]["nickname"] as? String != nickname {
            tablets[unit]["nickname"] = nickname
            plan.set["_knownTablets"] = try data(tablets)
        }

        // A profile would hide the imported settings.
        removeIfPresent(p + "_activeProfile")
        for (key, value) in e.device { plan.set[p + key] = value }

        var tools = try list(current[p + "_knownTools"], key: p + "_knownTools")
        for pen in e.pens {
            let tp = "\(p)tool-\(pen.id)."
            for (key, value) in pen.values { plan.set[tp + key] = value }
            if let i = tools.firstIndex(where: { $0["id"] as? String == pen.id }) {
                if let nickname = pen.nickname { tools[i]["nickname"] = nickname }
            } else {
                // The app fills kind, tool code, and support when it loads the
                // list and when the pen first touches the tablet.
                tools.append(["id": pen.id, "nickname": pen.nickname ?? "", "kind": "",
                              "serial": Int(pen.serial), "isSupported": true])
            }
        }
        if !e.pens.isEmpty { plan.set[p + "_knownTools"] = try data(tools) }

        // Apps merge, so neither direction deletes the other side's apps. An
        // app the import sets takes its values for every setting the import
        // covers and keeps the rest; one it covers but doesn't set follows
        // All applications, as in Wacom.
        if !e.apps.isEmpty {
            let covered = Set(e.device.keys).union(e.pens.flatMap(\.values.keys)).union(e.apps.flatMap(\.values.keys))
            var overrides = try list(current[p + "_appOverrides"], key: p + "_appOverrides")
            for app in e.apps {
                let ap = "\(p)appOverride-\(app.bundleID)."
                for key in current.keys.sorted() where key.hasPrefix(ap) {
                    var setting = key.dropFirst(ap.count)
                    // A pen's own value for the app would come before the import's.
                    if setting.hasPrefix("tool-"), let dot = setting.firstIndex(of: ".") {
                        setting = setting[setting.index(after: dot)...]
                    }
                    if covered.contains(String(setting)) { plan.remove.append(key) }
                }
                for (key, value) in app.values { plan.set[ap + key] = value }
                let i = overrides.firstIndex { $0["bundleID"] as? String == app.bundleID }
                let kept = (i.flatMap { overrides[$0]["overriddenKeys"] as? [String] } ?? []).filter { !covered.contains($0) }
                let keys = Set(kept).union(app.values.keys).sorted()
                if let i {
                    overrides[i]["overriddenKeys"] = keys
                } else {
                    overrides.append(["bundleID": app.bundleID, "appName": app.appName, "overriddenKeys": keys])
                }
            }
            plan.set[p + "_appOverrides"] = try data(overrides)
        }

        // A key both removed and set is simply set.
        let setKeys = Set(plan.set.keys)
        plan.remove.removeAll { setKeys.contains($0) }
        plan.remove.sort()
        return plan
    }

    static func apply(_ plan: WritePlan, domain: String) {
        guard let ud = UserDefaults(suiteName: domain) else { return }
        for key in plan.remove { ud.removeObject(forKey: key) }
        for (key, value) in plan.set { ud.set(value, forKey: key) }
        CFPreferencesAppSynchronize(domain as CFString)
    }

    private static func list(_ value: Any?, key: String) throws -> [[String: Any]] {
        guard let value else { return [] }
        guard let d = value as? Data,
              let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]]
        else { throw WriteError.unreadableList(key) }
        return arr
    }

    private static func data(_ arr: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: arr, options: [.sortedKeys])
    }
}
