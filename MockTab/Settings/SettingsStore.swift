// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A profile or app override as the store sees it: where its values live,
/// and which keys it holds.
struct SettingsLayer: Equatable, Sendable {
    let prefix: String
    let keys: Set<String>
}

/// Where a tablet setting reads and writes: the tablet, and the app override
/// and profile in effect.
struct SettingsContext: Equatable, Sendable {
    var tablet: String
    var override: SettingsLayer?
    var profile: SettingsLayer?
}

/// Where a pen setting reads and writes. A serial pen has its own prefix
/// above the tablet's; the generic pen uses the tablet's.
struct PenContext: Equatable, Sendable {
    /// The pen's own prefix: `device-X.tool-T.` for a serial pen, else the tablet's.
    var own: String
    /// The tablet's prefix under a serial pen; nil for the generic pen.
    var base: String?
    /// The app override's prefix, when one is in effect.
    var override: String?
    var profile: SettingsLayer?

    var isSerial: Bool { base != nil }
}

/// The layer a write lands in.
enum SettingsWriteTarget: Equatable, Sendable {
    case override(String), profile(String), base(String)

    var prefix: String {
        switch self {
        case .override(let p), .profile(let p), .base(let p): return p
        }
    }
}

/// The one place that decides which stored value a setting reads and where
/// an edit goes. Each rule here matches the code that used to decide it on
/// its own; the rules differ by reader, and later work unifies them.
/// `UserDefaults` is thread-safe, and the store holds nothing else.
final class SettingsStore: @unchecked Sendable {
    let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    static let standard = SettingsStore(defaults: .standard)

    // MARK: - Tablet reads

    /// The prefix of the layer `key` reads from, or nil when no layer holds
    /// it. An override or profile counts only for keys it holds and has
    /// stored; "" means the bare key, a global `defaults write` value.
    func tabletLayer(for key: String, in context: SettingsContext) -> String? {
        if let override = context.override, override.keys.contains(key),
            defaults.object(forKey: override.prefix + key) != nil {
            return override.prefix
        }
        if let profile = context.profile, profile.keys.contains(key),
            defaults.object(forKey: profile.prefix + key) != nil {
            return profile.prefix
        }
        if defaults.object(forKey: context.tablet + key) != nil { return context.tablet }
        if defaults.object(forKey: key) != nil { return "" }
        return nil
    }

    /// The layer ring modes read from. Unlike other keys, holding the key is
    /// enough, and the bare key never counts.
    func ringSlotsLayer(in context: SettingsContext) -> String {
        let key = SettingKey.touchRingSlotsJSON.name
        if let override = context.override, override.keys.contains(key) { return override.prefix }
        if let profile = context.profile, profile.keys.contains(key) { return profile.prefix }
        return context.tablet
    }

    /// The layer per-control ring modes read from, and whether that layer
    /// has only the shared modes to start every control from. With
    /// `seedsFromShared`, a layer that holds the shared modes counts too.
    func rotariesLayer(in context: SettingsContext, seedsFromShared: Bool) -> (prefix: String, seeds: Bool) {
        let key = SettingKey.rotariesJSON.name, shared = SettingKey.touchRingSlotsJSON.name
        for layer in [context.override, context.profile].compactMap({ $0 })
        where layer.keys.contains(key) || (seedsFromShared && layer.keys.contains(shared)) {
            return (layer.prefix, defaults.data(forKey: layer.prefix + key) == nil)
        }
        let seeds = defaults.data(forKey: context.tablet + key) == nil && seedsFromShared
            && defaults.data(forKey: context.tablet + shared) != nil
        return (context.tablet, seeds)
    }

    /// The tablet's stored pressure curve. A held override or profile comes
    /// first; missing data falls through to the tablet, then the bare key.
    func tabletCurveData(in context: SettingsContext) -> Data? {
        let key = SettingKey.pressureCurve.name
        let held = [context.override, context.profile].compactMap { $0 }.first { $0.keys.contains(key) }
        return held.flatMap { defaults.data(forKey: $0.prefix + key) }
            ?? defaults.data(forKey: context.tablet + key)
            ?? defaults.data(forKey: key)
    }

    // MARK: - Pen reads

    /// The layers `key` reads from, highest first: the override (any stored
    /// value counts), a serial pen's own prefix, the profile for keys it
    /// holds, then the tablet.
    func penLayers(for key: String, in pen: PenContext) -> [String] {
        var layers: [String] = []
        if let override = pen.override { layers.append(override) }
        if pen.isSerial { layers.append(pen.own) }
        if let profile = pen.profile, profile.keys.contains(key) { layers.append(profile.prefix) }
        layers.append(pen.base ?? pen.own)
        return layers
    }

    /// The pen's stored pressure curve: its layers, then the bare key.
    func penCurveData(in pen: PenContext) -> Data? {
        let key = SettingKey.pressureCurve.name
        return penLayers(for: key, in: pen).lazy.compactMap { self.defaults.data(forKey: $0 + key) }.first
            ?? defaults.data(forKey: key)
    }

    // MARK: - Writes

    /// Where a tablet edit goes: the override, else the profile, else the tablet.
    func tabletWriteTarget(in context: SettingsContext) -> SettingsWriteTarget {
        if let override = context.override { return .override(override.prefix) }
        if let profile = context.profile { return .profile(profile.prefix) }
        return .base(context.tablet)
    }

    /// Where a pen edit goes: the override, else the profile for the generic
    /// pen, else the pen's own prefix.
    func penWriteTarget(in pen: PenContext) -> SettingsWriteTarget {
        if let override = pen.override { return .override(override) }
        if !pen.isSerial, let profile = pen.profile { return .profile(profile.prefix) }
        return .base(pen.own)
    }

    /// Writes `value` for `key` in `target`, and returns `target` so the
    /// caller can record that the layer holds the key.
    @discardableResult
    func set(_ value: Any, forKey key: String, in target: SettingsWriteTarget) -> SettingsWriteTarget {
        defaults.set(value, forKey: target.prefix + key)
        return target
    }
}
