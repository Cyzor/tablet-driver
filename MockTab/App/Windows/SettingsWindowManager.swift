// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

// `@preconcurrency` on AppKit: the one-shot close observer in `observeClose`
// captures its own `NSObjectProtocol` token so it can unregister itself. That
// type comes from ObjectiveC (re-exported by AppKit) and is not `Sendable`,
// though the closure is delivered on `.main` and immediately enters
// `MainActor.assumeIsolated`. This suppresses the Sendable diagnostics only —
// it changes no code generation.
@preconcurrency import AppKit
import Combine
import SwiftUI
import TabletKit

/// Owns the lifecycle of every open settings window and the shared
/// `TabletSettings` instance. One per app run; each window it opens gets a
/// `SettingsWindowController`, which owns that window's own AppKit plumbing.
@MainActor
final class SettingsWindowManager: ObservableObject {

    static let shared = SettingsWindowManager()

    let settings = TabletSettings()

    private var windows: [SettingsWindowController] = [] {
        didSet { publishWindowDescriptors() }
    }
    /// Published list of open windows for the menu bar / dock menus.
    /// Updated automatically whenever `windows` changes.
    @Published private(set) var windowDescriptors: [WindowDescriptor] = []

    private var defaultWindow: SettingsWindowController?
    /// Connected PIDs as of the last `deviceObserver` fire, so a genuine
    /// arrival can be told from the same set being republished. The sink
    /// combines two publishers and `deviceContexts` is written once per HID
    /// *interface*, so a single multi-interface tablet plugging in fires it
    /// several times — without this diff, a window would be re-fronted on
    /// each of those.
    private var lastConnectedIDs: Set<Int> = []
    private var deviceObserver: AnyCancellable?
    private var firstContactObserver: AnyCancellable?
    /// Nickname changes: descriptor labels come from the registry, but
    /// `publishWindowDescriptors` only runs when `windows` itself changes, so a
    /// rename would otherwise leave the Window and dock menus stale.
    private var renameObserver: AnyCancellable?
    private var toolListObserver: AnyCancellable?
    private var keyWindowObserver: AnyCancellable?
    private var isTerminating = false
    private var skipWindowSave = false
    /// True while saved windows are still being rebuilt; a save then would
    /// drop the ones not built yet.
    private var isRestoring = false

    /// Last-known window size per logical window, keyed by the device's
    /// instance-key string or "generic". Captured when a window closes so
    /// re-opening it restores the size the user last had, even though the
    /// closed window is no longer in `windows` and therefore absent from
    /// `saveWindowState()`.
    private var lastKnownSizes: [String: NSSize] = [:]

    private func sizeKey(_ key: DeviceInstanceKey?, toolID: String? = nil) -> String {
        (key.map { DeviceRegistry.shared.normalizedKey($0).stringValue } ?? "generic") + (toolID.map { "/" + $0 } ?? "")
    }

    /// Whether two window identities denote the same physical unit, folding
    /// the claimed instance and the legacy empty-instance form together — a
    /// window restored from a pre-instance save must match the same device
    /// once it connects with its real serial.
    private func sameDevice(_ a: DeviceInstanceKey?, _ b: DeviceInstanceKey?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        let registry = DeviceRegistry.shared
        return registry.normalizedKey(a) == registry.normalizedKey(b)
    }

    /// The tablet's own window, or with `toolID` that pen's or mouse's.
    private func window(for key: DeviceInstanceKey, toolID: String? = nil) -> SettingsWindowController? {
        windows.first(where: { $0.toolID == toolID && sameDevice($0.instanceKey, key) })
    }

    /// `wc`, or for a pen's or mouse's window its tablet's, opened if need be.
    /// Commands about the whole tablet go there.
    private func tabletWindow(of wc: SettingsWindowController) -> SettingsWindowController? {
        guard wc.toolID != nil, let key = wc.instanceKey else { return wc }
        return window(for: key) ?? openWindow(forInstanceKey: key)
    }

    /// Resolves a bare model PID (menus, legacy callers, old saved state) to
    /// a physical unit: the connected unit holding the model's claimed
    /// namespace when one is live, else the registry's first row for that
    /// model, else the legacy empty-instance identity.
    private func resolveKey(forProductID productID: Int) -> DeviceInstanceKey {
        let tm = TabletManager.shared
        if let context = tm.contexts[productID] {
            return context.instanceKey
        }
        if let row = DeviceRegistry.shared.knownTablets.first(
            where: { $0.productID == productID })
        {
            return row.instanceKey
        }
        return DeviceInstanceKey(productID: productID, instance: "")
    }

    private static let restorationKey = "MockTab_OpenWindows"
    /// Pens' and mice's own windows, apart so that builds without them don't
    /// take one for a tablet's window.
    private static let toolRestorationKey = "MockTab_OpenToolWindows"

    private init() {
        // Also observe the context store: a second unit of an already-
        // connected model changes `deviceContexts` without changing the
        // model-level `connectedProductIDs` set.
        deviceObserver = TabletManager.shared.$connectedProductIDs
            .combineLatest(TabletManager.shared.$deviceContexts)
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] ids, deviceContexts in
                guard let self else { return }
                // Close any open window whose device has just become a
                // claimed companion — devices enumerate one at a time, so a
                // puck/dongle that arrived before its owning tablet got a
                // window while momentarily unowned, and a remembered remote
                // can have one while it's away. The owner's window, which
                // shows the companion's settings, takes its place. An
                // ACK-40401 dongle window (only ever from an older build's
                // saved state) is closed outright.
                for wc in self.windows {
                    guard let pid = wc.productID else { continue }
                    if let owner = DeviceCompanions.connectedCompanionOwner(
                        forProductID: pid, connectedProductIDs: ids)
                    {
                        let frame = wc.window?.frame, ownerKey = self.resolveKey(forProductID: owner)
                        wc.window?.close()
                        // Nothing opens in between the windows being restored.
                        guard !self.isRestoring else { continue }
                        if self.window(for: ownerKey) == nil {
                            let new = self.makeWindow(instanceKey: ownerKey, frame: frame)
                            new.prepareTab(at: SettingsWindowController.Tab.buttons.rawValue)
                            self.saveWindowState()
                        }
                        self.frontExistingWindow(forProductID: owner)
                    } else if TabletManager.shared.isDongleRawProductID(pid) {
                        wc.window?.close()
                    }
                }
                // Migrate a generic (no-device) default window to the first
                // newly-connected tablet that doesn't already have a window —
                // skipping claimed companions, which fold into their owner's
                // window instead of receiving one of their own.
                if let dw = self.defaultWindow,
                   dw.instanceKey == nil,
                   let pid = ids.first(where: { id in
                       !self.windows.contains(where: { $0.toolID == nil && $0.productID == id })
                           && !DeviceCompanions.isConnectedCompanion(
                               productID: id, connectedProductIDs: ids)
                           && !TabletManager.shared.isDongleRawProductID(id)
                   }) {
                    self.replaceWindow(dw, withDeviceID: pid)
                }
                // Deliberately no auto-open: connecting a device no longer
                // builds a settings window on its own. Windows are created
                // only by explicit user action (status item, menus, dock
                // reopen) or session restore — keeping the idle driver free
                // of any SwiftUI/window instantiation.
                //
                // A window that's *already* open, though, comes forward when
                // its tablet arrives. That costs no allocation (see
                // `frontExistingWindow`) and addresses the long-standing
                // confusion of editing a disconnected tablet's window while
                // believing it's the one in hand.
                let current = Set(ids)
                let arrived = current.subtracting(self.lastConnectedIDs)
                self.lastConnectedIDs = current
                for pid in arrived
                where !DeviceCompanions.isConnectedCompanion(
                    productID: pid, connectedProductIDs: ids)
                    && !TabletManager.shared.isDongleRawProductID(pid)
                {
                    self.frontExistingWindow(forProductID: pid)
                }
            }

        // The one exception to "connecting a device never spawns a window":
        // a unit MockTab has never seen before. Every other connect is a
        // return visit, where a silent front-or-nothing is right — but on a
        // first contact there may be no window, no saved row, and nothing on
        // screen, so staying silent is indistinguishable from the app not
        // having noticed the tablet at all. Fires at most once per unit (see
        // `DeviceRegistry.firstContact`), so the SwiftUI cost is paid once,
        // at the moment it buys the most.
        firstContactObserver = DeviceRegistry.shared.firstContact
            .receive(on: RunLoop.main)
            .sink { [weak self] key in
                guard let self else { return }
                // Companions fold into their owner's window rather than
                // getting one of their own — a Quick Keys puck arriving with
                // its tablet must not open a second window. The dongle
                // never gets one at all.
                if DeviceCompanions.isConnectedCompanion(
                    productID: key.productID,
                    connectedProductIDs: TabletManager.shared.connectedProductIDs)
                    || TabletManager.shared.isDongleRawProductID(key.productID)
                {
                    return
                }
                self.openWindow(forInstanceKey: key)
            }

        renameObserver = DeviceRegistry.shared.$knownTablets
            .receive(on: RunLoop.main)
            .sink { [weak self] tablets in self?.publishWindowDescriptors(tablets: tablets) }

        // Each tablet's own list is saved before this announces a change.
        toolListObserver = DeviceRegistry.shared.$allKnownTools
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                // A pen taken off the list, or listed anew once its serial is
                // read, leaves its window with nothing to show.
                for wc in self.windows where !self.toolIsListed(wc) { wc.window?.close() }
                self.publishWindowDescriptors()
            }

        keyWindowObserver = NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
            .sink { [weak self] note in
                guard let self, let window = self.windows.first(where: { $0.window === note.object as? NSWindow })
                else { return }
                self.lastKeyWindow = window
            }

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Set flag first — prevents the window close cascade that
                // AppKit triggers during termination from wiping the saved list.
                self?.isTerminating = true
                self?.saveWindowState()
            }
        }
    }

    /// Tell SettingsWindowManager to skip the next window state save.
    /// Used by Factory Reset to prevent willTerminate from re-saving cleared state.
    func skipNextWindowSave() {
        skipWindowSave = true
    }

    // MARK: - Default window API

    func show() {
        let window = frontmostSettingsWindow()
        NSApp.activate(ignoringOtherApps: true)
        window.show()
    }

    /// For the Dock icon with nothing on screen: the window used last, whether
    /// a tablet's or a pen's, else as `show()`.
    func reopen() {
        guard let last = lastKeyWindow, windows.contains(where: { $0 === last }) else { return show() }
        last.show()
    }

    func showIfNoSavedSession() {
        guard windows.isEmpty else { return }
        // An empty (but present) saved list means the user quit with every
        // window closed — respect that and stay windowless. Only a missing
        // key (true first launch) opens the default window uninvited.
        guard UserDefaults.standard.object(forKey: Self.restorationKey) == nil else { return }
        NSApp.activate(ignoringOtherApps: true)
        ensureDefaultWindow().show()
    }

    @discardableResult
    func showTab(_ tab: SettingsWindowController.Tab) -> SettingsWindowController? {
        // Menu validation only gates this when a window is already key; with
        // none key (or the resolved window's device lacks the tab, e.g.
        // Touch), fronting the window is still correct — just skip a tab
        // switch `hasTab` can't satisfy instead of silently no-oping deeper
        // in SettingsWindowController.showTab.
        let window = frontmostSettingsWindow(with: tab)
        guard window.hasTab(tab) else {
            window.show()
            return nil
        }
        window.showTab(tab)
        return window
    }

    /// Opens a `mocktab://settings` link in the settings window nearest the
    /// front. A link usually comes while another app is active, when no
    /// window is key, so this goes by window order. A device without the
    /// pane gets its window brought forward.
    func show(link section: HelpSection?) {
        let front = visibleWindowsFrontToBack().first.flatMap(tabletWindow(of:)) ?? frontmostSettingsWindow()
        NSApp.activate(ignoringOtherApps: true)
        if let tab = section.flatMap(Self.tab(for:)), front.hasTab(tab) {
            front.showTab(tab)
        } else {
            front.show()
        }
    }

    private static func tab(for section: HelpSection) -> SettingsWindowController.Tab? {
        switch section {
        case .tabletArea: .tabletArea
        case .penFeel: .penFeel
        case .buttons: .buttons
        case .touch: .touch
        case .display: .display
        case .devices: .devices
        case .profiles: .profiles
        case .scratchpad: .scratchpad
        case .info: .info
        case .about, .website: nil
        }
    }

    /// Help > Collect Device Data: opens the collection sheet on the frontmost
    /// settings window, else on the window for the most relevant tablet —
    /// active, then connected, then last seen (`activeDeviceKey`).
    func collectDeviceData() {
        NSApp.activate(ignoringOtherApps: true)
        let wc = visibleWindowsFrontToBack().first.flatMap(tabletWindow(of:))
            ?? activeDeviceKey().flatMap { openWindow(forInstanceKey: $0) }
            ?? ensureDefaultWindow()
        wc.show()
        guard wc.hasTab(.info) else { return }
        DeviceDataCollectionRequest.shared.target = .some(wc.instanceKey)
        wc.showTab(.info)
    }

    // MARK: - Multi-window

    /// Connected tablets the Tablet menu lists with a checkmark, minus
    /// companions and the dongle, which fold into another window.
    ///
    /// Static, and so is `hasConnectedTablet`: views read them while
    /// `shared` may still be initializing (restored windows build their views
    /// inside its init), and touching `shared` there re-enters it and traps.
    static var connectedTabletKeys: [DeviceInstanceKey] {
        let tm = TabletManager.shared
        return DeviceRegistry.shared.knownTablets.compactMap { tablet in
            guard tm.connectedProductIDs.contains(tablet.productID),
                !DeviceCompanions.isConnectedCompanion(
                    productID: tablet.productID, connectedProductIDs: tm.connectedProductIDs),
                !tm.isDongleRawProductID(tablet.productID)
            else { return nil }
            return tablet.instanceKey
        }
    }

    /// True when any tablet is connected. Its window may exist but sit
    /// behind others or in another tab group, so showing it still helps.
    static var hasConnectedTablet: Bool { !connectedTabletKeys.isEmpty }

    /// Same as choosing each checked tablet in the Tablet menu.
    func showAllConnectedTablets() {
        for key in Self.connectedTabletKeys { openWindow(forInstanceKey: key) }
    }

    @discardableResult
    func openWindow(forInstanceKey key: DeviceInstanceKey) -> SettingsWindowController? {
        // A companion peripheral (Xencelabs Quick Keys puck/dongle) never
        // gets a window of its own while its owning tablet is connected —
        // redirect to the owner instead. Covers every caller (menus, status
        // item, "Detect Tablet"), not just the auto-open sink. Ownership is
        // a model-level relation; the owner resolves to its connected unit.
        if let ownerPID = DeviceCompanions.connectedCompanionOwner(
            forProductID: key.productID,
            connectedProductIDs: TabletManager.shared.connectedProductIDs)
        {
            return openWindow(forInstanceKey: resolveKey(forProductID: ownerPID))
        }
        // The dongle, unlike the puck, has no standalone UI — it never gets
        // a window: redirect to the tablet it relays, else refuse. Not
        // covered by `connectedCompanionOwner` above since pairing is
        // runtime-discovered, not a static PID map.
        if TabletManager.shared.isDongleRawProductID(key.productID) {
            if let relayed = TabletManager.shared.relayedTabletKey(forDongleKey: key) {
                return openWindow(forInstanceKey: relayed)
            }
            return nil
        }
        if let existing = window(for: key) {
            NSApp.activate(ignoringOtherApps: true)
            existing.show()
            return existing
        }
        let wc = makeWindow(instanceKey: key, frame: nil)
        NSApp.activate(ignoringOtherApps: true)
        wc.show()
        saveWindowState()
        return wc
    }

    /// Model-PID entry point for callers with no instance in hand
    /// ("Detect Tablet", device-picker callbacks).
    @discardableResult
    func openWindow(forProductID productID: Int) -> SettingsWindowController? {
        openWindow(forInstanceKey: resolveKey(forProductID: productID))
    }

    @discardableResult
    func openNewWindow() -> SettingsWindowController {
        let front = windows.first { $0.window?.isKeyWindow == true }?.instanceKey
        let wc = makeWindow(instanceKey: front ?? activeDeviceKey(), frame: nil)
        NSApp.activate(ignoringOtherApps: true)
        wc.show()
        saveWindowState()
        return wc
    }

    /// "Show in New Window": opens a window for the device, or a second one
    /// if it already has one. A folded-in companion opens its owner's.
    @discardableResult
    func openNewWindow(forInstanceKey key: DeviceInstanceKey) -> SettingsWindowController? {
        if let ownerPID = DeviceCompanions.connectedCompanionOwner(
            forProductID: key.productID,
            connectedProductIDs: TabletManager.shared.connectedProductIDs)
        {
            return openNewWindow(forInstanceKey: resolveKey(forProductID: ownerPID))
        }
        guard window(for: key) != nil, !TabletManager.shared.isDongleRawProductID(key.productID)
        else { return openWindow(forInstanceKey: key) }
        let wc = makeWindow(instanceKey: key, frame: nil)
        NSApp.activate(ignoringOtherApps: true)
        wc.show()
        saveWindowState()
        return wc
    }

    /// Whether `wc`'s pen or mouse is still in its tablet's list. True for a
    /// tablet's window.
    private func toolIsListed(_ wc: SettingsWindowController) -> Bool {
        guard let toolID = wc.toolID, let key = wc.instanceKey else { return true }
        return DeviceRegistry.shared.tool(toolID, for: key) != nil
    }

    /// Opens a pen's or mouse's own window beside `source`, or brings the open
    /// one forward.
    func openToolWindow(for tool: DeviceRegistry.KnownTool, of key: DeviceInstanceKey, beside source: NSWindow?) {
        guard !TabletManager.shared.isDongleRawProductID(key.productID) else { return }
        let toolID = DeviceRegistry.settingsID(of: tool.id)
        // The pen can have been removed while its menu was open.
        guard DeviceRegistry.shared.tool(toolID, for: key) != nil else { return NSSound.beep() }
        if let existing = window(for: key, toolID: toolID) { return existing.show() }
        let wc = makeWindow(instanceKey: key, toolID: toolID, frame: nil)
        if let window = wc.window, let source {
            if lastKnownSizes[sizeKey(key, toolID: toolID)] == nil {
                window.setContentSize(NSSize(
                    width: ResizableTabViewController.defaultToolPaneWidth, height: source.contentRect(forFrameRect: source.frame).height))
            }
            place(window, beside: source)
        }
        wc.show()
        saveWindowState()
    }

    /// Puts a tool window to the right of `source`, else to its left, skipping
    /// a side another tool window has. Without room, it steps down and right
    /// from the window opened last.
    private func place(_ window: NSWindow, beside source: NSWindow) {
        guard let visible = (source.screen ?? NSScreen.main)?.visibleFrame else { return }
        let size = window.frame.size, gap: CGFloat = 12
        let y = min(max(source.frame.maxY - size.height, visible.minY), visible.maxY - size.height)
        let taken = windows.filter { $0.toolID != nil }.compactMap(\.window).filter { $0 !== window && $0.isVisible }.map(\.frame)
        let sides = [source.frame.maxX + gap, source.frame.minX - gap - size.width]
            .map { NSRect(origin: NSPoint(x: $0, y: y), size: size) }
        if let free = sides.first(where: { side in
            side.minX >= visible.minX && side.maxX <= visible.maxX && !taken.contains { $0.intersects(side) }
        }) {
            return window.setFrameOrigin(free.origin)
        }
        let last = taken.last ?? source.frame
        window.setFrameOrigin(NSPoint(
            x: max(min(last.minX + 20, visible.maxX - size.width), visible.minX),
            y: max(min(last.maxY - 20, visible.maxY) - size.height, visible.minY)))
    }

    func replaceWindow(_ old: SettingsWindowController, withDeviceID pid: Int) {
        // The dongle is a relay, never a window subject — see `openWindow`.
        guard !TabletManager.shared.isDongleRawProductID(pid) else { return }

        let frame = old.window?.frame
        let tabIndex = old.selectedTabIndex
        let wasDefault = defaultWindow === old

        old.window?.close()

        let wc = makeWindow(instanceKey: resolveKey(forProductID: pid), frame: frame)
        if wasDefault { defaultWindow = wc }
        wc.showTab(at: tabIndex)
        saveWindowState()
    }

    // MARK: - Persistence

    func saveWindowState() {
        guard !skipWindowSave, !isRestoring else { return }

        // Assign a stable integer ID to each tab group so windows can be
        // reunited into the same group on restore.
        var tabGroupMap: [ObjectIdentifier: Int] = [:]
        var nextGroupID = 0

        let tools = windows.filter { $0.toolID != nil }.compactMap { wc -> [String: Any]? in
            guard let frame = wc.window?.frame, let key = wc.instanceKey, let toolID = wc.toolID else { return nil }
            return [
                "deviceID": key.stringValue, "toolID": toolID, "tabIndex": wc.selectedTabIndex,
                "x": frame.origin.x, "y": frame.origin.y, "w": frame.size.width, "h": frame.size.height,
            ]
        }
        UserDefaults.standard.set(tools, forKey: Self.toolRestorationKey)

        let entries = windows.filter { $0.toolID == nil }.compactMap { wc -> [String: Any]? in
            guard let win = wc.window, let frame = win.frame as NSRect? else { return nil }
            var entry: [String: Any] = [
                "tabIndex": wc.selectedTabIndex,
                "x": frame.origin.x,
                "y": frame.origin.y,
                "w": frame.size.width,
                "h": frame.size.height,
            ]
            if let key = wc.instanceKey { entry["deviceID"] = key.stringValue }
            if let tg = win.tabGroup {
                let key = ObjectIdentifier(tg)
                if tabGroupMap[key] == nil {
                    tabGroupMap[key] = nextGroupID
                    nextGroupID += 1
                }
                entry["tabGroupID"] = tabGroupMap[key]!
                entry["tabGroupSelected"] = tg.selectedWindow === win
            }
            return entry
        }
        UserDefaults.standard.set(entries, forKey: Self.restorationKey)
    }

    /// Rebuilds the windows open at last quit, one per main-queue turn, so
    /// tablet arrivals queued behind them don't wait for the whole stack,
    /// then shows them together. `showAlongside` runs in that same turn, just
    /// before them, so other restored windows (Help) appear with the stack
    /// and sit behind it.
    /// Call after `TabletManager.start()`.
    func restoreWindows(showAlongside: @escaping () -> Void) {
        func saved(_ key: String) -> [[String: Any]] {
            UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? []
        }
        let entries = saved(Self.restorationKey), tools = saved(Self.toolRestorationKey)

        // Saved identity: composite "deviceID" string (current format), with
        // pre-instance saves falling back to the bare "productID" Int (read
        // as the legacy empty-instance identity). Either way the PID folds
        // to canonical — entries saved before a transport merge may carry a
        // retired PID (Quick Keys dongle).
        func savedKey(_ entry: [String: Any]) -> DeviceInstanceKey? {
            let raw: DeviceInstanceKey?
            if let s = entry["deviceID"] as? String {
                raw = DeviceInstanceKey(stringValue: s)
            } else {
                raw = (entry["productID"] as? Int).map {
                    DeviceInstanceKey(productID: $0, instance: "")
                }
            }
            return raw.map {
                DeviceInstanceKey(
                    productID: VendorDeviceRegistry.canonicalProductID(for: $0.productID),
                    instance: $0.instance)
            }
        }
        // A Quick Keys' own window shouldn't be restored alongside its
        // owning tablet's — mirrors the live-connect suppression above.
        // Resolved against the saved set itself since actual connection
        // state isn't known yet at launch. An ExpressKey Remote's window was
        // saved only if the remote or its tablet was away, so it comes back;
        // it closes again once both are here.
        let savedProductIDs = entries.compactMap { savedKey($0)?.productID }
        // Restore at most one window per physical unit (claim-normalized, so
        // a pre-merge or pre-instance save holding two faces of what is now
        // one identity restores a single window).
        var restoredKeys = Set<DeviceInstanceKey>()
        var pending: [RestoreEntry] = []

        // First, so they come up behind and a tablet's window ends up key.
        var restoredTools = Set<String>()
        for entry in tools {
            guard let key = savedKey(entry), let toolID = entry["toolID"] as? String,
                  DeviceRegistry.shared.tool(toolID, for: key) != nil,
                  restoredTools.insert(sizeKey(key, toolID: toolID)).inserted else { continue }
            pending.append(RestoreEntry(index: nil, key: key, toolID: toolID, entry: entry))
        }

        for (index, entry) in entries.enumerated() {
            let instanceKey = savedKey(entry)
            if let key = instanceKey {
                let normalized = DeviceRegistry.shared.normalizedKey(key)
                if restoredKeys.contains(normalized) { continue }
                if VendorDeviceRegistry.isConnectedCompanion(
                    productID: key.productID, connectedProductIDs: savedProductIDs)
                    || TabletManager.shared.isDongleRawProductID(key.productID)
                {
                    continue
                }
                restoredKeys.insert(normalized)
            }
            pending.append(RestoreEntry(index: index, key: instanceKey, toolID: nil, entry: entry))
        }
        guard !pending.isEmpty else {
            showAlongside()
            return
        }
        isRestoring = true
        restoreNext(pending[...], created: [], showAlongside: showAlongside)
    }

    private struct RestoreEntry {
        /// Its place among the tablets' windows; nil for a pen's or mouse's.
        let index: Int?
        let key: DeviceInstanceKey?
        let toolID: String?
        let entry: [String: Any]
    }

    private func restoreNext(
        _ pending: ArraySlice<RestoreEntry>,
        created: [(wc: SettingsWindowController, entry: [String: Any])],
        showAlongside: @escaping () -> Void
    ) {
        guard let next = pending.first else {
            isRestoring = false
            showAlongside()
            regroupRestoredWindows(created)
            return
        }
        let (index, instanceKey, entry) = (next.index, next.key, next.entry)
        let tabIndex = entry["tabIndex"] as? Int ?? 0
        let frame: NSRect? = {
            guard let x = entry["x"] as? CGFloat,
                  let y = entry["y"] as? CGFloat,
                  let w = entry["w"] as? CGFloat,
                  let h = entry["h"] as? CGFloat
            else { return nil }
            return NSRect(x: x, y: y, width: w, height: h)
        }()

        let wc = makeWindow(instanceKey: instanceKey, toolID: next.toolID, frame: frame)
        // A first-contact window may have opened while restoring.
        if index == 0, defaultWindow == nil { defaultWindow = wc }
        // Built hidden; the last step shows the whole stack in one frame.
        wc.prepareTab(at: tabIndex)
        DispatchQueue.main.async { [self] in
            restoreNext(
                pending.dropFirst(), created: created + [(wc, entry)],
                showAlongside: showAlongside)
        }
    }

    private func regroupRestoredWindows(
        _ restored: [(wc: SettingsWindowController, entry: [String: Any])]
    ) {
        // A remote that connected before its window was built still has one:
        // only a later connection would close it.
        let connected = TabletManager.shared.connectedProductIDs
        for (wc, _) in restored where wc.toolID == nil {
            if let pid = wc.productID, DeviceCompanions.isConnectedCompanion(productID: pid, connectedProductIDs: connected) {
                wc.window?.close()
            }
        }
        // A pen removed meanwhile, or a remote that connected, has closed its
        // window; tabbing it below would show it again.
        let created = restored.filter { item in windows.contains { $0 === item.wc } }
        // `orderFront`, not `show`: `show()` makes each window key in turn,
        // each stealing key status from the last. The tab-group pass below
        // picks the one window that ends up key.
        for (wc, _) in created { wc.orderFront() }

        // Reconstruct tab groups. Collect windows by saved tabGroupID, preserving
        // the order they were saved in (which matches the original tab order).
        var groups: [Int: [(wc: SettingsWindowController, selected: Bool)]] = [:]
        for (wc, entry) in created {
            guard let gid = entry["tabGroupID"] as? Int else { continue }
            let selected = entry["tabGroupSelected"] as? Bool ?? false
            groups[gid, default: []].append((wc, selected))
        }

        for (_, members) in groups.sorted(by: { $0.key < $1.key }) {
            guard members.count > 1, let first = members.first?.wc else { continue }
            for member in members.dropFirst() {
                if let win = member.wc.window {
                    first.window?.addTabbedWindow(win, ordered: .above)
                }
            }
            // Restore which tab was selected when the user quit.
            if let selectedWC = members.first(where: { $0.selected })?.wc {
                selectedWC.window?.makeKeyAndOrderFront(nil)
            }
        }
    }

    // MARK: - Window list (for menu bar / dock menus)

    struct WindowDescriptor: Identifiable, Equatable {
        let id: String  // one per window; a tablet can have several
        let label: String
    }

    /// Diffed before assigning: this now also runs on every `knownTablets`
    /// change, most of which (tool reloads, connection bookkeeping) leave the
    /// labels untouched, and an unconditional write would republish to the
    /// menus each time.
    ///
    /// `tablets` defaults to the live registry for callers outside the
    /// rename path (e.g. `windows`'s own `didSet`); the rename observer
    /// passes the array `$knownTablets` just handed it instead, since
    /// re-reading the singleton mid-publish would see the pre-rename value
    /// — see `SettingsWindowManager.row(forKey:in:)`.
    private func publishWindowDescriptors(tablets: [DeviceRegistry.KnownTablet]? = nil) {
        let tablets = tablets ?? DeviceRegistry.shared.knownTablets
        let fresh = windows.map { wc in
            WindowDescriptor(
                id: Self.descriptorID(of: wc),
                label: toolLabel(of: wc, in: tablets) ?? Self.displayLabel(forKey: wc.instanceKey, in: tablets))
        }
        guard fresh != windowDescriptors else { return }
        windowDescriptors = fresh
    }

    /// "Pro Pen 2 — Intuos Pro" for a pen's or mouse's window.
    private func toolLabel(of wc: SettingsWindowController, in tablets: [DeviceRegistry.KnownTablet]) -> String? {
        guard let name = toolName(wc.toolID, of: wc.instanceKey) else { return nil }
        return "\(name) — \(Self.displayLabel(forKey: wc.instanceKey, in: tablets))"
    }

    private func toolName(_ toolID: String?, of key: DeviceInstanceKey?) -> String? {
        guard let toolID, let key, let tool = DeviceRegistry.shared.tool(toolID, for: key) else { return nil }
        return DeviceRegistry.shared.distinctName(of: tool, for: key)
    }

    /// Brings an already-open window for `productID` forward, without
    /// activating MockTab and **without ever creating a window**.
    ///
    /// The no-window case is the contract, not an oversight: connecting a
    /// tablet must not instantiate SwiftUI, which is the whole point of the
    /// no-auto-open behavior in `deviceObserver`. Deliberately not routed
    /// through `openWindow(forInstanceKey:)`, which *does* allocate.
    private func frontExistingWindow(forProductID productID: Int) {
        // Restore shows its windows together at the end; raising one early
        // makes connected tablets' windows appear before the rest.
        guard !isRestoring else { return }
        let key = resolveKey(forProductID: productID)
        guard let wc = window(for: key) else { return }
        // One of its pens' windows is in use; leave it in front.
        if let front = windows.first(where: { $0.window?.isKeyWindow == true }), front.toolID != nil,
            sameDevice(front.instanceKey, key)
        {
            return
        }
        wc.orderFront()
    }

    private static func descriptorID(of wc: SettingsWindowController) -> String {
        String(UInt(bitPattern: ObjectIdentifier(wc).hashValue))
    }

    /// Bring an open window to front by its descriptor ID.
    func focusWindow(id: String) {
        guard let wc = windows.first(where: { Self.descriptorID(of: $0) == id }) else { return }
        NSApp.activate(ignoringOtherApps: true)
        wc.show()
    }

    // MARK: - Labels

    private static func row(forKey key: DeviceInstanceKey) -> DeviceRegistry.KnownTablet? {
        let registry = DeviceRegistry.shared
        return row(forKey: key, in: registry.knownTablets)
    }

    /// Looks a tablet up in a caller-supplied list rather than
    /// `DeviceRegistry.shared.knownTablets`. `@Published`'s projected
    /// publisher fires on `willSet` — before the stored array is actually
    /// updated — so a subscriber that turns around and re-reads the live
    /// property sees the *previous* value: a rename would show up one
    /// rename behind. Callers driven by `$knownTablets` should pass the
    /// value the publisher handed them instead of letting this re-read
    /// the singleton.
    private static func row(forKey key: DeviceInstanceKey, in tablets: [DeviceRegistry.KnownTablet]) -> DeviceRegistry.KnownTablet? {
        let registry = DeviceRegistry.shared
        let normalized = registry.normalizedKey(key)
        return tablets.first(
            where: { registry.normalizedKey($0.instanceKey) == normalized })
            ?? tablets.first(where: { $0.productID == key.productID })
    }

    /// Static because `SettingsWindowController.init` needs it: that init runs
    /// during `restoreWindows()`, i.e. inside this class's own initializer, so
    /// reaching `SettingsWindowManager.shared` from there re-enters the
    /// singleton while it is still being constructed and deadlocks at launch.
    /// Depends only on `DeviceRegistry`/`TabletManager`, never on instance
    /// state, so it costs nothing to hoist out.
    static func displayLabel(forKey key: DeviceInstanceKey?) -> String {
        displayLabel(forKey: key, in: DeviceRegistry.shared.knownTablets)
    }

    /// See `row(forKey:in:)` — pass the array a `$knownTablets` subscriber
    /// was handed so a rename shows up immediately instead of one change
    /// behind.
    static func displayLabel(forKey key: DeviceInstanceKey?, in tablets: [DeviceRegistry.KnownTablet]) -> String {
        guard let key else { return "MockTab" }
        if let tablet = Self.row(forKey: key, in: tablets) {
            if tablet.nickname != tablet.modelName { return tablet.nickname }
            return tablet.modelName
        }
        return TabletManager.deviceName(forProductID: key.productID)
    }

    func menuLabel(forKey key: DeviceInstanceKey) -> String {
        if let tablet = Self.row(forKey: key) {
            if tablet.nickname != tablet.modelName {
                return "\(tablet.nickname) — \(tablet.modelName)"
            }
            return tablet.modelName
        }
        return TabletManager.deviceName(forProductID: key.productID)
    }

    // MARK: - Private

    private func activeDeviceKey() -> DeviceInstanceKey? {
        let tm = TabletManager.shared
        let connected = tm.connectedProductIDs
        // Never hand out a claimed companion (puck whose owning tablet is
        // connected) or a dongle — their UI lives in the owner's window.
        return tm.activeContext.flatMap {
            tm.isDongleRawProductID($0.productID)
                || DeviceCompanions.isConnectedCompanion(productID: $0.productID, connectedProductIDs: connected)
                ? nil : $0.instanceKey
        }
            ?? tm.deviceContexts.values.first(where: {
                $0.isConnected
                    && !DeviceCompanions.isConnectedCompanion(
                        productID: $0.productID, connectedProductIDs: connected)
                    && !tm.isDongleRawProductID($0.productID)
            })?.instanceKey
            ?? connected.first(where: { !tm.isDongleRawProductID($0) })
                .map { resolveKey(forProductID: $0) }
            ?? tm.lastActiveInstanceKey.flatMap { key in
                Self.row(forKey: key) != nil ? key : nil
            }
            ?? DeviceRegistry.shared.knownTablets
                .first(where: { !tm.isDongleRawProductID($0.productID) })?.instanceKey
    }

    /// The tablet in use, else connected, else last used, else known, passing
    /// over accessories, which `activeDeviceKey` can choose.
    private func penTabletKey() -> DeviceInstanceKey? {
        let tm = TabletManager.shared
        let last = tm.lastActiveInstanceKey.flatMap { Self.row(forKey: $0) != nil ? $0 : nil }
        let keys = [activeDeviceKey()].compactMap { $0 } + Self.connectedTabletKeys + [last].compactMap { $0 }
            + DeviceRegistry.shared.knownTablets.map(\.instanceKey)
        return keys.first {
            TabletManager.staticSpec(forProductID: $0.productID)?.isAuxOnly != true
                && !tm.isDongleRawProductID($0.productID)
        }
    }

    /// Switches the key settings window to `tab`. False when none is key or it
    /// lacks the tab.
    func showTabInKeyWindow(_ tab: SettingsWindowController.Tab) -> Bool {
        guard let key = windows.first(where: { $0.window?.isKeyWindow == true }), key.hasTab(tab) else { return false }
        key.showTab(tab)
        return true
    }

    /// Whether the key settings window offers the given tab, or nil when no
    /// settings window is key. Menu validation only — unlike
    /// `frontmostSettingsWindow()`, this must not create a window.
    func keyWindowHasTab(_ tab: SettingsWindowController.Tab) -> Bool? {
        windows.first(where: { $0.window?.isKeyWindow == true })?.hasTab(tab)
    }

    /// The settings the menus' profile items act on: the key window's tablet,
    /// else the tablet in use. Menu building only, so it creates nothing.
    func menuTabletSettings() -> TabletSettings? {
        if let key = windows.first(where: { $0.window?.isKeyWindow == true }), key.instanceKey != nil {
            return key.settings
        }
        guard let deviceKey = activeDeviceKey() else { return nil }
        let tm = TabletManager.shared
        return (tm.deviceContexts[deviceKey]
            ?? tm.deviceContexts.values.first(where: { sameDevice($0.instanceKey, deviceKey) }))?.settings
    }

    /// The settings window last in use, for when none is visible.
    private weak var lastKeyWindow: SettingsWindowController?

    private func visibleWindowsFrontToBack() -> [SettingsWindowController] {
        NSApp.orderedWindows.compactMap { window in
            windows.first { $0.window === window && window.isVisible }
        }
    }

    /// The key window, else the one nearest the front, preferring one with
    /// `tab`. None is key when the choice comes from the menu bar or Dock menu
    /// while another app is active, or while Help or a sheet is in front.
    private func frontmostSettingsWindow(with tab: SettingsWindowController.Tab? = nil) -> SettingsWindowController {
        let key = windows.first { $0.window?.isKeyWindow == true }
        if let front = key ?? visibleWindowsFrontToBack().first ?? lastKeyWindow, front.toolID != nil,
            windows.contains(where: { $0 === front }), let window = tabletWindow(of: front)
        {
            return window
        }
        let windows = windows.filter { $0.toolID == nil }
        let shown = [key].compactMap { $0 } + visibleWindowsFrontToBack().filter { $0.toolID == nil }
        // Then ones that are minimized, or hidden with the app.
        let last = lastKeyWindow.flatMap { last in windows.first { $0 === last } }
        let others = [last].compactMap { $0 } + (shown.isEmpty ? [] : windows)
        if let match = (shown + others).first(where: { wc in tab.map(wc.hasTab) ?? true }) { return match }
        if let front = shown.first, front.hasTab(.tabletArea) { return front }
        // An accessory's window lacks most panes; a tablet's has them.
        if let tab, ![.buttons, .devices, .info].contains(tab), let key = penTabletKey(),
            let window = openWindow(forInstanceKey: key)
        {
            return window
        }
        return ensureDefaultWindow()
    }

    private func ensureDefaultWindow() -> SettingsWindowController {
        if let dw = defaultWindow, windows.contains(where: { $0 === dw }) {
            return dw
        }
        let key = activeDeviceKey()
        if let key, let open = window(for: key) { return open }
        let wc = makeWindow(instanceKey: key, frame: nil)
        // SettingsWindowController.init already sets this autosave name when
        // no device is bound; only needed here for the bound case, where
        // this "default" window is standing in for a specific device.
        if key != nil {
            wc.window?.setFrameAutosaveName("PreferencesWindow")
        }
        defaultWindow = wc
        return wc
    }

    @discardableResult
    private func makeWindow(
        instanceKey: DeviceInstanceKey?,
        toolID: String? = nil,
        frame: NSRect?
    ) -> SettingsWindowController {
        // Off the main thread while the window builds; released on last close.
        DisplayInfo.prewarmThumbnails()
        let (s, label) = settingsAndLabel(forKey: instanceKey)
        let wc = SettingsWindowController(
            settings: s, deviceLabel: toolName(toolID, of: instanceKey) ?? label, instanceKey: instanceKey, toolID: toolID)

        if let frame {
            // Explicit frame passed (from restore or replace operations).
            // Mark as user-resized so tab switches don't override the saved size
            // with per-tab preset defaults.
            wc.window?.setFrame(frame, display: false)
            wc.window?.clampToMinSize()
            wc.suppressAutoResize()
        } else {
            // Place new window: cascade from the previous window if one exists,
            // otherwise land in the upper-left area of the primary display.
            // Restore this device's last-known size, if any, so the window
            // comes back at the size the user last had.
            // It's a frame size, so it includes the title bar and toolbar.
            if let lastSize = lastKnownSizes[sizeKey(instanceKey, toolID: toolID)], let window = wc.window {
                window.setFrame(NSRect(origin: window.frame.origin, size: lastSize), display: false)
            }
            // Adding the tabs sizes the window to the first tab's preferred
            // width, which can sit below the minimum the toolbar labels need.
            wc.window?.clampToMinSize()
            // Either way, keep a later showTab(at:) from snapping the window
            // to that tab's default size. That old resize-per-tab behavior
            // can fire on restore whenever saved frame data is missing or
            // incomplete, even though this isn't really a new window.
            wc.suppressAutoResize()

            let screen = NSScreen.main ?? NSScreen.screens.first
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
            let windowSize = wc.window?.frame.size ?? NSSize(width: 560, height: 870)

            let origin: NSPoint
            if let lastFrame = windows.last(where: { $0.toolID == nil })?.window?.frame {
                // Cascade: step right and down from the previous window
                var candidate = NSPoint(x: lastFrame.minX + 20, y: lastFrame.minY - 20)
                // Wrap horizontally if the window would clip the right edge
                if candidate.x + windowSize.width > visible.maxX {
                    candidate.x = visible.minX + 40
                }
                // Wrap vertically if the window would fall below the bottom edge
                if candidate.y < visible.minY {
                    candidate.y = visible.maxY - windowSize.height - 40
                }
                origin = candidate
            } else {
                // First window: upper-left area of the primary display, with a
                // small inset so it clears the menu bar comfortably.
                origin = NSPoint(
                    x: visible.minX + 40,
                    y: visible.maxY - windowSize.height - 40
                )
            }
            wc.window?.setFrameOrigin(origin)
        }

        windows.append(wc)
        observeClose(wc)
        return wc
    }

    private func settingsAndLabel(forKey key: DeviceInstanceKey?) -> (TabletSettings, String) {
        if let key {
            let tm = TabletManager.shared
            // Pre-create the DeviceContext if the device hasn't connected yet
            // so the window and driver share the same TabletSettings instance.
            // beginConnecting() adopts a pre-existing context for the same
            // instance (or, for an empty-instance stub, re-keys it on the
            // model's first connect), ensuring writes from the UI are
            // immediately visible to the driver.
            let existing = tm.deviceContexts[key]
                ?? tm.deviceContexts.values.first(where: {
                    sameDevice($0.instanceKey, key)
                })
            if let existing {
                return (existing.settings, Self.displayLabel(forKey: key))
            }
            // Use the last-known vendor for this product (persisted from a
            // prior live connect) so the stub doesn't default to Wacom for
            // a non-Wacom device — TabletManager.beginConnecting() reuses
            // whatever context already occupies this key, so a wrong
            // vendorID here would stick (it's a `let`) for the rest of
            // this launch, breaking vendor-specific spec lookups.
            let vendorID = DeviceRegistry.shared.vendorID(forProductID: key.productID) ?? 0x056A
            let stub = DeviceContext(instanceKey: key, vendorID: vendorID)
            tm.registerRestoredContext(stub)
            return (stub.settings, Self.displayLabel(forKey: key))
        }
        return (settings, "MockTab")
    }

    private func observeClose(_ wc: SettingsWindowController) {
        nonisolated(unsafe) var token: NSObjectProtocol?  // read once, on main
        token = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: wc.window,
            queue: .main
        ) { [weak self, weak wc] _ in
            MainActor.assumeIsolated {
                // One-shot: a window closes once; drop the observer so its
                // block doesn't stay registered for the process lifetime.
                if let token { NotificationCenter.default.removeObserver(token) }
                guard let self, let wc else { return }
                // Capture size before removing so re-opening restores it.
                if let size = wc.window?.frame.size {
                    self.lastKnownSizes[self.sizeKey(wc.instanceKey, toolID: wc.toolID)] = size
                }
                self.windows.removeAll(where: { $0 === wc })
                if self.defaultWindow === wc { self.defaultWindow = nil }
                // Skip saving during termination — AppKit closes all windows
                // as part of shutdown, which would zero out the saved list
                // before willTerminateNotification fires.
                guard !self.isTerminating else { return }
                if self.windows.isEmpty { DisplayInfo.releaseThumbnails() }
                self.saveWindowState()
            }
        }
    }
}
