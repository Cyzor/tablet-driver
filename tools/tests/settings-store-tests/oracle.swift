// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

// The routing rules TabletSettings and ToolSettings used before
// SettingsStore existed: the reference the store must match. Each
// body follows the original line for line; only the inputs are explicit.

import Foundation

struct OracleLayer {
    let prefix: String
    let keys: Set<String>
}

enum Oracle {
    // TabletSettings.resolveLayer(for:override:profile:)
    static func resolveLayer(_ ud: UserDefaults, key: String, device: String,
                             override: OracleLayer?, profile: OracleLayer?) -> String? {
        if let override,
            override.keys.contains(key),
            ud.object(forKey: override.prefix + key) != nil
        {
            return override.prefix
        }
        if let profile,
            profile.keys.contains(key),
            ud.object(forKey: profile.prefix + key) != nil
        {
            return profile.prefix
        }
        if ud.object(forKey: device + key) != nil {
            return device
        }
        if ud.object(forKey: key) != nil {
            return ""
        }
        return nil
    }

    // TabletSettings.touchRingSlotsLayer(override:profile:)
    static func touchRingSlotsLayer(device: String, override: OracleLayer?, profile: OracleLayer?) -> String {
        if let override, override.keys.contains("touchRingSlotsJSON") { return override.prefix }
        if let profile, profile.keys.contains("touchRingSlotsJSON") { return profile.prefix }
        return device
    }

    // TabletSettings.rotariesLayer(override:profile:)
    static func rotariesLayer(_ ud: UserDefaults, device: String, override: OracleLayer?, profile: OracleLayer?,
                              seeds: Bool) -> (prefix: String, seedsFromShared: Bool) {
        let key = "rotariesJSON", sharedKey = "touchRingSlotsJSON"
        if let override,
           override.keys.contains(key) || (seeds && override.keys.contains(sharedKey)) {
            let prefix = override.prefix
            return (prefix, ud.data(forKey: prefix + key) == nil)
        }
        if let profile,
           profile.keys.contains(key) || (seeds && profile.keys.contains(sharedKey)) {
            let prefix = profile.prefix
            return (prefix, ud.data(forKey: prefix + key) == nil)
        }
        let seed = ud.data(forKey: device + key) == nil && seeds && ud.data(forKey: device + sharedKey) != nil
        return (device, seed)
    }

    // TabletSettings.loadPressureCurve, the data it reads
    static func tabletCurveData(_ ud: UserDefaults, device: String,
                                override: OracleLayer?, profile: OracleLayer?) -> Data? {
        let data: Data?
        if let override = override, override.keys.contains("pressureCurve") {
            data =
                ud.data(forKey: override.prefix + "pressureCurve")
                ?? ud.data(forKey: device + "pressureCurve")
                ?? ud.data(forKey: "pressureCurve")
        } else if let preset = profile, preset.keys.contains("pressureCurve") {
            data =
                ud.data(forKey: preset.prefix + "pressureCurve")
                ?? ud.data(forKey: device + "pressureCurve")
                ?? ud.data(forKey: "pressureCurve")
        } else {
            data =
                ud.data(forKey: device + "pressureCurve")
                ?? ud.data(forKey: "pressureCurve")
        }
        return data
    }

    // TabletSettings.persist and the curve, ring slot, and rotary savers:
    // the prefix each writes to.
    static func tabletWritePrefix(device: String, override: OracleLayer?, profile: OracleLayer?) -> String {
        if let override {
            return override.prefix
        } else if let preset = profile {
            return preset.prefix
        } else {
            return device
        }
    }

    // ToolSettings.readPrefixes
    static func readPrefixes(_ key: String, prefix: String, fallbackPrefix: String?,
                             overridePrefix: String?, profilePrefix: String?, profileKeys: Set<String>) -> [String] {
        let isSerialPen = fallbackPrefix != nil
        var layers: [String] = []
        if let overridePrefix { layers.append(overridePrefix) }
        if isSerialPen { layers.append(prefix) }
        if let profilePrefix, profileKeys.contains(key) { layers.append(profilePrefix) }
        layers.append(fallbackPrefix ?? prefix)
        return layers
    }

    // ToolSettings.loadPressureCurve, the data it reads
    static func penCurveData(_ ud: UserDefaults, layers: [String]) -> Data? {
        layers.lazy.compactMap { ud.data(forKey: $0 + "pressureCurve") }.first
            ?? ud.data(forKey: "pressureCurve")  // legacy unprefixed key
    }

    // ToolSettings.write: the prefix it writes to, and whether it marks the
    // key in the override (1) or the profile (2).
    static func penWrite(prefix: String, fallbackPrefix: String?,
                         overridePrefix: String?, profilePrefix: String?) -> (String, Int) {
        let isSerialPen = fallbackPrefix != nil
        if let overridePrefix {
            return (overridePrefix, 1)
        } else if !isSerialPen, let profilePrefix {
            return (profilePrefix, 2)
        } else {
            return (prefix, 0)
        }
    }
}
