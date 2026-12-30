// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Shared building blocks for the settings panes: the standard pane
// scaffold, section headers, toggle/slider row shapes, undo-recording
// bindings, and battery indicator mapping.

import SwiftUI
import TabletKit

// MARK: - Undo-recording bindings

extension TabletSettings {
    /// Creates a binding that registers an undo entry for each change.
    ///
    /// `returning: false` marks a setting every profile shares; see `record`.
    /// For bindings that mutate a `ToolSettings`, pass `toolOwned: true`
    /// so `objectWillChange` propagates — tool mutations don't reach
    /// `settings.objectWillChange` automatically.
    func recordingBinding<T: Sendable>(
        _ name: String,
        toolOwned: Bool = false,
        returning: Bool = true,
        get: @escaping @MainActor @Sendable () -> T,
        set: @escaping @MainActor @Sendable (T) -> Void
    ) -> Binding<T> {
        Binding(
            get: { MainActor.assumeIsolated { get() } },
            set: { newValue in
                MainActor.assumeIsolated {
                    let oldValue = get()
                    self.applyRecordedChange(name, value: newValue, undoTo: oldValue, toolOwned: toolOwned, returning: returning, set: set)
                }
            }
        )
    }

    /// Equatable overload — skips the write and the undo registration when
    /// the value didn't change (sliders and pickers re-set freely).
    /// `undoGet` reads the stored value when `get` shows a stand-in for it,
    /// so undo restores what was stored rather than the stand-in.
    func recordingBinding<T: Equatable & Sendable>(
        _ name: String,
        toolOwned: Bool = false,
        returning: Bool = true,
        get: @escaping @MainActor @Sendable () -> T,
        undoGet: (@MainActor @Sendable () -> T)? = nil,
        set: @escaping @MainActor @Sendable (T) -> Void
    ) -> Binding<T> {
        Binding(
            get: { MainActor.assumeIsolated { get() } },
            set: { newValue in
                MainActor.assumeIsolated {
                    guard newValue != get() else { return }
                    let oldValue = undoGet?() ?? get()
                    self.applyRecordedChange(name, value: newValue, undoTo: oldValue, toolOwned: toolOwned, returning: returning, set: set)
                }
            }
        )
    }

    /// Self-recursive so every `recordingBinding` change also redoes: each
    /// invocation (by the initial edit, by Undo, or by Redo) applies its
    /// value and re-registers itself with the two values swapped — same
    /// shape as `recordToggle`, just also handling the `toolOwned`
    /// `objectWillChange` propagation `recordingBinding` needs.
    private func applyRecordedChange<T>(
        _ name: String, value: T, undoTo oldValue: T, toolOwned: Bool, returning: Bool,
        set: @escaping @MainActor @Sendable (T) -> Void
    ) {
        set(value)
        if toolOwned { self.objectWillChange.send() }
        self.record(name, returning: returning) { [weak self] in
            self?.applyRecordedChange(name, value: oldValue, undoTo: value, toolOwned: toolOwned, returning: returning, set: set)
        }
    }
}

// MARK: - SettingsPane

/// Standard scaffold for Form-based settings panes: optional app-override
/// chip bar on top, a grouped Form, and the live device status bar pinned
/// beneath.
struct SettingsPane<Content: View>: View {
    @ObservedObject var settings: TabletSettings
    @ObservedObject var tabletManager: TabletManager
    @ObservedObject var registry: DeviceRegistry
    var instanceKey: DeviceInstanceKey?
    /// The pen or mouse this window is for; nil in a tablet's window.
    var shownTool: DeviceRegistry.KnownTool?
    var overrideKeys: Set<String>?
    /// Restores this pane's fields to their shipped defaults on the Global
    /// layer. Passed through to `AppOverrideBar`'s Global chip context menu;
    /// nil panes get no "Reset to Defaults" entry. Per-app-override resets
    /// don't need this — they reuse `settings.removeAppOverride(keyScope:)`.
    var onResetToDefaults: (() -> Void)?
    var onResetAppOverride: ((String) -> Void)?
    @ViewBuilder let content: () -> Content

    init(settings: TabletSettings,
         tabletManager: TabletManager,
         registry: DeviceRegistry,
         instanceKey: DeviceInstanceKey?,
         shownTool: DeviceRegistry.KnownTool? = nil,
         overrideKeys: Set<String>? = nil,
         onResetToDefaults: (() -> Void)? = nil,
         onResetAppOverride: ((String) -> Void)? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.settings = settings
        self.tabletManager = tabletManager
        self.registry = registry
        self.instanceKey = instanceKey
        self.shownTool = shownTool
        self.overrideKeys = overrideKeys
        self.onResetToDefaults = onResetToDefaults
        self.onResetAppOverride = onResetAppOverride
        self.content = content
    }

    var body: some View {
        let _ = BodyCounter.note("SettingsPane")
        PaneShell(
            settings: settings, tabletManager: tabletManager, registry: registry,
            instanceKey: instanceKey, shownTool: shownTool, overrideKeys: overrideKeys,
            onResetToDefaults: onResetToDefaults,
            onResetAppOverride: onResetAppOverride
        ) {
            ScrollViewReader { proxy in
                Form {
                    PermissionBannerSection(needs: tabletManager.permissionNeeds)
                    content()
                }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    .environment(\.scrollPaneTo, ScrollPaneAction { id in
                        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    })
            }
        }
    }
}

// MARK: - PaneShell

/// Every pane's frame: the app-override chip bar or a divider on top, the
/// pane's body, and the live device status bar pinned beneath.
struct PaneShell<Content: View>: View {
    @ObservedObject var settings: TabletSettings
    @ObservedObject var tabletManager: TabletManager
    @ObservedObject var registry: DeviceRegistry
    var instanceKey: DeviceInstanceKey?
    var shownTool: DeviceRegistry.KnownTool? = nil
    var overrideKeys: Set<String>? = nil
    var onResetToDefaults: (() -> Void)? = nil
    var onResetAppOverride: ((String) -> Void)? = nil
    @ViewBuilder let content: () -> Content

    /// Removes apps from the Quick Keys or remote shown in this window too.
    private func removeFromCompanion(_ ids: [String], all: Bool) {
        guard let pid = instanceKey?.productID else { return }
        // One from an earlier session has saved settings before it connects.
        tabletManager.ensureCompanionStubs(forOwnerProductID: pid)
        guard let companionPID = ButtonsView.companionProductID(forProductID: pid, in: tabletManager),
              let companion = tabletManager.contexts[companionPID]?.settings else { return }
        settings.removeFromCompanion(companion, ids, all: all) {
            DeviceCompanions.canPair(companionPID, withTablet: $0)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let overrideKeys {
                AppOverrideBar(
                    settings: settings, domainKeys: overrideKeys,
                    productID: instanceKey?.productID,
                    shownTool: shownTool.map(settings.toolSettings(for:)),
                    onResetToDefaults: onResetToDefaults,
                    onResetAppOverride: onResetAppOverride,
                    onAppsRemoved: removeFromCompanion)
            } else {
                // Keeps content from scrolling under the toolbar, so every
                // pane's toolbar stays solid.
                Divider()
            }
            content()
            DeviceStatusBar(
                settings: settings, tabletManager: tabletManager, registry: registry,
                instanceKey: instanceKey, showsToolInUse: shownTool == nil)
            .layoutPriority(1)
        }
    }
}

// MARK: - Section headings

/// The one style for a section's heading, in every pane.
struct SectionHeading: View {
    private let title: Text

    init(_ title: LocalizedStringKey) { self.title = Text(title) }
    @_disfavoredOverload init(_ title: String) { self.title = Text(verbatim: title) }

    var body: some View { title.appFont(.headline) }
}

@MainActor
extension Section where Parent == SectionHeading, Content: View, Footer == EmptyView {
    /// Use in place of `Section("…")`, whose heading is plain and ignores the Text Size setting.
    init(heading: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { SectionHeading(heading) })
    }

    @_disfavoredOverload init(heading: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { SectionHeading(heading) })
    }
}

/// Section header: the heading with a live device or pen name beneath. The
/// name covers the sections after it too, until another name appears.
struct PaneSectionHeader<Subtitle: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let subtitle: () -> Subtitle

    init(_ title: LocalizedStringKey, @ViewBuilder subtitle: @escaping () -> Subtitle) {
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionHeading(title)
            subtitle()
        }
    }
}

// MARK: - DescribedToggle

/// Settings row: toggle whose label is a title with a secondary
/// description line beneath — the standard MockTab toggle shape.
/// VoiceOver hears the title as the switch's name, then the description in
/// plain words and the tooltip as its hint.
struct DescribedToggle: View {
    let title: LocalizedStringKey
    @Binding var isOn: Bool
    let description: Text
    /// The description without icons, which VoiceOver would name aloud.
    let spokenDescription: Text
    let help: LocalizedStringKey?

    init(_ title: LocalizedStringKey, isOn: Binding<Bool>,
         description: LocalizedStringKey, help: LocalizedStringKey? = nil) {
        self.title = title
        self._isOn = isOn
        self.description = Text(description)
        self.spokenDescription = Text(description)
        self.help = help
    }

    /// A "Current: <icon> State." line; VoiceOver hears only the state.
    init(_ title: LocalizedStringKey, isOn: Binding<Bool>,
         currentIcon: String, current: LocalizedStringKey,
         help: LocalizedStringKey? = nil) {
        self.title = title
        self._isOn = isOn
        self.description = Text("Current: ") + Text(Image(systemName: currentIcon)) + Text(current)
        self.spokenDescription = Text(current)
        self.help = help
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .appFont(.subheadline)
                description
                    .appFont(.settingsLabel)
                    .foregroundStyle(.secondary)
            }
        }
        // A stacked label leaves the switch unnamed for VoiceOver.
        .accessibilityLabel(Text(title))
        .help(help ?? "")
        // After `.help`, which would otherwise replace the hint.
        .accessibilityHint(help.map { spokenDescription + Text(verbatim: " ") + Text($0) } ?? spokenDescription)
    }
}

// MARK: - SettingSliderRow

/// Settings row: label with trailing value readout above a slider,
/// optionally followed by a secondary caption line.
struct SettingSliderRow: View {
    let label: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double?
    let valueText: String
    /// The value as VoiceOver reads it, for readouts with symbols like "×".
    var spokenValue: String?
    var caption: LocalizedStringKey?

    init(_ label: LocalizedStringKey,
         value: Binding<Double>,
         in range: ClosedRange<Double>,
         step: Double? = nil,
         valueText: String,
         spokenValue: String? = nil,
         caption: LocalizedStringKey? = nil) {
        self.label = label
        self._value = value
        self.range = range
        self.step = step
        self.valueText = valueText
        self.spokenValue = spokenValue
        self.caption = caption
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .appFont(.subheadline)
                Spacer()
                Text(verbatim: valueText)
                    .appFont(.settingsLabel)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    // The slider already speaks the value in words.
                    .accessibilityHidden(spokenValue != nil)
            }
            Group {
                if let step {
                    Slider(value: $value, in: range, step: step)
                } else {
                    Slider(value: $value, in: range)
                }
            }
            .labelsHidden()
            .accessibilityLabel(Text(label))
            .accessibilityValue(spokenValue ?? valueText)
            if let caption {
                Text(caption)
                    .appFont(.settingsLabel)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - BatteryIndicator

/// Percent → SF Symbol / tint mapping shared by the device status bar and
/// the Info pane's status table. The `battery.25`-style names are the
/// macOS 13 spellings; the `…percent` names start in macOS 14.
enum BatteryIndicator {
    static func symbolName(pct: Int, charging: Bool) -> String {
        guard !charging else { return "battery.100.bolt" }
        switch pct {
        case 0..<13: return "battery.0"
        case 13..<38: return "battery.25"
        case 38..<63: return "battery.50"
        case 63..<88: return "battery.75"
        default: return "battery.100"
        }
    }

    /// `healthy` is the tint above 50%: the slim status bar stays neutral
    /// (`.secondary`); the Info table affirms with `.green`.
    static func tint(pct: Int, charging: Bool, healthy: Color) -> Color {
        if charging { return .green }
        if pct < 20 { return .red }
        if pct < 50 { return .orange }
        return healthy
    }
}

/// Finder-style rename affordance: a snug text-background fill and a focus
/// ring drawn *outside* the field's layout bounds (negative insets), so the
/// ring overlaps neighboring whitespace instead of pushing the row apart.
extension View {
    func renameFieldRing() -> some View {
        self
            .background(
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(nsColor: .textBackgroundColor))
                    .padding(.horizontal, -4)
                    .padding(.vertical, -1))
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(
                        Color(nsColor: .keyboardFocusIndicatorColor),
                        lineWidth: 2)
                    .padding(.horizontal, -4)
                    .padding(.vertical, -1))
    }
}

extension View {
    /// Installs a row's hit-test shape and gestures once, and masks the gestures
    /// off while `active` is false.
    ///
    /// For rows that turn into a rename field in place. Row-wide gestures left
    /// live during an edit take the clicks the field needs — it never becomes
    /// first responder, and a selection tap commits the rename on the very
    /// click meant to place the cursor. Masking to `.subviews` lets the field's
    /// own handling through while the row's stays off.
    ///
    /// Masked rather than conditionally attached so the row keeps one view
    /// identity: an `if` between two modifier chains rebuilds the whole row
    /// subtree every time editing starts or stops, resetting any state in it.
    /// The shape stays installed throughout; it is the gestures, not the
    /// shape, that a subview loses clicks to.
    func rowTapHandling<Modified: View>(
        active: Bool,
        _ gestures: (AnyView, GestureMask) -> Modified
    ) -> Modified {
        gestures(AnyView(self.contentShape(Rectangle())), active ? .all : .subviews)
    }
}

/// The trailing "…" flyout on list rows, shared so the Devices and Profiles
/// panes look and hit-test identically.
struct RowActionsMenu<Content: View>: View {
    let accessibilityLabel: LocalizedStringKey
    /// The row's name, so VoiceOver can tell one row's menu from the next.
    var subject: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu {
            content()
        } label: {
            // Titled, or the menu takes the symbol's own description
            // ("More") as its name.
            Label {
                Text(accessibilityLabel) + Text(verbatim: subject.map { ", \($0)" } ?? "")
            } icon: {
                Image(systemName: "ellipsis")
            }
            .labelStyle(.iconOnly)
            .appFont(.settingsBadge)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 24)
    }
}

/// Turns off AutoFill in every MockTab window. MockTab's fields hold names,
/// numbers, and URLs, with nothing to fill, and the first field focused
/// after launch would flash an empty AutoFill panel beside it; no text-field
/// setting stops that. With AppKit's AutoFill heuristics off, focus starts
/// neither the panel nor its helper process. Called once at launch.
@MainActor
func suppressAutoFillPanel() {
    UserDefaults.standard.register(defaults: ["NSAutoFillHeuristicsEnabled": false])
}

/// Selects the whole contents of the rename field that just took focus, so
/// typing replaces the old name instead of appending to it.
///
/// Setting `@FocusState` only *requests* focus; SwiftUI installs the field
/// editor as first responder on a later runloop turn, and how many turns that
/// takes is not contractual — a single `DispatchQueue.main.async` hop used to
/// land after it, and no longer reliably does. So poll a few turns and stop at
/// the first one where a text-editing responder is actually present.
///
/// "Present" has to mean *the new field's*. When one rename is already open
/// and another begins, the outgoing field's editor is still first responder on
/// the first poll; accepting any editor selected the old field's text and
/// stopped. A window shares one field editor between all its fields, so the
/// editor object can't tell them apart — its delegate, the `NSTextField` being
/// edited, can. Capture that at the start and wait for it to change.
///
/// Only the key window is consulted: with one settings window per device open,
/// a main-window fallback could select-all in some other window's text view.
/// If the window is not key yet on this turn, the next poll catches it.
@MainActor
func selectAllInFocusedRenameField() {
    selectAllInRenameField(attemptsRemaining: 12, previousField: currentlyEditedField())
}

@MainActor
private func currentlyEditedField() -> AnyObject? {
    (NSApp.keyWindow?.firstResponder as? NSTextView)?.delegate
}

@MainActor
private func selectAllInRenameField(attemptsRemaining: Int, previousField: AnyObject?) {
    let responder = NSApp.keyWindow?.firstResponder
    let isEditor = responder is NSText || responder is NSTextView
    let field = (responder as? NSTextView)?.delegate
    let moved = previousField == nil || field !== previousField
    guard isEditor, moved, let responder else {
        guard attemptsRemaining > 0 else { return }
        DispatchQueue.main.async {
            selectAllInRenameField(attemptsRemaining: attemptsRemaining - 1, previousField: previousField)
        }
        return
    }
    responder.tryToPerform(#selector(NSText.selectAll(_:)), with: nil)
}

// MARK: - Window minimum width

private struct ReportPaneMinimumWidthKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable (CGFloat) -> Void = { _ in }
}

extension EnvironmentValues {
    /// Raises the settings window's minimum width. Each tab sets its own.
    var reportPaneMinimumWidth: @MainActor @Sendable (CGFloat) -> Void {
        get { self[ReportPaneMinimumWidthKey.self] }
        set { self[ReportPaneMinimumWidthKey.self] = newValue }
    }
}

extension View {
    /// Keeps the settings window at least wide enough for this view at its
    /// ideal width. A grouped Form lets wide rows overflow and clip rather
    /// than passing their minimum width on to the window.
    func keepsWindowWideEnough() -> some View { modifier(WindowWidthFloor()) }
}

private struct WindowWidthFloor: ViewModifier {
    @Environment(\.reportPaneMinimumWidth) private var report

    /// A grouped Form's inset on each side. Read from the layout, it drops
    /// to zero once the content overflows, so it's fixed here.
    private static let formMargin: CGFloat = 30

    func body(content: Content) -> some View {
        // Held at its ideal width and measured in place; the window's
        // minimum then keeps that width on screen.
        content
            .fixedSize(horizontal: true, vertical: false)
            .background(GeometryReader { geometry in
                let needed = geometry.size.width + 2 * Self.formMargin
                Color.clear
                    .onAppear { report(needed) }
                    .onChange(of: needed) { report($0) }
            })
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Scrolls the pane's form to the row with this ID, for a diagram click
/// whose row is out of view. Always equal, so a pane redraw doesn't count as
/// a change for the diagram; the proxy it wraps lasts as long as the pane.
struct ScrollPaneAction: Equatable {
    let scroll: (AnyHashable) -> Void
    func callAsFunction(_ id: AnyHashable) { scroll(id) }
    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

extension EnvironmentValues {
    @Entry var scrollPaneTo = ScrollPaneAction { _ in }
}
