// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import TabletKit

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

/// The app side of the configuration file: export, import with a safety
/// copy first, and one Undo step. Files written before format 3 import
/// through the same path, as files that hold only some settings.
@MainActor
enum ConfigurationImport {
    static var domain: String { Bundle.main.bundleIdentifier ?? "com.cyzor.mocktab" }
    static var settings: [String: Any] { UserDefaults.standard.persistentDomain(forName: domain) ?? [:] }

    /// Suggested file name, without extension: a drag's provider adds one
    /// from its type, and a save panel adds one from `allowedContentTypes`.
    static var suggestedFileBaseName: String { "mocktab-configuration-\(DateStamp.day())" }

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static func message(_ failure: ConfigurationArchive.Failure) -> String {
        switch failure {
        case .notConfiguration:
            return String(localized: "This isn't a MockTab configuration file. Make one with Export as JSON.",
                          comment: "Import error: the file is some other kind of file")
        case .damaged, .wrongKind:
            return String(localized: "This file is damaged, and none of it could be read.",
                          comment: "Import error: nothing in the file could be read")
        case .newer(let build):
            return String(localized: "This file is from a newer MockTab (\(build)). Update MockTab to import it.",
                          comment: "Import error: the file's format is newer than this build; the argument is the build that wrote it")
        case .noTablets:
            return String(localized: "This file holds no tablet settings.",
                          comment: "Import error: the file lists no tablets")
        case .unencodable:
            return String(localized: "Couldn't export: a setting has a value MockTab can't write to a file.",
                          comment: "Export error: a stored value has a type the file can't hold")
        }
    }

    static func export() throws -> Data {
        do {
            return try ConfigurationArchive.export(domain: settings, build: Bundle.main.versionLabel)
        } catch let e as ConfigurationArchive.Failure {
            throw Failure(errorDescription: message(e))
        }
    }

    /// Reads `data` and matches its tablets to this Mac's.
    static func prepare(_ data: Data, registry: DeviceRegistry, manager: TabletManager) throws -> PreparedImport {
        let file: ConfigurationArchive.File
        do {
            guard let root = ConfigurationText.object(from: data) else {
                throw ConfigurationText.looksLikeJSON(data)
                    ? ConfigurationArchive.Failure.damaged : .notConfiguration
            }
            if let v = ConfigurationText.number(root["version"]), v > Double(ConfigurationArchive.version) {
                throw ConfigurationArchive.Failure.newer(root["build"] as? String ?? "\(Int(v))")
            }
            switch ConfigurationArchive.shape(of: root) {
            case .current?:
                file = try ConfigurationArchive.read(root: root)
            case .older?:
                do {
                    file = fromOlderFormat(try ConfigurationImporter.parse(root: root, registry: registry))
                } catch ConfigurationImporter.ParseError.noTablets {
                    throw ConfigurationArchive.Failure.noTablets
                } catch {
                    throw ConfigurationArchive.Failure.damaged
                }
            case nil:
                throw ConfigurationArchive.Failure.notConfiguration
            }
        } catch let e as ConfigurationArchive.Failure {
            throw Failure(errorDescription: message(e))
        }
        let date = file.created ?? Date()
        let connected = Set(manager.contexts.values.filter(\.isConnected).map(\.settings.devicePrefix))
        return PreparedImport(
            file: file,
            rows: ConfigurationArchive.plan(file, domain: settings, canonical: canonicalProductID),
            dateLabel: dateFormatter(.medium).string(from: date),
            dateText: file.created.map { dateFormatter(.long, time: .short).string(from: $0) },
            connected: connected)
    }

    /// The product ID a model's settings live under, whichever connection
    /// wrote the file.
    static func canonicalProductID(_ pid: Int, vendorID: Int?) -> Int {
        if let vendorID {
            return WacomDeviceRegistry.vendorIDs.contains(vendorID)
                ? WacomDeviceRegistry.canonicalProductID(for: pid)
                : VendorDeviceRegistry.canonicalProductID(for: pid)
        }
        return WacomDeviceRegistry.canonicalProductID(for: VendorDeviceRegistry.canonicalProductID(for: pid))
    }

    /// The user's own date format from Language & Region, with the year.
    static func dateFormatter(_ style: DateFormatter.Style, time: DateFormatter.Style = .none) -> DateFormatter {
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.dateStyle = style
        f.timeStyle = time
        return f
    }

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
            t.activeProfileName = e.profiles.first(where: \.active)?.name
            tablets.append(t)
        }
        var file = ConfigurationArchive.File(created: ISO8601DateFormatter().date(from: plan.sourceDate), build: "",
                                             partial: true, writerKnew: [], tablets: tablets)
        file.skippedSettings = skipped
        return file
    }

    /// Writes the checked rows after saving a copy of the settings, and
    /// registers one Undo step that also redoes. Returns the result line.
    static func apply(_ prepared: PreparedImport, manager: TabletManager,
                      register: @escaping (String, @escaping () -> Void) -> Void) throws -> String {
        let rows = prepared.rows.filter(\.selected)
        guard !rows.isEmpty else { return "" }
        let current = settings
        var w = ConfigurationArchive.writes(prepared.file, rows: prepared.rows, domain: current,
                                            dateLabel: prepared.dateLabel)
        // For captures; written with the import, so Undo takes it back too.
        let stamp: [String: Any] = ["date": Date(), "format": prepared.older ? "older" : "current"]
        for row in rows { w.sets[row.prefix + lastImportKey] = stamp }
        guard SettingsBackup.backUpBefore("import", domain: domain) else {
            throw Failure(errorDescription: String(
                localized: "Nothing was imported: MockTab couldn't first save a copy of the current settings. Check that your disk has free space, then try again.",
                comment: "Import error: the safety copy of the settings couldn't be written"))
        }
        let keys = w.touched
        let before = ConfigurationArchive.snapshot(keys, domain: current)
        let ud = UserDefaults.standard
        for k in w.removes { ud.removeObject(forKey: k) }
        for (k, v) in w.sets { ud.set(v, forKey: k) }
        let after = ConfigurationArchive.snapshot(keys, domain: settings)
        reload(manager)
        registerToggle(to: before, from: after, keys: keys, manager: manager, register: register)

        var line = prepared.older
            ? String(localized: "Imported the settings this older file holds.",
                     comment: "Result line after importing a configuration file written before format 3")
            : String(localized: "Imported.",
                     comment: "Result line after importing a configuration file")
        if rows.contains(where: { !prepared.connected.contains($0.prefix) }) {
            line += " " + String(localized: "A tablet that isn't connected gets its settings when it connects.",
                                 comment: "Added to the import result line when a checked tablet isn't connected")
        }
        return line
    }

    /// Per tablet: when it last took settings from a file, and the file's format.
    static let lastImportKey = "_lastImport"

    static var actionName: String {
        String(localized: "Import Configuration", comment: "Undo action name for importing a configuration file")
    }

    private static func registerToggle(to target: [String: Any], from other: [String: Any], keys: Set<String>,
                                       manager: TabletManager,
                                       register: @escaping (String, @escaping () -> Void) -> Void) {
        register(actionName) {
            let ud = UserDefaults.standard
            for k in keys {
                if let v = target[k] { ud.set(v, forKey: k) } else { ud.removeObject(forKey: k) }
            }
            reload(manager)
            registerToggle(to: other, from: target, keys: keys, manager: manager, register: register)
        }
    }

    /// Reads every tablet's settings and lists again after they changed underneath.
    static func reload(_ manager: TabletManager) {
        DeviceRegistry.shared.reloadKnownTablets()
        for context in manager.contexts.values {
            let s = context.settings
            s.loadProfileList()
            s.loadAppOverrides()
            s.configureToolLayers(s.activeTool)
            s.reloadAll()
        }
    }

    // MARK: - Sheet text

    /// What reading skipped, if anything.
    static func damageNote(_ file: ConfigurationArchive.File) -> String? {
        var parts: [String] = []
        if file.skippedTablets > 0 {
            parts.append(String(localized: "Part of this file couldn't be read, so a tablet in it is left out.",
                                comment: "Import sheet: a damaged tablet in the file is skipped"))
        }
        if file.skippedSettings > 0 {
            parts.append(String(localized: "Some settings in it couldn't be read and stay as they are.",
                                comment: "Import sheet: damaged settings in the file are skipped and keep their current values"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// What importing a row does, in one line.
    static func outcome(_ row: ConfigurationArchive.Row, older: Bool) -> String {
        switch row.match {
        case .serial, .token:
            return older
                ? String(localized: "Updates this tablet's existing settings",
                         comment: "Import sheet row: an older file updates part of this tablet's settings")
                : String(localized: "Replaces this tablet's existing settings",
                         comment: "Import sheet row: the file's settings replace this tablet's")
        case .model:
            let local = [row.local?.nickname, row.local?.model, row.tablet.model]
                .compactMap { $0 }.first { !$0.isEmpty } ?? row.tablet.label
            return older
                ? String(localized: "Updates the existing settings of \(local)",
                         comment: "Import sheet row: an older file updates part of the settings of this other tablet of the same model")
                : String(localized: "Replaces the existing settings of \(local)",
                         comment: "Import sheet row: the file's settings replace those of this other tablet of the same model")
        case .none:
            return String(localized: "New to this Mac; settings apply when it connects",
                          comment: "Import sheet row: the tablet isn't on this Mac yet; its settings are saved and take effect when it's first connected")
        }
    }

}

/// The save and open panels for configuration files, shared by the
/// Profiles pane and the app menu. A file that can't be written or read
/// gets the system's own explanation.
@MainActor
enum ConfigurationFilePanel {
    static func save(_ data: Data) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ConfigurationImport.suggestedFileBaseName
        panel.allowedContentTypes = [.json]
        // Button assignments can hold file paths and links with tokens.
        panel.message = String(
            localized: "Saves everything, including serial numbers, app names, and button assignments.",
            comment: "Save panel message for exporting a configuration file; it is complete, so sharing it shares these")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try data.write(to: url, options: .atomic) } catch { NSAlert(error: error).runModal() }
        }
    }

    static func open(_ handler: @escaping @MainActor (Data) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = String(
            localized: "Choose a MockTab configuration file to import",
            comment: "File picker message for importing a configuration file")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { handler(try Data(contentsOf: url)) } catch { NSAlert(error: error).runModal() }
        }
    }

    /// Exports, saving the file where the user picks, or shows why it couldn't.
    static func export() {
        do { save(try ConfigurationImport.export()) } catch { NSAlert(error: error).runModal() }
    }
}
