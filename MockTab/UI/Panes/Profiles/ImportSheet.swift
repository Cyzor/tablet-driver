// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Confirms an import: one checkbox per tablet in the file, each saying
/// what importing it does, and nothing written until Import.
struct ImportSheet: View {
    @State var prepared: PreparedImport
    let onCancel: () -> Void
    let onImport: (PreparedImport) -> Void

    /// More rows than this scroll, so a file with many tablets keeps the
    /// buttons on screen.
    static let rowsWithoutScrolling = 6
    static let scrollHeight: CGFloat = 300

    private var scrolls: Bool { prepared.rows.count > Self.rowsWithoutScrolling }
    private var checkedCount: Int { prepared.rows.filter(\.selected).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if scrolls {
                Divider()
                ScrollView { rows.padding(.horizontal, 20).padding(.vertical, 4) }
                    .frame(height: Self.scrollHeight)
                Divider()
            } else {
                rows.padding(.horizontal, 20)
            }
            notes
            buttons
        }
        .frame(width: 460)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Import Configuration", comment: "Title of the import sheet")
                .appFont(.headline)
            if let date = prepared.dateText {
                Text("Saved \(date)", comment: "Import sheet subtitle; the argument is the date and time the file was saved")
                    .appFont(.settingsLabel)
                    .foregroundStyle(.secondary)
            }
        }
        .padding([.horizontal, .top], 20)
        .padding(.bottom, scrolls ? 12 : 8)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(prepared.rows.indices, id: \.self) { i in
                if i > 0 { Divider() }
                row(i)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ i: Int) -> some View {
        let row = prepared.rows[i]
        return Toggle(isOn: selection(i)) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.tablet.label)
                    if !row.tablet.model.isEmpty, row.tablet.model != row.tablet.label {
                        Text(row.tablet.model).foregroundStyle(.secondary)
                    }
                }
                Text(ConfigurationImport.outcome(row, older: prepared.older))
                    .appFont(.settingsLabel)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 8)
        .help(String(localized: "Option-click to check or uncheck every tablet",
                     comment: "Import sheet: help tag on a tablet's checkbox"))
    }

    /// Damage and the older-file note, only when they apply.
    @ViewBuilder private var notes: some View {
        let damage = ConfigurationImport.damageNote(prepared.file)
        if damage != nil || prepared.older {
            VStack(alignment: .leading, spacing: 8) {
                if let damage { Text(damage) }
                if prepared.older {
                    Text("This older file holds only some settings.",
                         comment: "Import sheet note for a file written before format 3; the rest stay as they are")
                }
            }
            .appFont(.settingsLabel)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20)
            .padding(.top, 12)
        }
    }

    private var buttons: some View {
        HStack {
            Spacer()
            Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
            Button(importTitle) { onImport(prepared) }
                .help(String(localized: "Profiles and app overrides added since the file was saved stay. You can undo the import.",
                             comment: "Help for the import sheet's Import button"))
                .keyboardShortcut(.defaultAction)
                .disabled(checkedCount == 0)
        }
        .padding(20)
    }

    /// The count shows only when the file holds more than one tablet.
    private var importTitle: String {
        prepared.rows.count > 1 && checkedCount > 0
            ? String(localized: "Import \(checkedCount)",
                     comment: "Import sheet button; the argument is how many checked tablets get the file's settings")
            : String(localized: "Import", comment: "Import sheet button that writes the checked tablets' settings")
    }

    /// Option-click sets every box to the clicked one's new state. Clicks
    /// only: VoiceOver's keys hold Option too.
    private func selection(_ i: Int) -> Binding<Bool> {
        Binding(
            get: { prepared.rows[i].selected },
            set: { on in
                let event = NSApp.currentEvent
                let click = event?.type == .leftMouseUp || event?.type == .leftMouseDown
                if click, event?.modifierFlags.contains(.option) == true {
                    for j in prepared.rows.indices { prepared.rows[j].selected = on }
                } else {
                    prepared.rows[i].selected = on
                }
            })
    }
}
