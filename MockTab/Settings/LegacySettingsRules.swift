// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A profile or app override as the legacy rules see it: where its values
/// live, and which keys it holds.
struct SettingsLayer: Equatable, Sendable {
    let prefix: String
    let keys: Set<String>
}

/// Where a tablet setting read under the legacy rules: the tablet,
/// and the app override and profile in effect.
struct SettingsContext: Equatable, Sendable {
    var tablet: String
    var override: SettingsLayer?
    var profile: SettingsLayer?
}

/// Where a pen setting read under the legacy rules. A serial pen
/// has its own prefix above the tablet's; the generic pen uses the tablet's.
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

/// The rules settings followed before layout 2: profiles and app overrides
/// held only the keys they listed, each reader had its own order, and any
/// setting fell back to a bare key. Migration reads the old values through
/// these.
struct LegacyRules {
    let source: SettingsSource

    private func data(_ key: String) -> Data? { source.object(forKey: key) as? Data }

    // MARK: - Tablet reads

    /// The prefix of the layer `key` reads from, or nil when no layer holds
    /// it. An override or profile counts only for keys it holds and has
    /// stored; "" means the bare key, a global `defaults write` value.
    func tabletLayer(for key: String, in context: SettingsContext) -> String? {
        if let override = context.override, override.keys.contains(key),
            source.object(forKey: override.prefix + key) != nil {
            return override.prefix
        }
        if let profile = context.profile, profile.keys.contains(key),
            source.object(forKey: profile.prefix + key) != nil {
            return profile.prefix
        }
        if source.object(forKey: context.tablet + key) != nil { return context.tablet }
        if source.object(forKey: key) != nil { return "" }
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
            return (layer.prefix, data(layer.prefix + key) == nil)
        }
        let seeds = data(context.tablet + key) == nil && seedsFromShared
            && data(context.tablet + shared) != nil
        return (context.tablet, seeds)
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
        return penLayers(for: key, in: pen).lazy.compactMap { self.data($0 + key) }.first
            ?? data(key)
    }
}
