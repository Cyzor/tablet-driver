// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI
import TabletKit
import UniformTypeIdentifiers

// MARK: - ProfilesView

/// Full profile management view: profile list, create/rename, summary, and export/import.
struct ProfilesView: View {
    @ObservedObject var settings: TabletSettings
    @ObservedObject var tabletManager: TabletManager
    @ObservedObject var registry: DeviceRegistry
    let instanceKey: DeviceInstanceKey?
    /// This window's `SettingsWindowController.importTarget`.
    let importTarget: NSObject
    /// Model axis of the bound unit — spec/catalog lookups key on this.
    private var productID: Int? { instanceKey?.productID }

    // Create/rename state
    @State private var isCreating = false
    @State private var newName = ""
    @State private var editingProfile: TabletSettings.Profile?
    @State private var editingName = ""
    @FocusState private var createFieldFocused: Bool
    /// The apps each profile has settings for, read when the pane opens and
    /// when profiles or apps change.
    @State private var profileApps: [UUID: [String]] = [:]

    // Summary + export state
    @State private var summaryExpanded = false

    // Import state
    @State private var pendingImport: PreparedImport?
    @State private var importError: String?
    @State private var importResult: String?

    var body: some View {
        let _ = BodyCounter.note("Profiles")
        SettingsPane(
            settings: settings, tabletManager: tabletManager, registry: registry,
            instanceKey: instanceKey
        ) {
            Section {
                activeBanner
                ProfileListView(
                    profiles: settings.profiles,
                    activeProfile: settings.activeProfile,
                    profileApps: profileApps,
                    editingProfile: $editingProfile,
                    editingName: $editingName,
                    onActivate: { settings.activate($0) },
                    onDelete: { settings.deleteProfileRecordingUndo($0) },
                    onDuplicate: { settings.duplicateProfile($0) },
                    onDeleteAll: { settings.deleteAllProfilesRecordingUndo() },
                    // Deferred a turn, as in the Devices pane: landing the field
                    // in the same turn as the gesture's own state changes loses
                    // the focus/select-all trigger in `.onAppear`.
                    onRenameBegin: { preset in
                        // Finder-style: starting one rename confirms another.
                        if editingProfile != nil { commitRename() }
                        DispatchQueue.main.async {
                            editingProfile = preset
                            editingName = preset.name
                        }
                    },
                    onRenameCommit: commitRename,
                    onRenameCancel: { editingProfile = nil; editingName = "" },
                    nameNote: { name, id in nameNote(for: name, excluding: id) },
                    freeName: { name, id in settings.uniqueProfileName(name, excluding: id) }
                )
            } header: {
                SectionHeading("Profiles")
            }
            Section {
                createRow
            } header: {
                SectionHeading("New Profile")
            }
            Section {
                ConfigurationSummaryView(
                    tablets: registry.knownTablets,
                    tabletManager: tabletManager,
                    toolsForDevice: { registry.tools(for: $0.instanceKey) },
                    isExpanded: $summaryExpanded
                )
            }
            Section {
                exportSection
            } header: {
                SectionHeading("Export & Import")
            }
        }
        .onAppear { profileApps = settings.appNamesByProfile() }
        .onChange(of: settings.profiles) { _ in profileApps = settings.appNamesByProfile() }
        .onChange(of: settings.heldKeysRevision) { _ in profileApps = settings.appNamesByProfile() }
        .onChange(of: settings.appOverrides) { _ in profileApps = settings.appNamesByProfile() }
        .contentShape(Rectangle())
        .onTapGesture {
            // Finder-style: a single click outside the field confirms any
            // rename in progress (an empty name reverts to the old one).
            if editingProfile != nil { commitRename() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mockTabImportData)) { note in
            // Every window's pane hears it, even one on another tab.
            guard note.object as? NSObject === importTarget, let data = note.userInfo?["data"] as? Data else { return }
            handleImportData(data)
        }
    }

    // MARK: - Active Banner

    @ViewBuilder
    private var activeBanner: some View {
        // Shown for Device Defaults too, so the list doesn't move on a switch.
        if !settings.profiles.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                Text("Active profile:")
                    .appFont(.headline)
                Text(settings.activeProfile?.name ?? ProfileListView.defaultsName)
                    .appFont(.settingsLabel)
                    .fontWeight(.medium)
                Spacer()
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(Color.green.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: - Create Row

    private var createRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isCreating {
                HStack(spacing: 8) {
                    TextField("Profile name", text: $newName)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: 200)
                        .focused($createFieldFocused)
                        .suggestsFreeName($newName, isFocused: createFieldFocused) {
                            settings.uniqueProfileName($0)
                        }
                        .onSubmit { commitCreate() }
                        // Deferred a turn: requesting focus in the same turn
                        // the field is inserted has been landing before the
                        // field can take it, leaving it visible but unfocused.
                        // The default name comes selected, so typing replaces it.
                        .onAppear {
                            DispatchQueue.main.async {
                                createFieldFocused = true
                                selectAllInFocusedRenameField()
                            }
                        }

                    Button("Create") { commitCreate() }
                        .buttonStyle(.borderedProminent)
                        .appControlSize(.small)
                        .fixedSize()
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                        .help("Add a profile and switch to it. It starts out matching the tablet's own settings; changes made while it's active stay in it.")

                    Button("Cancel") {
                        isCreating = false
                        newName = ""
                    }
                    .appControlSize(.small)
                    .keyboardShortcut(.cancelAction)
                    .fixedSize()
                }
                if let note = nameNote(for: newName) {
                    NameNote(text: note)
                }
            } else {
                Button {
                    isCreating = true
                    newName = defaultProfileName()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle.fill")
                            .accessibilityHidden(true)
                        Text(
                            String(
                                localized: "Create Profile",
                                comment: "Button to create a new profile"))
                    }
                }
                .buttonStyle(.bordered)
                // A newer MockTab saved profiles this one can't read; a new one
                // couldn't be saved beside them.
                .disabled(settings.profileListLoadFailed)
                .help("Add a profile that starts out matching the tablet's own settings")
            }
        }
    }

    // MARK: - Export Section

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(
                String(
                    localized:
                        "Export current configuration as a JSON file.",
                    comment: "Description of the configuration export and import section")
            )
            .appFont(.settingsLabel)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                BackupRestoreWell(
                    generateJSON: { try? ConfigurationImport.export() },
                    onExport: saveExportToFile,
                    onImportData: handleImportData,
                    onImportPicker: openImportPanel,
                    onRejectMany: {
                        importResult = nil
                        importError = String(localized: "Drag in one file at a time.",
                                             comment: "Shown when several files are dragged onto the export/import tile")
                    },
                    onUnreadable: { message in
                        importResult = nil
                        importError = message
                    }
                )
                .frame(width: 80, height: 80)

                VStack(alignment: .leading, spacing: 6) {
                    Text(
                        String(
                            localized: "Drag out to export. Drag in to import.",
                            comment: "Description of export/import drag-and-drop functionality")
                    )
                    .appFont(.settingsLabel)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Button("Export as JSON…") { saveExportToFile() }
                            .buttonStyle(.bordered)
                            .appControlSize(.small)
                            .help("Save all profiles and settings to a JSON file")

                        Button("Import from File…") { openImportPanel() }
                            .buttonStyle(.bordered)
                            .appControlSize(.small)
                            .help("Load settings from a saved JSON file")
                    }

                    // Space held even when empty, so an error doesn't move the
                    // buttons.
                    Text(importError ?? importResult ?? " ")
                        .appFont(.settingsBadge)
                        .foregroundStyle(importError != nil ? Color.red : Color.secondary)
                        .accessibilityHidden(importError == nil && importResult == nil)
                }
            }
        }
        .sheet(item: $pendingImport) { prepared in
            ImportSheet(prepared: prepared) {
                pendingImport = nil
            } onImport: { chosen in
                pendingImport = nil
                do {
                    importResult = try ConfigurationImport.apply(chosen, manager: tabletManager) { name, action in
                        settings.record(name, returning: false, undo: action)
                    }
                } catch {
                    importError = error.localizedDescription
                }
                announce(importError ?? importResult)
            }
        }
    }

    /// Speaks the result line, which appears after the sheet closes and
    /// focus has moved on.
    private func announce(_ line: String?) {
        guard let line, !line.isEmpty, let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: line, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private struct BackupRestoreWell: View {
        let generateJSON: () -> Data?
        let onExport: () -> Void
        let onImportData: (Data) -> Void
        let onImportPicker: () -> Void
        let onRejectMany: () -> Void
        let onUnreadable: (String) -> Void

        @State private var isDropTargeted = false
        @State private var isHovering = false

        var body: some View {
            VStack(spacing: 0) {
                ZStack {
                    backupTileShape
                        .fill(Color(NSColor.controlBackgroundColor))

                    backupTileShape
                        .strokeBorder(
                            isDropTargeted
                                ? Color.accentColor
                                : Color(NSColor.separatorColor),
                            lineWidth: isDropTargeted ? 2 : 1
                        )

                    VStack(spacing: 6) {
                        Image(systemName: "doc.badge.gearshape.fill")
                            .appFont(size: 26, weight: .semibold)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(isDropTargeted ? Color.accentColor : Color.primary)
                            .offset(x: 2)
                            .accessibilityHidden(true)

                        Text(
                            String(
                                localized: "JSON",
                                comment: "Short label inside backup/restore tile")
                        )
                        .appFont(.settingsBadge)
                        .foregroundStyle(.secondary)
                    }
                    .padding(10)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Configuration file")
                .contentShape(backupTileShape)
                .onHover { hovering in
                    isHovering = hovering
                }
                .onDrop(of: [.json], delegate: SingleBackupDrop(
                    isTargeted: $isDropTargeted, onRejectMany: onRejectMany, onUnreadable: onUnreadable,
                    onData: onImportData))
                // A file promise, since Finder on macOS 13 makes nothing from
                // a data-only SwiftUI drag.
                .overlay(BackupFileDragSource(
                    fileName: ConfigurationImport.suggestedFileBaseName + ".json",
                    makeData: generateJSON))
                .contextMenu {
                    Button {
                        onExport()
                    } label: {
                        Label(
                            String(
                                localized: "Export as JSON…",
                                comment: "Context menu action for exporting backup"),
                            systemImage: "square.and.arrow.up")
                    }
                    Button {
                        onImportPicker()
                    } label: {
                        Label(
                            String(
                                localized: "Import from File…",
                                comment: "Context menu action for importing backup"),
                            systemImage: "square.and.arrow.down")
                    }
                }
                .help(
                    String(
                        localized: "Drag out to export, drag in a JSON file to import, or Control-click for actions.",
                        comment: "Help text for backup/restore tile")
                )
            }
        }
    }

    private func saveExportToFile() {
        importResult = nil
        importError = nil
        do {
            ConfigurationFilePanel.save(try ConfigurationImport.export())
        } catch {
            importError = error.localizedDescription
        }
    }

    // MARK: - Import

    private func handleImportData(_ data: Data) {
        importError = nil
        importResult = nil
        do {
            pendingImport = try ConfigurationImport.prepare(data, registry: registry, manager: tabletManager)
        } catch {
            importError = error.localizedDescription
        }
    }

    private func openImportPanel() {
        ConfigurationFilePanel.open { handleImportData($0) }
    }

    // MARK: - Actions

    /// A note when `name` belongs to another profile. Names may repeat; the
    /// field's suggested number and this note only nudge.
    private func nameNote(for name: String, excluding id: UUID? = nil) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, settings.uniqueProfileName(trimmed, excluding: id) != trimmed else { return nil }
        return String(
            localized: "Another profile has this name.",
            comment: "Note under a profile name field when another profile has the same name")
    }

    /// A plain numbered name for a new profile, so Create works right away.
    private func defaultProfileName() -> String {
        var n = settings.profiles.count + 1
        func name(_ n: Int) -> String {
            String(localized: "Profile \(n)", comment: "Default name for a new profile; the value is a number")
        }
        while settings.profiles.contains(where: { $0.name == name(n) }) { n += 1 }
        return name(n)
    }

    private func commitCreate() {
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }

        let previousID = settings.activeProfile?.id
        let countBefore = settings.profiles.count
        settings.saveAsProfile(name: trimmed)

        if settings.profiles.count > countBefore, let newPreset = settings.profiles.last {
            settings.recordSaveProfile(newPreset, previous: previousID)
        }

        isCreating = false
        newName = ""
    }

    private func commitRename() {
        guard let preset = editingProfile else { return }
        let trimmed = editingName.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, trimmed != preset.name {
            let oldName = preset.name
            let presetID = preset.id
            settings.renameProfile(preset, to: trimmed)
            // `Profile`'s Equatable compares every field (including `name`),
            // and `renameProfile` looks its target up by value equality — so
            // a stale captured `preset` (old name) would stop matching after
            // the first rename. Re-fetch the live profile by id each time
            // this fires, so repeated undo/redo cycles keep working.
            settings.recordToggle(String(localized: "Rename Profile", comment: "Undo action name: renaming a preset in the Profiles pane"), from: oldName, to: trimmed, returning: false) { name in
                guard let current = settings.profiles.first(where: { $0.id == presetID }) else { return }
                settings.renameProfile(current, to: name)
            }
        }
        editingProfile = nil
    }
}

extension View {
    /// When typing at the end of the field makes a name another profile has,
    /// adds the rest of a free name after the caret, selected, as
    /// autocompletion does: Return takes it, typing replaces it, Delete
    /// removes it and keeps the typed name.
    fileprivate func suggestsFreeName(
        _ text: Binding<String>, isFocused: Bool, freeName: @escaping (String) -> String
    ) -> some View {
        modifier(FreeNameSuggestion(text: text, isFocused: isFocused, freeName: freeName))
    }
}

private struct FreeNameSuggestion: ViewModifier {
    @Binding var text: String
    let isFocused: Bool
    let freeName: (String) -> String
    @State private var previous = ""

    func body(content: Content) -> some View {
        content
            .onAppear { previous = text }
            .onChange(of: text) { typed in
            defer { previous = text }
            // Only a name that grew at its end: a deletion or a mid-name edit
            // means the user is steering, so it stays as typed.
            guard isFocused, typed.count > previous.count, typed.hasPrefix(previous),
                let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
                editor.string == typed,
                editor.selectedRange() == NSRange(location: (typed as NSString).length, length: 0)
            else { return }
            let trimmed = typed.trimmingCharacters(in: .whitespaces)
            let free = freeName(trimmed)
            guard trimmed == typed, free != typed, free.hasPrefix(typed) else { return }
            let end = (typed as NSString).length
            let rest = String(free.dropFirst(typed.count))
            let range = NSRange(location: end, length: 0)
            guard editor.shouldChangeText(in: range, replacementString: rest) else { return }
            editor.replaceCharacters(in: range, with: rest)
            editor.didChangeText()
            editor.setSelectedRange(NSRange(location: end, length: (rest as NSString).length))
        }
    }
}

/// A quiet note under a profile name field.
private struct NameNote: View {
    let text: String

    var body: some View {
        Text(text)
            .appFont(.settingsBadge)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - ProfileListView

/// Isolated profile list: only re-evaluates body when profiles, activeProfile, or profileApps
/// change — insulated from 133 Hz driver updates and unrelated ProfilesView state changes.
private struct ProfileListView: View {
    let profiles: [TabletSettings.Profile]
    let activeProfile: TabletSettings.Profile?
    let profileApps: [UUID: [String]]
    @Binding var editingProfile: TabletSettings.Profile?
    @Binding var editingName: String
    /// Nil goes back to the tablet's own settings.
    let onActivate: (TabletSettings.Profile?) -> Void
    let onDelete: (TabletSettings.Profile) -> Void
    let onDuplicate: (TabletSettings.Profile) -> Void
    let onDeleteAll: () -> Void
    let onRenameBegin: (TabletSettings.Profile) -> Void
    let onRenameCommit: () -> Void
    let onRenameCancel: () -> Void
    /// A note for a name being typed, or nil when no other profile has it.
    let nameNote: (String, UUID) -> String?
    /// The name itself when free, else one with a number added.
    let freeName: (String, UUID) -> String

    @FocusState private var editFieldFocused: Bool
    /// Before macOS 15: Option held when a row menu opens turns Delete into
    /// Delete All. The menu doesn't change while open, so the item does what
    /// it shows.
    @State private var optionKeyDown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if profiles.isEmpty {
                Text(
                    String(
                        localized: "No profiles yet. Create one below.",
                        comment: "Empty state message when no profiles exist")
                )
                .appFont(.settingsLabel)
                .foregroundStyle(.tertiary)
                .padding(.vertical, 4)
            } else {
                defaultsRow
                ForEach(profiles, id: \.id) { preset in
                    profileRow(preset)
                }
            }
        }
        .tracksOptionKey($optionKeyDown, watchKeys: {
            if #available(macOS 15, *) { return false }
            return true
        }())
    }

    /// The tablet's own settings, named as in the profile menus.
    static var defaultsName: String {
        String(localized: "Device Defaults", comment: "Profile option: use device's default settings")
    }

    /// The tablet's own settings, which every profile builds on: always
    /// there, so nothing to rename, duplicate, or delete.
    private var defaultsRow: some View {
        HStack(spacing: 10) {
            activeMark(activeProfile == nil)
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.defaultsName)
                    .fontWeight(.medium)
                Text(
                    "Profiles use these settings unless they have their own.",
                    comment: "Caption of the Device Defaults row, above the list of profiles")
                    .appFont(.settingsBadge)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            activateControl(activeProfile == nil, help: "Switch to the tablet's own settings immediately") { onActivate(nil) }
            // The other rows' actions menu, so the buttons line up.
            Color.clear.frame(width: 24, height: 1)
        }
        .modifier(ProfileCard())
    }

    /// Leaves its space empty in other rows, as in the Devices pane: a circle
    /// there would look like something to click.
    private func activeMark(_ isActive: Bool) -> some View {
        Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(isActive ? Color.green : Color.clear)
            .frame(width: 20)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func activateControl(
        _ isActive: Bool, help: LocalizedStringKey, activate: @escaping () -> Void
    ) -> some View {
        if !isActive {
            Button("Activate", action: activate)
                .appControlSize(.small)
                .help(help)
        } else {
            Text(String(localized: "Active", comment: "Badge label when profile is active"))
                .appFont(.settingsBadge)
                .foregroundStyle(.green)
        }
    }

    /// The box around each row.
    private struct ProfileCard: ViewModifier {
        func body(content: Content) -> some View {
            content
                .padding(10)
                .background(Color(NSColor.controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color(NSColor.separatorColor), lineWidth: 1)
                )
        }
    }

    @ViewBuilder
    private func profileRow(_ preset: TabletSettings.Profile) -> some View {
        let isActive = activeProfile?.id == preset.id
        let isEditing = editingProfile?.id == preset.id

        HStack(spacing: 10) {
            activeMark(isActive)

            // Renaming swaps only the name Text for a plain-style TextField
            // with the same metrics (Finder-style): no border chrome, no
            // inline buttons, so nothing in the row moves. Return commits,
            // Esc cancels, click-away commits.
            VStack(alignment: .leading, spacing: 2) {
                if isEditing {
                    TextField("Profile name", text: $editingName)
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.leading)
                        .focused($editFieldFocused)
                        .suggestsFreeName($editingName, isFocused: editFieldFocused) {
                            freeName($0, preset.id)
                        }
                        .renameFieldRing()
                        .onSubmit { onRenameCommit() }
                        .onExitCommand { onRenameCancel() }
                        .onAppear { focusAndSelectAll() }
                    if let note = nameNote(editingName, preset.id) {
                        NameNote(text: note)
                    }
                } else {
                    Text(preset.name)
                        .fontWeight(.medium)
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                }

                contentsCaption(preset)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            activateControl(isActive, help: "Switch to this profile immediately") { onActivate(preset) }

            RowActionsMenu(accessibilityLabel: "Profile actions", subject: preset.name) {
                menuEntries(preset)
            }
        }
        .modifier(ProfileCard())
        // Double-click renames, matching the Devices pane rows. Masked off
        // while editing so the row gesture can't take the field's clicks —
        // see `rowTapHandling`.
        .rowTapHandling(active: !isEditing) { row, mask in
            row.gesture(TapGesture(count: 2).onEnded { onRenameBegin(preset) }, including: mask)
        }
        .contextMenu { menuEntries(preset) }
    }

    /// Shared entries for the row's "…" flyout and right-click context menu.
    @ViewBuilder
    private func menuEntries(_ preset: TabletSettings.Profile) -> some View {
        Button { onRenameBegin(preset) } label: {
            Label("Rename", systemImage: "pencil")
        }
        .help("Edit the profile name")
        Button { onDuplicate(preset) } label: {
            Label("Duplicate", systemImage: "plus.square.on.square")
        }
        .help("Add a copy of this profile, with everything it holds")
        Divider()
        // macOS 15 swaps the item live while the menu is open. Earlier
        // systems decide when the menu opens, from `optionKeyDown`.
        if #available(macOS 15, *) {
            deleteButton(preset).modifierKeyAlternate(.option) { deleteAllButton }
        } else if optionKeyDown {
            deleteAllButton
        } else {
            deleteButton(preset)
        }
    }

    // `onDelete` is `deleteProfileRecordingUndo`, which snapshots the
    // profile's stored values and its list position, so deleting really is
    // undoable.
    private func deleteButton(_ preset: TabletSettings.Profile) -> some View {
        Button(role: .destructive) { onDelete(preset) } label: {
            Label("Delete", systemImage: "trash")
        }
        .help("Delete this profile (undoable).")
    }

    private var deleteAllButton: some View {
        Button(role: .destructive) { onDeleteAll() } label: {
            Label(String(localized: "Delete All", comment: "Profile row menu item while Option is held: deletes every profile for this tablet"), systemImage: "trash")
        }
        .help(String(localized: "Delete every profile for this tablet (undoable).", comment: "Help: Option-click Delete All in the profile row menu"))
    }

    /// Focuses the rename text field and selects its full contents so the user
    /// can immediately type a replacement. Called from the field's `.onAppear`.
    private func focusAndSelectAll() {
        editFieldFocused = true
        selectAllInFocusedRenameField()
    }

    /// How many settings the profile holds for every app, and the apps it has
    /// others for.
    @ViewBuilder
    private func contentsCaption(_ preset: TabletSettings.Profile) -> some View {
        let count = preset.overriddenKeys.count
        let apps = profileApps[preset.id] ?? []
        if count > 0 || !apps.isEmpty {
            HStack(spacing: 4) {
                if count > 0 {
                    Text(String(localized: "\(count) setting", comment: "Count of overridden settings in a profile"))
                        .fixedSize()
                }
                if count > 0 && !apps.isEmpty {
                    Text(verbatim: "·").accessibilityHidden(true)
                }
                if !apps.isEmpty {
                    Text(apps.formatted(.list(type: .and)))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(String(
                            localized: "Has its own settings for \(apps.formatted(.list(type: .and)))",
                            comment: "Tooltip on the app names in a profile's row; the value is a list of apps"))
                }
            }
            .appFont(.settingsBadge)
            .foregroundStyle(.secondary)
        }
    }
}

// MARK: - ConfigurationSummaryView

/// Isolated device summary. Cards exist only while it's expanded.
private struct ConfigurationSummaryView: View {
    let tablets: [DeviceRegistry.KnownTablet]
    let tabletManager: TabletManager
    /// Settings of tablets that aren't connected, read when a card first
    /// needs them: about 8 ms per tablet, too much to spend on every visit.
    @State private var offlineSettings = OfflineSettings()
    let toolsForDevice: (DeviceRegistry.KnownTablet) -> [DeviceRegistry.KnownTool]
    @Binding var isExpanded: Bool
    /// Screenshot aid, as in the Devices pane: Option-Shift-click a card.
    @State private var decoyingIDs = false
    @ObservedObject private var openTargetNames = OpenTargetNames.shared

    var body: some View {
        DisclosureRow(
            label: String(
                localized: "Device Summary", comment: "Disclosure row label in Profiles tab"),
            isExpanded: $isExpanded
        ) {
            VStack(alignment: .leading, spacing: 10) {
                // A companion such as the Quick Keys puck has no pens, so
                // it would get an empty card.
                ForEach(tablets.filter { TabletManager.staticSpec(forProductID: $0.productID)?.isAuxOnly != true }, id: \.id) { tablet in
                    tabletSummaryCard(tablet)
                        .gesture(TapGesture().modifiers([.option, .shift]).onEnded { decoyingIDs.toggle() })
                }
            }
        }
    }

    @ViewBuilder
    private func tabletSummaryCard(_ tablet: DeviceRegistry.KnownTablet) -> some View {
        let ts: TabletSettings =
            tabletManager.context(for: tablet)?.settings ?? offlineSettings.settings(for: tablet)
        let nonDefault = deviceNonDefaultLines(ts)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(tablet.nickname)
                    .appFont(.headline)
                    .lineLimit(1)
                Text(tablet.modelName)
                    .appFont(.settingsLabel)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(
                    ts.profiles.count == 0
                        ? String(localized: "No profiles", comment: "Badge text when tablet has no profiles")
                        : String(localized: "\(ts.profiles.count) profile", comment: "Count of profiles for a tablet")
                )
                .appFont(.settingsBadge)
                .foregroundStyle(.tertiary)
            }

            let tools = Self.summaryTools(toolsForDevice(tablet))
            let repeated = Self.repeatedNicknames(tools)
            let appKind = String(localized: "App", comment: "Profiles summary: row kind for an app's override")
            let blocks: [DocumentText.Block] =
                nonDefault.map { .paragraph(AttributedString($0, color: .secondaryLabelColor)) }
                + tools.map { toolSummaryRow($0, deviceSettings: ts, showsID: repeated.contains($0.nickname)) }
                + ts.appOverrides.compactMap { o in
                    let lines = overrideLines(o, in: ts, pens: tools)
                    return lines.isEmpty ? nil : summaryRow(kind: appKind, name: o.appName, shownID: nil, details: lines)
                }
            if !blocks.isEmpty {
                // One text view per card: the rows select and copy as one.
                DocumentText(blocks: blocks, style: .init(paragraphGap: 6 / 13, rowGap: 10 / 13, rowInset: 8))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(NSColor.controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    /// An eraser end uses its pen's settings, so it gets no row of its own
    /// unless its pen hasn't been seen.
    static func summaryTools(_ tools: [DeviceRegistry.KnownTool]) -> [DeviceRegistry.KnownTool] {
        let ids = Set(tools.map(\.id))
        return tools.filter { tool in
            DeviceRegistry.tipSiblingID(of: tool.id).map { !ids.contains($0) } ?? true
        }
    }

    /// Nicknames shared by more than one row, which then show their identifier.
    static func repeatedNicknames(_ tools: [DeviceRegistry.KnownTool]) -> Set<String> {
        var seen = Set<String>()
        var repeated = Set<String>()
        for tool in tools where !seen.insert(tool.nickname).inserted { repeated.insert(tool.nickname) }
        return repeated
    }

    private func toolSummaryRow(
        _ tool: DeviceRegistry.KnownTool, deviceSettings: TabletSettings, showsID: Bool
    ) -> DocumentText.Block {
        let t = deviceSettings.toolSettings(for: tool)
        let nonDefault = toolNonDefaultLines(t, tool: tool, deviceSettings: deviceSettings)
        let toolKind =
            tool.kind.lowercased() == "pen"
            ? String(localized: "Pen", comment: "Tool type: pen")
            : (tool.kind.lowercased() == "eraser"
                ? String(localized: "Eraser", comment: "Tool type: eraser")
                : (tool.isMouse
                    ? String(localized: "Mouse", comment: "Tool type: mouse")
                    : String(localized: "Pen", comment: "Tool type: pen")))

        return summaryRow(
            kind: toolKind, name: tool.nickname.isEmpty ? tool.displayID : tool.nickname,
            shownID: showsID && !tool.nickname.isEmpty
                ? (decoyingIDs ? DevicesView.decoyID(for: tool.displayID) : tool.displayID) : nil,
            details: nonDefault)
    }

    /// A pen or app row: its kind, its name, then what it changes.
    private func summaryRow(kind: String, name: String, shownID: String?, details: [String]) -> DocumentText.Block {
        var title = AttributedString(name)
        if let shownID { title += AttributedString("  " + shownID, color: .tertiaryLabelColor) }
        let lines = details.isEmpty
            ? [title] : [title, AttributedString(details.joined(separator: Self.separator), color: .secondaryLabelColor)]
        return .row(label: AttributedString(kind, color: .secondaryLabelColor), lines: lines)
    }

    private static var separator: String { String(localized: ", ", comment: "List separator") }

    /// One summary item: a setting's name, as its pane labels it, and its value.
    private static func item(_ name: String, _ value: String) -> String {
        String(localized: "\(name): \(value)", comment: "Profiles summary item: a setting's name and its value")
    }

    private static func curveName(_ curve: BezierCurve) -> String {
        switch curve {
        case .soft: return String(localized: "Soft", comment: "Pressure curve preset button — soft response")
        case .firm: return String(localized: "Firm", comment: "Pressure curve preset button — firm response")
        case .linear: return String(localized: "Linear", comment: "Pressure curve preset button — linear response")
        default: return customName
        }
    }

    private static var customName: String {
        String(localized: "Custom", comment: "Profiles summary: a setting changed by hand, matching no preset")
    }

    /// Tablet-wide settings that differ from the defaults.
    private func deviceNonDefaultLines(_ s: TabletSettings) -> [String] {
        var lines: [String] = []
        if s.activeAreaX != 0 || s.activeAreaY != 0 || s.activeAreaWidth != 1.0 || s.activeAreaHeight != 1.0 {
            lines.append(Self.item(Label.tabletArea, Self.customName))
        }
        if s.targetDisplayIndex != 0 { lines.append(Self.item(Label.display, Self.displayName(s.targetDisplayIndex, uuid: s.targetDisplayUUID))) }
        if s.pressureCurve != .linear { lines.append(Self.item(Label.pressureCurve, Self.curveName(s.pressureCurve))) }
        if !s.proportionalMapping { lines.append(Self.item(Label.proportional, Self.onOff(false))) }
        return lines
    }

    /// What an app's override sets, read straight from its stored keys: every
    /// key it holds counts, even one set back to a default. A pen's own value
    /// comes before the one for any pen. Like the rest of this summary, it
    /// skips express keys, rings, and touch.
    private func overrideLines(
        _ o: TabletSettings.AppOverride, in s: TabletSettings, pens: [DeviceRegistry.KnownTool]
    ) -> [String] {
        let ud = UserDefaults.standard
        // The active profile's override for the app comes before the tablet's.
        let prefixes = [s.activeProfile.map { Arrangement.overridePrefix(in: s.profileKeyPrefix($0), app: o.bundleID) },
                        s.appOverrideKeyPrefix(o)].compactMap { $0 }
        let penPrefixes = prefixes.flatMap { layer in
            pens.map { Arrangement.penPrefix(in: layer, pen: DeviceRegistry.tipSiblingID(of: $0.id) ?? $0.id) } + [layer]
        }
        func value(_ key: String) -> Any? {
            (SettingKey.named(key)?.group == .pen ? penPrefixes : prefixes)
                .lazy.compactMap { ud.object(forKey: $0 + key) }.first
        }
        func double(_ key: String) -> Double? { (value(key) as? NSNumber)?.doubleValue }
        func bool(_ key: String) -> Bool? { (value(key) as? NSNumber)?.boolValue }
        var lines: [String] = []
        func binding(_ key: String, _ name: String, _ slot: ToolSettings.ButtonSlot) {
            guard let raw = value(key) as? String else { return }
            let b = ButtonBinding.decode(raw, orDefault: ToolSettings.builtInBinding(slot, isMouse: false))
            lines.append(Self.item(name, b.displayLabel))
        }
        binding("tipBinding", Label.tip, .tip)
        binding("eraserBinding", Label.eraser, .eraser)
        for n in 1...5 {
            binding("penButton\(n)Binding", ButtonsView.penButtonLabel(n, count: 5, isMouse: false), .button(n))
        }
        if ["activeAreaX", "activeAreaY", "activeAreaWidth", "activeAreaHeight"].contains(where: { value($0) != nil }) {
            lines.append(Self.item(Label.tabletArea, Self.customName))
        }
        if let prefix = prefixes.first(where: { ud.object(forKey: $0 + "targetDisplayIndex") != nil }) {
            let uuid = ud.string(forKey: prefix + "targetDisplayUUID") ?? ""
            lines.append(Self.item(
                Label.display, Self.displayName(ud.integer(forKey: prefix + "targetDisplayIndex"), uuid: uuid)))
        }
        if let on = bool("proportionalMapping") { lines.append(Self.item(Label.proportional, Self.onOff(on))) }
        if let data = value("pressureCurve") as? Data, let curve = try? JSONDecoder().decode(BezierCurve.self, from: data) {
            lines.append(Self.item(Label.pressureCurve, Self.curveName(curve)))
        }
        if let v = double("pressureThreshold") {
            lines.append(Self.item(Label.clickThreshold, PenFeelView.pressureThresholdLabel(v)))
        }
        if let v = double("smoothingStrength") { lines.append(Self.item(Label.steadiness, PenFeelView.steadinessLabel(v))) }
        if let v = double("pressureSmoothingStrength") {
            lines.append(Self.item(Label.pressureSmoothing, PenFeelView.pressureSmoothingLabel(v)))
        }
        if let v = double("panScrollSpeed") { lines.append(Self.item(Label.panView, Self.speed(v))) }
        if let on = bool("panScrollReverse") { lines.append(Self.item(Label.reverse, Self.onOff(on))) }
        if let on = bool("panScrollMomentum") { lines.append(Self.item(Label.momentum, Self.onOff(on))) }
        if let on = bool("invertRotation") { lines.append(Self.item(Label.invertRotation, Self.onOff(on))) }
        if let on = bool("relativeCursorMovement") { lines.append(Self.item(Label.relative, Self.onOff(on))) }
        if let on = bool("mouseRelativeMovement") {
            lines.append(Self.item("\(Label.relative) (\(Label.mouse))", Self.onOff(on)))
        }
        if let v = double("mouseSpeed") { lines.append(Self.item(Label.cursorSpeed, Self.speed(v))) }
        if let v = double("doubleClickTravel") { lines.append(Self.item(Label.doubleClick, PenFeelView.doubleClickLabel(v))) }
        if let v = double("tipUpAssistDelay") { lines.append(Self.item(Label.tipUpAssist, PenFeelView.tipUpAssistLabel(v))) }
        if let v = double("dragThreshold") { lines.append(Self.item(Label.dragThreshold, PenFeelView.dragThresholdLabel(v))) }
        if let raw = (value("requireContact") as? NSNumber)?.intValue {
            lines.append(Self.item(Label.requireContact, Self.requireContactName(RequireContactActions(rawValue: raw))))
        }
        return lines
    }

    private static func onOff(_ on: Bool) -> String {
        on
            ? String(localized: "On", comment: "Profiles summary: a setting turned on")
            : String(localized: "Off", comment: "Feature disabled — drag threshold slider at minimum value")
    }

    private static func speed(_ v: Double) -> String {
        v.formatted(.number.precision(.fractionLength(2))) + "×"
    }

    private static func requireContactName(_ actions: RequireContactActions) -> String {
        let names = RequireContactActions.choices.filter { actions.contains($0.action) }
            .map { ButtonBinding(kind: $0.kind).displayLabel }
        return names.isEmpty ? ButtonBinding.none.displayLabel : names.joined(separator: separator)
    }

    /// Setting names, as the Buttons, Pen Feel, and Tablet Area panes label them.
    private enum Label {
        static var tip: String { String(localized: "Tip", comment: "Pen tip button row label in Buttons tab") }
        static var eraser: String { String(localized: "Eraser", comment: "Eraser button row label in Buttons tab") }
        static var tabletArea: String { String(localized: "Tablet Area", comment: "Tab name: tablet active area configuration") }
        static var display: String { String(localized: "Display", comment: "Tab name: display mapping and preview") }
        static var proportional: String { String(localized: "Proportional mapping", comment: "Checkbox label in Tablet Area tab") }
        static var pressureCurve: String { String(localized: "Pressure Curve", comment: "Undo action name: pressure curve change") }
        static var clickThreshold: String { String(localized: "Click Threshold") }
        static var steadiness: String { String(localized: "Steadiness") }
        static var pressureSmoothing: String { String(localized: "Pressure Smoothing") }
        static var panView: String { String(localized: "Pan View", comment: "Button action: hold to pan/scroll with pen motion") }
        static var reverse: String { String(localized: "Reverse Direction") }
        static var momentum: String { String(localized: "Momentum Scrolling") }
        static var invertRotation: String { String(localized: "Invert Rotation Direction", comment: "Toggle label in Pen Feel tab") }
        static var relative: String { String(localized: "Relative Cursor Movement", comment: "Toggle label in Pen Feel tab") }
        static var mouse: String { String(localized: "Mouse", comment: "Tool type: mouse") }
        static var cursorSpeed: String { String(localized: "Cursor Speed") }
        static var doubleClick: String { String(localized: "Double-Click Distance", comment: "Section header in Pen Feel tab") }
        static var tipUpAssist: String { String(localized: "Tip-up Assist") }
        static var dragThreshold: String { String(localized: "Drag Threshold") }
        static var requireContact: String {
            String(
                localized: "Require Contact",
                comment: "Setting label and undo action name: which side-button actions engage only while the pen touches the surface, in the Pen Feel pane")
        }
    }

    /// The Display pane's wording for a mapping target.
    private static func displayName(_ index: Int, uuid: String) -> String {
        switch index {
        case 0: return String(localized: "Primary display")
        case TabletSettings.displayModeAll: return String(localized: "All — span across all displays")
        case TabletSettings.displayModeToggle: return String(localized: "Toggle between displays")
        case TabletSettings.displayModeSpan: return String(localized: "Span selected displays")
        default:
            if let id = DisplayMapper.specificDisplay(
                index: index, uuid: uuid, in: DisplayMapper.activeDisplayIDs(),
                identity: CalibrationKey.uuidString(for:)),
                let screen = NSScreen.screens.first(where: {
                    $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID == id
                })
            {
                return screen.localizedName
            }
            return String(localized: "Not connected", comment: "Connection status when this window's tablet is disconnected")
        }
    }

    /// A pen's settings that differ from the built-in values, named as the
    /// Buttons and Pen Feel panes name them.
    private func toolNonDefaultLines(
        _ t: ToolSettings, tool: DeviceRegistry.KnownTool, deviceSettings: TabletSettings
    ) -> [String] {
        let spec = tool.toolCode.flatMap { ToolCatalog.spec(forToolCode: $0) }
        let isMouse = tool.isMouse
        var lines: [String] = []
        func binding(_ name: String, _ value: ButtonBinding, _ slot: ToolSettings.ButtonSlot) {
            if value != ToolSettings.builtInBinding(slot, isMouse: isMouse) {
                lines.append(Self.item(name, value.displayLabel))
            }
        }
        // Leaves out what a mouse can inherit but never uses.
        if !isMouse {
            binding(Label.tip, t.tipBinding, .tip)
            binding(Label.eraser, t.eraserBinding, .eraser)
        }
        let count = ButtonsView.penButtonCount(tool: spec, device: nil)
        let buttons = [t.penButton1Binding, t.penButton2Binding, t.penButton3Binding, t.penButton4Binding, t.penButton5Binding]
        for n in 1...min(count, buttons.count) {
            binding(ButtonsView.penButtonLabel(n, count: count, isMouse: isMouse), buttons[n - 1], .button(n))
        }
        if !isMouse, t.pressureCurve != .linear {
            lines.append(Self.item(Label.pressureCurve, Self.curveName(t.pressureCurve)))
        }
        let thresholdDefault = ToolSettings.deviceDefaultPressureThreshold(prefix: deviceSettings.devicePrefix)
        if !isMouse, abs(t.pressureThreshold - thresholdDefault) >= 0.005 {
            lines.append(Self.item(Label.clickThreshold, PenFeelView.pressureThresholdLabel(t.pressureThreshold)))
        }
        if t.smoothingStrength > 0 {
            lines.append(Self.item(Label.steadiness, PenFeelView.steadinessLabel(t.smoothingStrength)))
        }
        if !isMouse, t.pressureSmoothingStrength > 0 {
            lines.append(Self.item(Label.pressureSmoothing, PenFeelView.pressureSmoothingLabel(t.pressureSmoothingStrength)))
        }
        if isMouse {
            if !t.mouseRelativeMovement { lines.append(Self.item(Label.relative, Self.onOff(false))) }
            if abs(t.mouseSpeed - 1) >= 0.005 { lines.append(Self.item(Label.cursorSpeed, Self.speed(t.mouseSpeed))) }
        }
        var pan: [String] = []
        if abs(t.panScrollSpeed - 1) >= 0.005 {
            pan.append(Self.speed(t.panScrollSpeed))
        }
        if t.panScrollReverse { pan.append(Label.reverse) }
        if t.panScrollMomentum { pan.append(Label.momentum) }
        if !pan.isEmpty {
            lines.append(Self.item(Label.panView, pan.joined(separator: Self.separator)))
        }
        if !isMouse, t.invertRotation { lines.append(Self.item(Label.invertRotation, Self.onOff(true))) }
        if !isMouse, t.relativeCursorMovement { lines.append(Self.item(Label.relative, Self.onOff(true))) }
        if t.doubleClickTravel != SettingKey.doubleClickTravel.defaultDouble {
            lines.append(Self.item(Label.doubleClick, PenFeelView.doubleClickLabel(t.doubleClickTravel)))
        }
        if !isMouse, t.tipUpAssistDelay != 0 {
            lines.append(Self.item(Label.tipUpAssist, PenFeelView.tipUpAssistLabel(t.tipUpAssistDelay)))
        }
        if !isMouse, t.dragThreshold != TouchdownGuard.defaultRadius {
            lines.append(Self.item(Label.dragThreshold, PenFeelView.dragThresholdLabel(t.dragThreshold)))
        }
        if !isMouse, !t.requireContact.isEmpty {
            lines.append(Self.item(Label.requireContact, Self.requireContactName(t.requireContact)))
        }
        return lines
    }
}

/// The backup tile's outline, which also clips its drag image.
private let backupTileShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

// MARK: - BackupFileDragSource

/// Drags the backup out as a file promise: Finder names the folder, then
/// this view writes the file there. The pasteboard carries the JSON too, for
/// apps that take data rather than files. It claims only left-button
/// events, leaving hover and Control-click to the tile underneath.
private struct BackupFileDragSource: NSViewRepresentable {
    let fileName: String
    let makeData: () -> Data?

    func makeNSView(context: Context) -> DragView { DragView() }

    func updateNSView(_ view: DragView, context: Context) {
        view.fileName = fileName
        view.makeData = makeData
    }

    final class DragView: NSView, NSDraggingSource, NSFilePromiseProviderDelegate {
        var fileName = ""
        var makeData: () -> Data? = { nil }
        private var mouseDownEvent: NSEvent?

        override func hitTest(_ point: NSPoint) -> NSView? {
            switch NSApp.currentEvent?.type {
            case .leftMouseDown, .leftMouseDragged, .leftMouseUp: return super.hitTest(point)
            default: return nil
            }
        }

        override func mouseDown(with event: NSEvent) { mouseDownEvent = event }

        override func mouseDragged(with event: NSEvent) {
            guard let start = mouseDownEvent else { return }
            let a = start.locationInWindow, b = event.locationInWindow
            guard hypot(b.x - a.x, b.y - a.y) >= 3, let data = makeData() else { return }
            mouseDownEvent = nil

            let provider = BackupPromiseProvider(fileType: UTType.json.identifier, delegate: self)
            provider.data = data
            provider.fileName = fileName
            let item = NSDraggingItem(pasteboardWriter: provider)
            item.setDraggingFrame(bounds, contents: snapshot())
            beginDraggingSession(with: [item], event: start, source: self)
        }

        override func mouseUp(with event: NSEvent) { mouseDownEvent = nil }

        /// The tile as drawn, as SwiftUI's drag showed it. Clipped to the
        /// tile's outline: the window behind its corners is opaque.
        private func snapshot() -> NSImage {
            guard let content = window?.contentView,
                  let rep = content.bitmapImageRepForCachingDisplay(in: convert(bounds, to: content))
            else { return NSWorkspace.shared.icon(for: .json) }
            content.cacheDisplay(in: convert(bounds, to: content), to: rep)
            // Drawn whenever the drag needs it, on whichever thread that is.
            nonisolated(unsafe) let picture = rep
            return NSImage(size: bounds.size, flipped: false) { @Sendable rect in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                context.addPath(backupTileShape.path(in: rect).cgPath)
                context.clip()
                picture.draw(in: rect)
                return true
            }
        }

        nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }

        // macOS can ask for all three off the main thread, whatever AppKit's
        // header says: it does when an app loads the drop as an item provider.

        nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
            (provider as? BackupPromiseProvider)?.fileName ?? "MockTab.json"
        }

        /// Off the main thread, since the folder can be on a slow drive.
        nonisolated func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { ConfigurationFilePanel.writes }

        nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
            do {
                try ((provider as? BackupPromiseProvider)?.data ?? Data()).write(to: url)
                completionHandler(nil)
            } catch {
                completionHandler(error)
            }
        }
    }

    /// Adds the JSON itself beside the promise, and a mark that says the drag
    /// came from MockTab. Set up before the drag begins and only read after.
    final class BackupPromiseProvider: NSFilePromiseProvider {
        var data = Data()
        var fileName = ""
        private static let json = NSPasteboard.PasteboardType(UTType.json.identifier)
        private static let mark = NSPasteboard.PasteboardType("com.cyzor.mocktab.exported-configuration")

        /// Whether the drag in progress is a configuration on its way out.
        static var isBeingDragged: Bool { NSPasteboard(name: .drag).types?.contains(mark) == true }

        override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
            super.writableTypes(for: pasteboard) + [Self.json, Self.mark]
        }

        override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
            switch type {
            case Self.json: return data
            case Self.mark: return ""
            default: return super.pasteboardPropertyList(forType: type)
            }
        }
    }
}

/// Accepts a single backup file. With several, the tile doesn't light up,
/// the files return to where they came from, and a line says why, rather
/// than one of them being picked silently.
private struct SingleBackupDrop: DropDelegate {
    @Binding var isTargeted: Bool
    let onRejectMany: () -> Void
    let onUnreadable: (String) -> Void
    let onData: (Data) -> Void

    /// Counted from the drag pasteboard, since asking for item providers
    /// mid-drag reads MockTab's own file promise, and macOS 27 cancels the drag.
    private var itemCount: Int { NSPasteboard(name: .drag).pasteboardItems?.count ?? 0 }

    /// Several files still pass here, since SwiftUI skips `dropEntered` for
    /// a refused drag and the line would never show; `dropUpdated` refuses them.
    /// A configuration being dragged out is refused here, so letting go too
    /// soon cancels the drag instead of offering to import it.
    func validateDrop(info: DropInfo) -> Bool {
        !BackupFileDragSource.BackupPromiseProvider.isBeingDragged && info.hasItemsConforming(to: [.json])
    }

    func dropEntered(info: DropInfo) {
        isTargeted = itemCount == 1
        if itemCount > 1 { onRejectMany() }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: itemCount == 1 ? .copy : .forbidden)
    }

    func dropExited(info: DropInfo) { isTargeted = false }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        let providers = info.itemProviders(for: [.json])
        guard providers.count == 1, let provider = providers.first else { return false }
        let turn = ConfigurationFilePanel.beginImport()
        provider.loadDataRepresentation(forTypeIdentifier: UTType.json.identifier) { data, error in
            let problem = error?.localizedDescription
            DispatchQueue.main.async {
                guard ConfigurationFilePanel.isLatestImport(turn) else { return }
                if let data { onData(data) } else { onUnreadable(problem ?? ConfigurationImport.message(.damaged)) }
            }
        }
        return true
    }
}

/// Loads each offline tablet's settings once, when first asked. A class, so
/// filling it during a render changes no view state.
@MainActor private final class OfflineSettings {
    private var byID: [String: TabletSettings] = [:]

    func settings(for tablet: DeviceRegistry.KnownTablet) -> TabletSettings {
        if let s = byID[tablet.id] { return s }
        let s = TabletSettings(instanceKey: tablet.instanceKey)
        byID[tablet.id] = s
        return s
    }
}
