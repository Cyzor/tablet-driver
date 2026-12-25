// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension ConfigurationArchive {
    /// An older file as one that holds only some settings: what it holds,
    /// nothing cleared, profiles matched by name.
    static func fromOlderFormat(_ plan: ImportPlan) -> ConfigurationArchive.File {
        var skipped = 0
        func clean(_ values: [String: Any]) -> [String: Any] {
            var values = values
            SettingKey.carryDoubleClickDistance(in: &values)
            var out: [String: Any] = [:]
            for (k, v) in values where !ConfigurationArchive.isRetired(k) {
                if let ok = try? ConfigurationArchive.check(v, name: k) { out[k] = ok } else { skipped += 1 }
            }
            return out
        }
        var tablets: [ConfigurationArchive.Tablet] = []
        for e in plan.entries {
            var t = ConfigurationArchive.Tablet(productID: e.productID, token: nil, serial: e.usbSerial,
                                                model: e.modelName, nickname: e.nickname, vendorID: nil)
            t.base.layer.settings = clean(e.profileValues)
            for tool in e.toolSettings {
                t.base.layer.pens[tool.toolID] = clean(tool.values)
                // Older files name every known pen; a serial pen's ID is its serial.
                var entry: [String: Any] = ["id": tool.toolID, "kind": tool.kind, "nickname": tool.nickname ?? tool.kind]
                if tool.toolID.count == 10, tool.toolID.hasPrefix("0x"), let serial = UInt32(tool.toolID.dropFirst(2), radix: 16) {
                    entry["serial"] = Int(serial)
                }
                if let pen = ConfigurationArchive.penEntry(entry) { t.knownPens.append(pen) }
            }
            t.base.apps = e.overrides.map {
                ConfigurationArchive.App(bundleID: $0.bundleID, entry: ["bundleID": $0.bundleID, "appName": $0.appName],
                                         layer: ConfigurationArchive.Layer(settings: clean($0.values)))
            }
            t.profiles = e.profiles.map {
                ConfigurationArchive.Profile(
                    id: nil, name: $0.name, entry: ["name": $0.name],
                    arrangement: ConfigurationArchive.Arrangement(layer: ConfigurationArchive.Layer(settings: clean($0.values))))
            }
            t.activeProfileIndex = e.profiles.firstIndex(where: \.active)
            for i in t.profiles.indices {
                var values = t.profiles[i].arrangement.layer.settings
                // Orientation and calibration went into the profile in use;
                // now only the tablet has them.
                for key in values.keys.filter({ SettingKey.named($0)?.group == .hardware }) {
                    let value = values.removeValue(forKey: key)
                    if i == t.activeProfileIndex { t.base.layer.settings[key] = value }
                }
                t.profiles[i].arrangement.layer.settings = values
                // A pen's own value came before the profile's. It still does
                // when the profile holds it for that pen.
                for (pen, own) in t.base.layer.pens {
                    let covered = own.filter { values[$0.key] != nil && SettingKey.named($0.key)?.group == .pen }
                    if !covered.isEmpty { t.profiles[i].arrangement.layer.pens[pen] = covered }
                }
            }
            tablets.append(t)
        }
        var file = ConfigurationArchive.File(created: ISO8601DateFormatter().date(from: plan.sourceDate), build: "",
                                             partial: true, writerKnew: [], tablets: tablets)
        file.skippedSettings = skipped
        return file
    }
}
