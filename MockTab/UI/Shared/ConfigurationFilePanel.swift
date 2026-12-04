// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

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
