// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A configuration file read and matched to this Mac's tablets, waiting for
/// the sheet's go-ahead. Nothing is written before then.
struct PreparedImport: Identifiable {
    let id = UUID()
    let file: ConfigurationArchive.File
    var rows: [ConfigurationArchive.Row]
    /// The file's date in the user's medium format, added to a recreated profile's name.
    let dateLabel: String
    /// When the file was saved, in the user's long format with the time,
    /// for the sheet. Nil when the file doesn't say.
    let dateText: String?
    /// Prefixes of the tablets connected now, so the result line can say
    /// when a checked one isn't.
    let connected: Set<String>

    var older: Bool { file.partial }
}

/// What importing the checked rows writes, and what Undo puts back. Free of
/// `UserDefaults`, so a harness can check it against a dictionary.
struct ImportChange {
    /// Per tablet: when it last took settings from a file, and the file's format.
    static let lastImportKey = "_lastImport"

    let writes: ConfigurationArchive.Writes
    /// The touched keys' values before the import; Undo restores these.
    let before: [String: Any]
    var keys: Set<String> { writes.touched }

    /// Nil when no row is checked.
    init?(_ prepared: PreparedImport, domain: [String: Any], now: Date) {
        let rows = prepared.rows.filter(\.selected)
        guard !rows.isEmpty else { return nil }
        var w = ConfigurationArchive.writes(prepared.file, rows: prepared.rows, domain: domain,
                                            dateLabel: prepared.dateLabel)
        // For captures; written with the import, so Undo takes it back too.
        let stamp: [String: Any] = ["date": now, "format": prepared.older ? "older" : "current"]
        for row in rows { w.sets[row.prefix + Self.lastImportKey] = stamp }
        self.init(writes: w, before: ConfigurationArchive.snapshot(w.touched, domain: domain))
    }

    init(writes: ConfigurationArchive.Writes, before: [String: Any]) {
        self.writes = writes
        self.before = before
    }

    /// Removes, then sets, so a key in both ends up set.
    func write(set: (String, Any) -> Void, remove: (String) -> Void) {
        for k in writes.removes { remove(k) }
        for (k, v) in writes.sets { set(k, v) }
    }

    /// Puts `keys` back to `target`, removing the ones it doesn't hold. Undo
    /// passes the values from before the import, and Redo the ones after.
    static func restore(_ target: [String: Any], keys: Set<String>,
                        set: (String, Any) -> Void, remove: (String) -> Void) {
        for k in keys {
            if let v = target[k] { set(k, v) } else { remove(k) }
        }
    }

    /// The sheet's line after importing.
    static func resultLine(_ prepared: PreparedImport) -> String {
        var line = prepared.older
            ? String(localized: "Imported the settings this older file holds.",
                     comment: "Result line after importing a configuration file written before format 3")
            : String(localized: "Imported.",
                     comment: "Result line after importing a configuration file")
        if prepared.rows.contains(where: { $0.selected && !prepared.connected.contains($0.prefix) }) {
            line += " " + String(localized: "A tablet that isn't connected gets its settings when it connects.",
                                 comment: "Added to the import result line when a checked tablet isn't connected")
        }
        return line
    }
}
