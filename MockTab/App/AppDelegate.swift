// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import IOKit.hid
import os
@_spi(TabletKitInternals) import TabletKit

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    static func main() {
        // Asked by a running copy, whose own answers can lag a grant.
        if CommandLine.arguments.dropFirst().first == TabletManager.permissionCheckArgument {
            let reading = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
            exit((CGPreflightPostEventAccess() ? 1 : 0) | (reading ? 2 : 0) | (AXIsProcessTrusted() ? 4 : 0))
        }
        if handedOffToRunningCopy() { return }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    /// A copy opened from elsewhere (a download, a disk image) while another
    /// runs would contend with it for the tablet. Before touching settings or
    /// devices, it brings the running copy forward and quits. If that copy
    /// is gone by then, this one starts as usual.
    private static func handedOffToRunningCopy() -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let own = ProcessInfo.processInfo.processIdentifier
        guard let other = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first(where: { $0.processIdentifier != own && !$0.isTerminated }),
            let url = other.bundleURL
        else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let reached = HandOff()
        // The completion runs on a background queue, so waiting here is safe.
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, _ in
            reached.set(app != nil)
        }
        guard reached.wait() else { return false }
        Logger(subsystem: "com.cyzor.mocktab", category: "launch")
            .notice("Another copy is running from \(url.path, privacy: .public); brought it forward and quit")
        return true
    }

    /// Moves settings saved by an earlier layout, or changed by a build
    /// without layouts, to the current layout, after saving a copy beside the
    /// build copies.
    private func migrateSettings(domain: String, build: String, again: Bool) {
        guard let (report, backedUp) = SettingsMigration.migrateIfNeeded(
            domain: domain, build: build,
            backUp: { SettingsBackup.backUpBefore("migration", domain: domain) }
        ) else { return }
        let log = Logger(subsystem: "com.cyzor.mocktab", category: "settings")
        if !backedUp { log.error("Couldn't save a copy of the settings before migrating them") }
        let counts = report.counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        let why = again ? " again after a build without layouts" : ""
        log.notice("Settings migrated\(why, privacy: .public) to layout \(SettingsMigration.currentLayout): \(counts, privacy: .public)")
        for context in report.unresolved {
            log.error("Settings migration left a difference: \(context, privacy: .public)")
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // First, before any setting is read, written, or migrated.
        if let domain = Bundle.main.bundleIdentifier {
            let build = Bundle.main.versionLabel
            // Before the build copy records this build over the one that ran last.
            let again = SettingsMigration.unmarkIfLegacyBuildRan(domain: domain)
            SettingsBackup.backUpOnBuildChange(build: build, domain: domain)
            migrateSettings(domain: domain, build: build, again: again)
        }

        // Prevent AppKit from inserting a "Quit and Keep Windows" item at ⌘⌥Q.
        // MockTab manages its own window restoration, so the system item is
        // redundant and conflicts with the Factory Reset alternate menu item.
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")

        // How many weak frames at the edge of range the decoder follows
        // before the pen counts as gone; the default never runs out, since
        // the injector ends proximity on silence and limits pens with an
        // eraser itself. 0 for the old behavior. Read before any tablet
        // connects.
        let follow = UserDefaults.standard.object(forKey: "senseBandFollowFrames") as? Int ?? 1_000_000
        EdgeOfRange.senseBandFollowFrames = Swift.max(0, Swift.min(follow, 1_000_000))
        // A hovering eraser end tilted at least this far counts as out of
        // range; 0 or less, or 1 or more, turns it off. 0.97: a pen lying flat
        // reads 0.97–0.98, the sensor's limit; a tracked eraser reached 0.95.
        let flat = UserDefaults.standard.object(forKey: "eraserFlatTilt") as? Double ?? 0.97
        InputInjector.eraserFlatTilt = flat <= 0 || flat >= 1 ? 1 : Swift.max(0.5, flat)

        // Set the activation policy before applicationDidFinishLaunching. Any
        // later, the Dock sees an accessory launch and never sets up the
        // applicationDockMenu callback, even though the icon appears.
        let showInDock = UserDefaults.standard.object(forKey: "showInDock") == nil
            ? true
            : UserDefaults.standard.bool(forKey: "showInDock")
        NSApp.setActivationPolicy(showInDock ? .regular : .accessory)

        // Install the menu before AppKit begins tracking so the system sees
        // the final structure from the start (avoids Menu_Tracking warnings
        // caused by replacing the menu mid-track in didFinishLaunching).
        NSApp.mainMenu = MainMenuBuilder.build()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        FlightRecorder.shared.start()
        suppressAutoFillPanel()

        // The Accessibility prompt is deferred to the first tablet connection
        // (TabletManager.promptForAccessibilityIfNeeded) so the request appears
        // when injection is actually about to happen, not cold at launch.
        StatusItemController.shared.start()

        AppMenuController.shared.setup()
        UIStateLog.watch(TabletManager.shared)
        TabletManager.shared.start()
        TabletManager.shared.refreshPermissionState()
        AppWatcher.shared.start()
        UpdateController.shared.start()
        // After the driver starts, so the pen works while windows build.
        InfoView.prewarmSystemQueries()
        SettingsWindowManager.shared.restoreWindows {
            HelpWindowController.shared.restoreIfWasOpen()
        }

        // Only open a fresh window on first launch — subsequent launches
        // restore their windows via SettingsWindowManager.restoreWindows().
        DispatchQueue.main.async {
            SettingsWindowManager.shared.showIfNoSavedSession()
        }

        // Track app focus to gate live state updates.  When MockTab is backgrounded,
        // stop publishing livePoint/liveButtons to save CPU and battery.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidResignActive),
            name: NSApplication.willResignActiveNotification,
            object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(syncPensInRange),
            name: NSWindow.didChangeOcclusionStateNotification,
            object: nil)

    }

    @objc
    private func appDidBecomeActive() {
        TabletManager.shared.appIsFrontmost = true
        syncPensInRange()
        // Input Monitoring granted in System Settings since the last look:
        // open the tablets now, whichever window is showing.
        if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted {
            TabletManager.shared.reopenIfClosed()
        }
        TabletManager.shared.recheckFreshAnswer()
        TabletManager.shared.refreshPermissionState()
    }

    /// A pen can have come or gone while no window was in view.
    @objc
    private func syncPensInRange() {
        for context in TabletManager.shared.deviceContexts.values { context.syncPenIsNear() }
    }

    @objc
    private func appDidResignActive() {
        TabletManager.shared.appIsFrontmost = false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ConfigurationFilePanel.replyToQuit()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Install on Quit: the helper waits for this process to exit.
        UpdateController.shared.installIfStaged()
        // Release every held button, key, and modifier, and tell apps the pen
        // left, before exit; Click Lock would otherwise leave the left button
        // down system-wide. The process ends when this returns, so wait for
        // HIDThread, which owns that state, briefly.
        let injectors = TabletManager.shared.deviceContexts.values.map(\.injector)
        let released = DispatchSemaphore(value: 0)
        HIDThread.shared.perform {
            for injector in injectors { injector.releaseHeldStateForQuit() }
            released.signal()
        }
        _ = released.wait(timeout: .now() + .milliseconds(250))
        // Hands touch sensors back in the mode macOS found them in.
        TabletManager.shared.stop()
        HelpWindowController.shared.saveState()
    }

    /// `mocktab:` links; see `MockTabLink`. Anything else is ignored.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            switch MockTabLink(url) {
            case .settings(let section): SettingsWindowManager.shared.show(link: section)
            case .help(let section): HelpWindowController.shared.show(section: section)
            case nil: continue
            }
        }
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            SettingsWindowManager.shared.reopen()
        }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let tabletArea = NSMenuItem(
            title: String(localized: "Tablet Area", comment: "Dock menu: open Tablet Area tab"),
            action: #selector(dockShowTabletArea),
            keyEquivalent: "")
        tabletArea.target = self
        menu.addItem(tabletArea)

        let buttons = NSMenuItem(
            title: String(localized: "Buttons", comment: "Dock menu: open Buttons tab"),
            action: #selector(dockShowButtons),
            keyEquivalent: "")
        buttons.target = self
        menu.addItem(buttons)

        menu.addItem(.separator())

        let detect = NSMenuItem(
            title: String(localized: "Detect Tablet", comment: "Dock menu: detect and focus active tablet"),
            action: #selector(dockDetectTablet),
            keyEquivalent: "")
        detect.target = self
        menu.addItem(detect)

        let tablets = TabletMenuItems.items(target: self, action: #selector(dockOpenTablet(_:)))
        if !tablets.isEmpty {
            menu.addItem(.separator())
            tablets.forEach(menu.addItem)
        }

        return menu
    }

    @objc private func dockShowTabletArea() {
        SettingsWindowManager.shared.showTab(.tabletArea)
    }

    @objc private func dockShowButtons() {
        SettingsWindowManager.shared.showTab(.buttons)
    }

    @objc private func dockDetectTablet() {
        AppMenuController.activateBestDevice()
    }

    @objc private func dockOpenTablet(_ sender: NSMenuItem) {
        guard let key = TabletMenuItems.instanceKey(of: sender) else { return }
        SettingsWindowManager.shared.openWindow(forInstanceKey: key)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Carries the open result from Launch Services' queue to `main`.
private final class HandOff: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private var reached = false

    func set(_ value: Bool) {
        reached = value
        done.signal()
    }

    /// False if Launch Services doesn't answer within five seconds.
    func wait() -> Bool {
        done.wait(timeout: .now() + 5) == .success && reached
    }
}
