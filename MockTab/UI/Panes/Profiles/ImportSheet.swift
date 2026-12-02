// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Confirms an import: one checkbox per tablet in the file, a note only
/// where something differs, and nothing written until Import.
struct ImportSheet: View {
    @State var prepared: PreparedImport
    let onCancel: () -> Void
    let onImport: (PreparedImport) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import configuration from \(prepared.dateText)?",
                 comment: "Import sheet title; the argument is the date the file was saved")
                .appFont(.headline)
                .fixedSize(horizontal: false, vertical: true)
            ForEach($prepared.rows) { $row in
                Toggle(isOn: $row.selected) {
                    HStack(spacing: 6) {
                        Text(row.tablet.label)
                        if let note = ConfigurationImport.note(row, connected: prepared.connected) {
                            Text(note).foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize()
                }
                .toggleStyle(.checkbox)
            }
            if let damage = ConfigurationImport.damageNote(prepared.file) {
                Text(damage)
                    .appFont(.settingsLabel)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(prepared.older
                 ? String(localized: "This older file holds only some settings; the rest stay as they are. Edit > Undo reverts the import.",
                          comment: "Import sheet note for a file written before format 3")
                 : String(localized: "Checked tablets get the settings saved in this file. Edit > Undo reverts the import.",
                          comment: "Import sheet note for a current configuration file"))
                .appFont(.settingsLabel)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button(String(localized: "Import", comment: "Import sheet button that writes the checked tablets' settings")) {
                    onImport(prepared)
                }
                .help(String(localized: "Profiles and app overrides added since the file was saved stay.",
                             comment: "Help for the import sheet's Import button"))
                .keyboardShortcut(.defaultAction)
                .disabled(!prepared.rows.contains(where: \.selected))
            }
        }
        .padding(20)
        .frame(minWidth: 380, maxWidth: 480)
    }
}
