// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import TabletKit

// MARK: - StatusCaptionLabel

/// A compact caption line: green/gray presence dot plus a name.  Shared
/// shape behind `DeviceNameLabel` and `ToolNameLabel`.
private struct StatusCaptionLabel: View {
    let name: String
    let isLive: Bool
    /// A quiet note after the name, such as a pen this tablet doesn't support.
    var note: String? = nil
    /// Says what a gray dot means, to VoiceOver and in a tooltip, never on screen.
    var awayText: String? = nil

    @Environment(\.accessibilityDifferentiateWithoutColor)
    private var differentiateWithoutColor

    var body: some View {
        HStack(spacing: 5) {
            statusDot
            Text(name)
                .appFont(.settingsLabel)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let note {
                Text(note)
                    .appFont(.settingsLabel)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isLive ? "" : awayText ?? "")
        .help(isLive ? "" : awayText ?? "")
        // The whole line takes a right-click, not only the name.
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var statusDot: some View {
        if differentiateWithoutColor {
            // Filled-vs-hollow glyph conveys state without color for users
            // who can't reliably distinguish the green/gray fill.
            Image(systemName: isLive ? "circle.fill" : "circle")
                .font(.system(size: 6))
                .foregroundStyle(isLive ? Color.green : Color.secondary.opacity(0.5))
                .accessibilityHidden(true)
        } else {
            Circle()
                .fill(isLive ? Color.green : Color.secondary.opacity(0.5))
                .frame(width: 6, height: 6)
        }
    }
}

// MARK: - DeviceNameLabel

/// A compact caption line showing a specific device's user-assigned nickname
/// plus a green/gray presence dot.  Pass the window's `instanceKey` so the
/// label reflects that unit rather than whichever device is globally active.
/// It names the device even while it's away, since its settings still show.
struct DeviceNameLabel: View {
    @ObservedObject var tabletManager: TabletManager
    @ObservedObject var registry:      DeviceRegistry
    var instanceKey: DeviceInstanceKey?

    var body: some View {
        let _ = BodyCounter.note("DeviceName")
        StatusCaptionLabel(
            name: displayName, isLive: isConnected,
            note: instanceKey == nil || isConnected ? nil : String(
                localized: "Not connected", comment: "Connection status when this window's tablet is disconnected"))
            .contextMenu {
                Button("Show in New Window") {
                    if let instanceKey { SettingsWindowManager.shared.openNewWindow(forInstanceKey: instanceKey) }
                }
                .disabled(!hasOwnWindow)
            }
    }

    /// A puck or remote shown in its tablet's window has none of its own.
    private var hasOwnWindow: Bool {
        guard let instanceKey else { return false }
        return !DeviceCompanions.isConnectedCompanion(
            productID: instanceKey.productID, connectedProductIDs: tabletManager.connectedProductIDs)
            && !tabletManager.isDongleRawProductID(instanceKey.productID)
    }

    private var context: DeviceContext? {
        tabletManager.context(forKey: instanceKey)
    }

    private var isConnected: Bool {
        context?.isConnected == true
    }

    private var displayName: String {
        guard let key = instanceKey else {
            return String(localized: "No device connected", comment: "Device name label when no tablet has been connected yet")
        }
        if let t = registry.row(forKey: context?.instanceKey ?? key) { return t.nickname }
        return TabletManager.deviceName(forProductID: key.productID)
    }
}

// MARK: - ToolNameLabel

/// A compact caption line showing a device's active tool nickname plus a
/// green/gray proximity dot.  Pass the window's `instanceKey` so the label
/// reflects that unit's in-proximity tool rather than the globally active one.
struct ToolNameLabel: View {
    @ObservedObject var tabletManager: TabletManager
    @ObservedObject var registry:      DeviceRegistry
    var instanceKey: DeviceInstanceKey?
    /// The tool whose settings the pane shows, named even while it's away.
    var shownToolID: String? = nil
    /// The pen or mouse this window is for, named whatever is in use.
    var shownTool: DeviceRegistry.KnownTool? = nil
    @Environment(\.showTool) private var showTool

    var body: some View {
        let _ = BodyCounter.note("ToolName")
        StatusCaptionLabel(
            name: displayName, isLive: isLive, note: supportNote,
            awayText: shownToolID == nil ? nil : String(
                localized: "Not nearby", comment: "Spoken and tooltip text for a pen whose settings show while it's away"))
        .contextMenu { ShowToolMenu(registry: registry, instanceKey: instanceKey, shownTool: shownTool, showTool: showTool) }
    }

    private var context: DeviceContext? {
        tabletManager.context(forKey: instanceKey)
    }

    private var isLive: Bool {
        shownTool.map { context?.isInUse($0) == true } ?? (context?.activeToolID != nil)
    }

    private var supportNote: String? {
        if let shownTool {
            return instanceKey.map { DeviceRegistry.catalogExcludes(toolCode: shownTool.toolCode, productID: $0.productID) } == true
                ? Self.unsupportedNote : nil
        }
        guard let context, context.activeToolID != nil,
              DeviceRegistry.catalogExcludes(toolCode: context.activeToolCode, productID: context.productID)
        else { return nil }
        return Self.unsupportedNote
    }

    /// Shared with the Devices pane's tool rows.
    static var unsupportedNote: String {
        String(
            localized: "Not supported on this tablet",
            comment: "Note after a pen's name when it doesn't work with the tablet")
    }

    private var displayName: String {
        if let shownTool { return shownTool.nickname }
        guard let toolID = context?.activeToolID ?? shownToolID else {
            return String(localized: "No pen nearby", comment: "Pen name label when no pen is near the tablet")
        }
        // `knownTools` holds the tablet the UI loaded last, which needn't be
        // this window's while it's disconnected.
        if let t = registry.knownTools.first(where: { $0.id == toolID })
            ?? registry.allKnownTools.first(where: { $0.id == toolID })
        { return t.nickname }
        return toolID
    }
}

/// The tablet's pens and mice, each opening its own window. A pen's own window
/// grays out that pen.
private struct ShowToolMenu: View {
    @ObservedObject var registry: DeviceRegistry
    let instanceKey: DeviceInstanceKey?
    let shownTool: DeviceRegistry.KnownTool?
    let showTool: (DeviceRegistry.KnownTool, DeviceInstanceKey) -> Void

    var body: some View {
        let tools = instanceKey.map { DeviceRegistry.foldingErasers(registry.tools(for: $0)) } ?? []
        Menu("Show Settings") {
            if let instanceKey {
                ForEach(tools) { tool in
                    Button(registry.distinctName(of: tool, for: instanceKey)) { showTool(tool, instanceKey) }
                        .disabled(shownTool.map { DeviceRegistry.settingsID(of: $0.id) } == DeviceRegistry.settingsID(of: tool.id))
                }
            }
        }
        .disabled(tools.isEmpty)
    }
}

private struct ShowToolKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable (DeviceRegistry.KnownTool, DeviceInstanceKey) -> Void = { _, _ in }
}

extension EnvironmentValues {
    /// Opens a pen or mouse of a tablet in its own window, beside this one.
    var showTool: @MainActor @Sendable (DeviceRegistry.KnownTool, DeviceInstanceKey) -> Void {
        get { self[ShowToolKey.self] }
        set { self[ShowToolKey.self] = newValue }
    }
}

extension DeviceContext {
    /// Whether either end of `tool` is the one in range.
    func isInUse(_ tool: DeviceRegistry.KnownTool) -> Bool {
        activeToolID.map(DeviceRegistry.settingsID(of:)) == DeviceRegistry.settingsID(of: tool.id)
    }
}

// MARK: - DeviceStatusBar

/// Slim sticky footer showing live device context: tablet name, connection
/// type, battery (Bluetooth or wireless kit), last-seen tool, and active app
/// override.
/// All data is sourced from the device context bound to this window's unit.
struct DeviceStatusBar: View {
    @ObservedObject var settings:      TabletSettings
    @ObservedObject var tabletManager: TabletManager
    @ObservedObject var registry:      DeviceRegistry
    let instanceKey: DeviceInstanceKey?
    /// False in a pen's own window, where another pen's name would mislead.
    var showsToolInUse = true

    var body: some View {
        let _ = BodyCounter.note("StatusBar")
        VStack(spacing: 0) {
            Divider()
            if let message = context?.connectionErrorMessage {
                connectionErrorBar(message)
                Divider()
            }
            HStack(spacing: 0) {
                statusItem(symbol: "rectangle",              text: tabletName, isName: true)
                Divider().frame(height: 12)
                statusItem(symbol: connectionSymbol,         text: connectionLabel)
                if let (sym, label) = batteryItem {
                    Divider().frame(height: 12)
                    statusItem(symbol: sym, text: label, tint: batteryTint)
                } else if awaitingRemote {
                    Divider().frame(height: 12)
                    statusItem(
                        symbol: "hourglass",
                        text: String(
                            localized: "Awaiting response from remote",
                            comment: "Status bar: ExpressKey Remote receiver is connected but the remote hasn't sent anything yet"))
                }
                if let (sym, label) = companionBatteryItem {
                    Divider().frame(height: 12)
                    statusItem(symbol: sym, text: label, tint: companionBatteryTint)
                }
                // Remotes and Quick Keys have no pen.
                if !isAuxOnly, showsToolInUse {
                    Divider().frame(height: 12)
                    statusItem(symbol: "pencil.tip.crop.circle", text: toolName, isName: true)
                }
                if let appName = activeAppName {
                    Divider().frame(height: 12)
                    statusItem(symbol: "app.badge.checkmark", text: appName)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
    }

    // MARK: - Sub-views

    /// Shown instead of the usual neutral status row when `IOHIDDeviceOpen`
    /// failed — see `DeviceContext.connectionErrorMessage`'s doc comment.
    /// Distinct styling (not just another `statusItem`) because this is the
    /// one state in this bar that means "the device is not actually working
    /// right now," not routine connection/battery/tool info.
    @ViewBuilder
    private func connectionErrorBar(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(message)
                .appFont(.settingsLabel)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    /// Names are user-typed and can be any length: they truncate first, so
    /// connection and battery stay readable.
    private func statusItem(
        symbol: String, text: String, tint: Color = .secondary, isName: Bool = false
    ) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .appFont(.settingsBadge)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .appFont(.settingsLabel)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .layoutPriority(isName ? 0 : 1)
    }

    // MARK: - Computed values

    private var context: DeviceContext? {
        tabletManager.context(forKey: instanceKey)
    }

    private var tabletName: String {
        guard let context = context, context.isConnected else {
            // Name the window's own tablet even while it's away, so the bar
            // says whose window this is.
            guard let key = instanceKey else {
                return String(localized: "No device", comment: "Device name in status bar when no tablet is connected")
            }
            if let t = registry.row(forKey: key) { return t.nickname }
            return TabletManager.deviceName(forProductID: key.productID)
        }
        if let t = registry.row(forKey: context.instanceKey) { return t.nickname }
        return TabletManager.deviceName(forProductID: context.productID)
    }

    /// Another connected tablet, while this window's isn't. Its input
    /// doesn't reach this window's settings.
    private var otherTabletInUse: DeviceContext? {
        guard instanceKey != nil, context?.isConnected != true,
            let active = tabletManager.activeContext, active.isConnected, active !== context
        else { return nil }
        return active
    }

    private var connectionSymbol: String {
        guard let context = context else { return "cable.connector.horizontal" }
        if context.isOnWirelessKit { return "mediastick" }
        let t = context.transport.lowercased()
        if t.contains("bluetooth") { return "wave.3.right" }
        return "cable.connector.horizontal"
    }

    private var connectionLabel: String {
        guard let context = context, context.isConnected else {
            return String(localized: "Not connected", comment: "Connection status when this window's tablet is disconnected")
        }
        return context.connectionName
    }

    private var batteryItem: (String, String)? {
        guard let context = context else { return nil }
        if context.isAsleepOnWirelessKit {
            return ("moon.zzz", String(localized: "Asleep", comment: "Driver status value — a wireless tablet is asleep"))
        }
        if context.awaitingBatteryReading {
            return (
                BatteryIndicator.symbolName(pct: 100, charging: false),
                String(localized: "Checking…", comment: "Battery value while a wireless tablet's level settles after it links"))
        }
        guard let pct = context.batteryPercent else {
            guard context.batteryCharging else { return nil }
            return (
                BatteryIndicator.symbolName(pct: 100, charging: true),
                String(
                    localized: "Charging",
                    comment: "Status bar and Info battery value while a tablet charges and doesn't report its level"))
        }
        // Charging is conveyed by the bolt variant of the battery symbol —
        // no literal glyph in the text label.
        let sym = BatteryIndicator.symbolName(pct: pct, charging: context.batteryCharging)
        return (sym, pct.formatted(.percent))
    }

    /// The receiver lists an enrolled remote whether or not it's reachable,
    /// and a live remote stays silent until a key is pressed. Its first report
    /// carries the battery level, so no battery yet means not heard from.
    private var awaitingRemote: Bool {
        guard let context, context.isConnected, context.batteryPercent == nil else { return false }
        return WacomDeviceRegistry.spec(for: context.productID)?.format == .expressKeyRemote
    }

    private var isAuxOnly: Bool {
        instanceKey.flatMap { TabletManager.staticSpec(forProductID: $0.productID) }?.isAuxOnly == true
    }

    private var batteryTint: Color {
        guard let context = context else { return .secondary }
        if context.isAsleepOnWirelessKit { return .secondary }
        guard let pct = context.batteryPercent else { return context.batteryCharging ? .green : .secondary }
        // Neutral when healthy — the slim footer shouldn't draw the eye.
        return BatteryIndicator.tint(pct: pct, charging: context.batteryCharging, healthy: .secondary)
    }

    /// PID of a connected aux-only companion peripheral (currently only the
    /// Xencelabs Quick Keys puck/dongle) — same resolution `ButtonsView`
    /// uses for its companion section, kept independent here rather than
    /// shared, since this view has no other companion state to coordinate.
    private var companionProductID: Int? {
        guard let key = instanceKey else { return nil }
        return DeviceCompanions.connectedCompanion(
            forProductID: key.productID, connectedProductIDs: tabletManager.connectedProductIDs)
    }

    private var companionContext: DeviceContext? {
        companionProductID.flatMap { tabletManager.contexts[$0] }
    }

    /// A second, compact battery item for the companion, appended after the
    /// tablet's own — shown only once a connected companion has actually
    /// reported a level, so the bar stays unchanged when none is present.
    private var companionBatteryItem: (String, String)? {
        guard let pct = companionContext?.batteryPercent else { return nil }
        let sym = BatteryIndicator.symbolName(pct: pct, charging: companionContext?.batteryCharging == true)
        return (sym, pct.formatted(.percent))
    }

    private var companionBatteryTint: Color {
        guard let pct = companionContext?.batteryPercent else { return .secondary }
        return BatteryIndicator.tint(
            pct: pct, charging: companionContext?.batteryCharging == true, healthy: .secondary)
    }

    private var toolName: String {
        if let other = otherTabletInUse {
            let name = registry.row(forKey: other.instanceKey)?.nickname
                ?? TabletManager.deviceName(forProductID: other.productID)
            return String(localized: "\(name) in use", comment: "Status bar tool slot when another tablet, not this window's, is connected and in use")
        }
        if let context = context, let toolID = context.activeToolID {
            // Same lookup as `ToolNameLabel`: `knownTools` may hold another tablet.
            let name = (registry.knownTools.first(where: { $0.id == toolID })
                ?? registry.allKnownTools.first(where: { $0.id == toolID }))?.nickname ?? toolID
            guard DeviceRegistry.catalogExcludes(toolCode: context.activeToolCode, productID: context.productID)
            else { return name }
            return String(
                localized: "\(name), not supported on this tablet",
                comment: "Status bar tool slot for a pen that doesn't work with the tablet; the argument is the pen's name")
        }
        return String(localized: "No pen", comment: "Pen name in status bar when no pen is near")
    }

    private var activeAppName: String? {
        settings.activeAppOverride?.appName
    }
}
