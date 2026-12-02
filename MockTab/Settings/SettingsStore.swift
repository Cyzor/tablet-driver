// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Stored settings the rules read: `UserDefaults`, or a copy of a domain.
protocol SettingsSource {
    func object(forKey defaultName: String) -> Any?
}

extension UserDefaults: SettingsSource {}

/// A domain's values as a dictionary, for reading old and new layouts side by side.
struct StoredValues: SettingsSource {
    var values: [String: Any]

    func object(forKey defaultName: String) -> Any? { values[defaultName] }
}

/// The one place that decides which stored value a setting reads and where
/// an edit goes. `UserDefaults` is thread-safe, and the store holds nothing else.
final class SettingsStore: @unchecked Sendable {
    let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    static let standard = SettingsStore(defaults: .standard)

    /// The rules from layout 2 on.
    var rules: SettingsRules { SettingsRules(source: defaults) }

    /// The rules before layout 2, which migration compares against.
    var legacy: LegacyRules { LegacyRules(source: defaults) }

    /// Writes `value` for `key` in the layer at `prefix`.
    func set(_ value: Any, forKey key: String, at prefix: String) {
        defaults.set(value, forKey: prefix + key)
    }

    /// Writes `value` for `key` in `target`, and returns `target` so the
    /// caller can record that the layer holds the key.
    @discardableResult
    func set(_ value: Any, forKey key: String, in target: SettingsWriteTarget) -> SettingsWriteTarget {
        defaults.set(value, forKey: target.prefix + key)
        return target
    }
}
