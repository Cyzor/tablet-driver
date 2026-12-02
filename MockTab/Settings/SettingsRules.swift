// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Where a setting reads and writes: a tablet, the profile in use (none for
/// the tablet's own settings), and the app whose override is in effect.
struct Arrangement: Equatable, Sendable {
    var tablet: String
    var profile: UUID?
    var app: String?

    init(tablet: String, profile: UUID? = nil, app: String? = nil) {
        self.tablet = tablet
        self.profile = profile
        self.app = app
    }

    /// The profile's own prefix, or the tablet's without a profile.
    var arrangementPrefix: String {
        profile.map { Self.profilePrefix(tablet: tablet, id: $0) } ?? tablet
    }

    static func profilePrefix(tablet: String, id: UUID) -> String {
        "\(tablet)preset-\(id.uuidString)."
    }

    static func overridePrefix(in layer: String, app: String) -> String {
        "\(layer)appOverride-\(app)."
    }

    static func penPrefix(in layer: String, pen: String) -> String {
        "\(layer)tool-\(pen)."
    }

    /// The layers a setting reads, most specific first: the profile's
    /// override for the app, the tablet's override for it, the profile, then
    /// the tablet.
    var chain: [String] {
        var layers: [String] = []
        if let app {
            if profile != nil { layers.append(Self.overridePrefix(in: arrangementPrefix, app: app)) }
            layers.append(Self.overridePrefix(in: tablet, app: app))
        }
        if profile != nil { layers.append(arrangementPrefix) }
        layers.append(tablet)
        return layers
    }

    /// The most specific layer of the arrangement in use: where an edit goes.
    var writeLayer: String {
        app.map { Self.overridePrefix(in: arrangementPrefix, app: $0) } ?? arrangementPrefix
    }
}

/// The rules settings follow from layout 2 on. A stored value is the only
/// sign that a layer holds a setting. Hardware facts live on the tablet
/// alone, and only the hidden app-wide keys fall back to a bare key.
struct SettingsRules {
    let source: SettingsSource

    private func stored(_ key: String) -> Bool { source.object(forKey: key) != nil }

    /// Whether `key` lives on the tablet alone: hardware facts and app-wide keys.
    static func isTabletOnly(_ key: String) -> Bool {
        guard let group = SettingKey.named(key)?.group else { return false }
        return group == .hardware || group == .appWide
    }

    /// The prefix of the layer `key` reads from, or nil when none stores it.
    /// "" means the bare key.
    func layer(for key: String, in arrangement: Arrangement) -> String? {
        switch SettingKey.named(key)?.group {
        case .hardware?:
            return stored(arrangement.tablet + key) ? arrangement.tablet : nil
        case .appWide?:
            if stored(arrangement.tablet + key) { return arrangement.tablet }
            return stored(key) ? "" : nil
        default:
            return arrangement.chain.first { stored($0 + key) }
        }
    }

    /// The layers a pen reads `key` from, most specific first. Within each
    /// layer of the chain, a serial pen's own value comes before the value
    /// for any pen.
    func penLayers(for key: String, in arrangement: Arrangement, pen: String?) -> [String] {
        guard let pen else { return arrangement.chain }
        return arrangement.chain.flatMap { [Arrangement.penPrefix(in: $0, pen: pen), $0] }
    }

    /// The first stored data for `key` among `layers`.
    func data(for key: String, in layers: [String]) -> Data? {
        layers.lazy.compactMap { self.source.object(forKey: $0 + key) as? Data }.first
    }

    /// The layer ring modes read from; the tablet when none stores them.
    func ringSlotsLayer(in arrangement: Arrangement) -> String {
        layer(for: SettingKey.touchRingSlotsJSON.name, in: arrangement) ?? arrangement.tablet
    }

    /// The layer per-control ring modes read from, and whether to start every
    /// control from the shared modes there instead. With `seedsFromShared`,
    /// the first layer storing shared modes serves when none stores
    /// per-control modes.
    func rotariesLayer(in arrangement: Arrangement, seedsFromShared: Bool) -> (prefix: String, seeds: Bool) {
        if let prefix = layer(for: SettingKey.rotariesJSON.name, in: arrangement) { return (prefix, false) }
        let shared = layer(for: SettingKey.touchRingSlotsJSON.name, in: arrangement)
        return (shared ?? arrangement.tablet, seedsFromShared && shared != nil)
    }

    /// Where an edit of `key` goes: the tablet for facts and app-wide keys;
    /// otherwise the most specific layer of the arrangement, inside the pen's
    /// own layer for a serial pen's pen settings.
    func writeLayer(for key: String, in arrangement: Arrangement, pen: String? = nil) -> String {
        if Self.isTabletOnly(key) { return arrangement.tablet }
        let layer = arrangement.writeLayer
        guard let pen, SettingKey.named(key)?.group == .pen else { return layer }
        return Arrangement.penPrefix(in: layer, pen: pen)
    }
}
