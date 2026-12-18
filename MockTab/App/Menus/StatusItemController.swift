// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Combine
import ServiceManagement
import TabletKit

/// Owns the menu-bar status item, replacing the SwiftUI `MenuBarExtra`. The
/// menu is rebuilt in full on every open (`menuNeedsUpdate`) rather than kept
/// in sync via notifications — menus are only visible while open, so a
/// rebuild-on-open is trivially fresh with no persistent observation wiring.
/// The one exception is the status-bar icon itself, which must reflect
/// battery state even while the menu is closed, so it's kept live via Combine.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {

    static let shared = StatusItemController()

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var contextCancellables = Set<AnyCancellable>()
    private var activeContextCancellable: AnyCancellable?
    private var flagsTimer: Timer?
    /// The tablet whose profiles the menu last listed.
    private weak var profileSettings: TabletSettings?

    func start() {
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateIcon(pct: nil, charging: false)
        observeBattery()
        UpdateController.shared.$phase
            .sink { [weak self] phase in
                self?.updateOffer = UpdateController.shared.badgeOffer(for: phase)
                DockIcon.updateWaiting = self?.updateOffer != nil
                self?.refreshIcon()
            }
            .store(in: &contextCancellables)
        TabletManager.shared.$permissionNeeds
            .removeDuplicates()
            .sink { [weak self] needs in
                self?.permissionNeeds = needs.all
                self?.refreshIcon()
            }
            .store(in: &contextCancellables)
    }

    private var permissionNeeds: [PermissionNeed] = []
    private var batteryLow: Int?
    private var updateOffer: UpdateController.Offer?

    // MARK: - Icon

    private func observeBattery() {
        TabletManager.shared.$activeContext
            .sink { [weak self] context in self?.subscribe(to: context) }
            .store(in: &contextCancellables)
    }

    private func subscribe(to context: DeviceContext?) {
        guard let context else {
            activeContextCancellable = nil
            updateIcon(pct: nil, charging: false)
            return
        }
        activeContextCancellable = Publishers.CombineLatest(context.$batteryPercent, context.$batteryCharging)
            .sink { [weak self] pct, charging in self?.updateIcon(pct: pct, charging: charging) }
    }

    private func updateIcon(pct: Int?, charging: Bool) {
        batteryLow = pct.flatMap { $0 < 20 && !charging ? $0 : nil }
        refreshIcon()
    }

    /// A missing permission outranks a low battery, which outranks an update.
    private func refreshIcon() {
        guard let button = statusItem.button else { return }
        if !permissionNeeds.isEmpty {
            let image = NSImage(named: "MenuBarIconWarning")
            image?.isTemplate = true
            image?.accessibilityDescription = String(
                localized: "MockTab, needs permission",
                comment: "VoiceOver label for the menu bar icon while a permission is missing")
            button.image = image
        } else if let batteryLow {
            button.image = NSImage(systemSymbolName: BatteryIndicator.symbolName(pct: batteryLow, charging: false),
                                   accessibilityDescription: nil)
        } else {
            let update = updateOffer != nil
            let image = NSImage(named: update ? "MenuBarIconUpdate" : "MenuBarIcon")
            image?.isTemplate = true
            if update {
                image?.accessibilityDescription = String(localized: "MockTab, update available",
                                                         comment: "VoiceOver label for the menu bar icon when an update is waiting")
            }
            button.image = image
        }
    }

    // MARK: - Menu

    /// Option turns Check for Updates into Check for Pre-release while the menu
    /// is open. Menu tracking bypasses event monitors, so a timer in
    /// .eventTracking mode polls the modifiers, as the app menu does.
    func menuWillOpen(_ menu: NSMenu) {
        AppMenuController.shared.updateCheckTitle(in: menu)
        flagsTimer?.invalidate()
        // Fires only on the main run loop; the status menu lives as long as
        // the process.
        nonisolated(unsafe) let menuRef = menu
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated { AppMenuController.shared.updateCheckTitle(in: menuRef) }
        }
        RunLoop.main.add(timer, forMode: .eventTracking)
        flagsTimer = timer
    }

    func menuDidClose(_ menu: NSMenu) {
        flagsTimer?.invalidate()
        flagsTimer = nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let pwc = SettingsWindowManager.shared
        let settings = pwc.menuTabletSettings()
        profileSettings = settings

        if !permissionNeeds.isEmpty {
            for (index, need) in permissionNeeds.enumerated() {
                let item = NSMenuItem(title: need.menuTitle, action: #selector(meetPermissionNeed(_:)), keyEquivalent: "")
                item.target = self
                item.tag = index
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        if let offer = updateOffer {
            let ready = UpdateController.shared.phase == .ready(offer)
            addItem(to: menu,
                    title: ready
                        ? String(localized: "MockTab \(offer.display) Is Ready", comment: "Status menu item: a downloaded update waits to install; opens the Info tab")
                        : String(localized: "MockTab \(offer.display) Is Available", comment: "Status menu item: an update was found; opens the Info tab"),
                    action: #selector(showUpdate))
            menu.addItem(.separator())
        }

        addItem(to: menu, title: String(localized: "Tablet Area", comment: "Menu item: open Tablet Area tab"),
                action: #selector(showTabletArea))
        addItem(to: menu, title: String(localized: "Buttons", comment: "Menu item: open Buttons tab"),
                action: #selector(showButtons))
        menu.addItem(.separator())
        addItem(to: menu, title: String(localized: "Detect Tablet", comment: "Menu item: detect and focus active tablet"),
                action: #selector(detectTablet))

        let tablets = TabletMenuItems.items(target: self, action: #selector(openTablet(_:)))
        if !tablets.isEmpty {
            menu.addItem(.separator())
            tablets.forEach(menu.addItem)
        }

        if pwc.windowDescriptors.count > 1 {
            menu.addItem(.separator())
            for descriptor in pwc.windowDescriptors {
                let item = NSMenuItem(title: descriptor.label, action: #selector(focusWindow(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = descriptor.id
                menu.addItem(item)
            }
        }

        if let settings, !settings.profiles.isEmpty {
            menu.addItem(.separator())
            let profileItem = NSMenuItem(title: profileMenuTitle(settings: settings), action: nil, keyEquivalent: "")
            profileItem.submenu = buildProfileSubmenu(settings: settings)
            menu.addItem(profileItem)
        }

        menu.addItem(.separator())

        let loginItem = NSMenuItem(
            title: String(localized: "Launch at Login", comment: "Menu toggle: start app automatically on login"),
            action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        // The cached state; reading the service here would hold the menu open.
        loginItem.state = InfoView.knownLaunchAtLogin ? .on : .off
        menu.addItem(loginItem)
        Task { _ = await InfoView.readLaunchAtLogin() }

        let showInDock = UserDefaults.standard.object(forKey: "showInDock") == nil
            ? true
            : UserDefaults.standard.bool(forKey: "showInDock")
        let dockItem = NSMenuItem(
            title: String(localized: "Show in Dock", comment: "Menu toggle: show app icon in dock"),
            action: #selector(toggleShowInDock), keyEquivalent: "")
        dockItem.target = self
        dockItem.state = showInDock ? .on : .off
        menu.addItem(dockItem)

        menu.addItem(.separator())

        // Same items as the main menu's, for people who hide the Dock icon.
        let helpItem = NSMenuItem(
            title: String(localized: "MockTab Help", comment: "Help menu: open help window"),
            action: #selector(AppMenuController.showHelpFromMainMenu), keyEquivalent: "")
        helpItem.target = AppMenuController.shared
        menu.addItem(helpItem)

        let updatesItem = NSMenuItem(
            title: String(localized: "Check for Updates…", comment: "App menu: open the update page in the browser"),
            action: #selector(AppMenuController.checkForUpdates), keyEquivalent: "")
        updatesItem.target = AppMenuController.shared
        updatesItem.toolTip = String(localized: "Opens the MockTab website in your browser.", comment: "Tooltip: Check for Updates menu item")
        menu.addItem(updatesItem)

        menu.addItem(.separator())

        addItem(to: menu, title: String(localized: "Quit MockTab", comment: "Menu button: quit the application"),
                action: #selector(quit))
    }

    private func addItem(to menu: NSMenu, title: String, action: Selector) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    private func profileMenuTitle(settings: TabletSettings) -> String {
        String(
            localized: "Profile: \(settings.activeProfile?.name ?? "Device Defaults")",
            comment: "Menu label showing current active profile")
    }

    private func buildProfileSubmenu(settings: TabletSettings) -> NSMenu {
        let sub = NSMenu()
        ProfileMenuItems.items(
            for: settings, target: self,
            defaultsAction: #selector(activateDeviceDefaults), profileAction: #selector(activateProfile(_:))
        ).forEach(sub.addItem)
        return sub
    }

    // MARK: - Actions

    @objc private func meetPermissionNeed(_ sender: NSMenuItem) {
        let needs = TabletManager.shared.permissionNeeds.all
        if needs.indices.contains(sender.tag) { needs[sender.tag].perform() }
    }

    @objc private func showUpdate() {
        SettingsWindowManager.shared.show()
        SettingsWindowManager.shared.showTab(.info)
    }

    @objc private func showTabletArea() {
        SettingsWindowManager.shared.showTab(.tabletArea)
    }

    @objc private func showButtons() {
        SettingsWindowManager.shared.showTab(.buttons)
    }

    @objc private func detectTablet() {
        AppMenuController.activateBestDevice()
    }

    @objc private func openTablet(_ sender: NSMenuItem) {
        guard let key = TabletMenuItems.instanceKey(of: sender) else { return }
        SettingsWindowManager.shared.openWindow(forInstanceKey: key)
    }

    @objc private func focusWindow(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        SettingsWindowManager.shared.focusWindow(id: id)
    }

    @objc private func activateDeviceDefaults() {
        profileSettings?.activate(nil)
    }

    @objc private func activateProfile(_ sender: NSMenuItem) {
        guard let settings = profileSettings,
            let profile = ProfileMenuItems.profile(of: sender, in: settings)
        else { return }
        settings.activate(profile)
    }

    @objc private func toggleLaunchAtLogin() {
        Task {
            await Task.detached {
                // On failure the status stays as it was; the re-read below shows that.
                if SMAppService.mainApp.status == .enabled {
                    try? SMAppService.mainApp.unregister()
                } else {
                    try? SMAppService.mainApp.register()
                }
            }.value
            _ = await InfoView.readLaunchAtLogin()
        }
    }

    @objc private func toggleShowInDock() {
        let current = UserDefaults.standard.object(forKey: "showInDock") == nil
            ? true
            : UserDefaults.standard.bool(forKey: "showInDock")
        let show = !current
        UserDefaults.standard.set(show, forKey: "showInDock")
        NSApp.setActivationPolicy(show ? .regular : .accessory)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
