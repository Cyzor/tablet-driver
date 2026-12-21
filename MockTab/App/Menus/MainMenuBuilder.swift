// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

/// Lends AppKit the Services submenu only while the app menu is open. Given it
/// for good, AppKit fills it to match keyboard shortcuts, ⌘Q included, and
/// each fill can wait on the Shortcuts service for as long as that hangs. The
/// cost is that services' own keyboard shortcuts don't work in MockTab.
@MainActor
final class ServicesMenu: NSObject, NSMenuDelegate {
    static let shared = ServicesMenu()

    let menu = NSMenu()
    private var isLent = false

    private override init() {
        super.init()
        menu.delegate = self
    }

    func appMenuWillOpen() {
        isLent = true
        // AppKit replaces the delegate with its own, which fills the menu.
        NSApp.servicesMenu = menu
    }

    func appMenuDidClose() {
        isLent = false
        // Wait a turn, so a service just chosen runs first.
        DispatchQueue.main.async { [self] in
            guard !isLent else { return }
            NSApp.servicesMenu = nil
            menu.delegate = self
            // Items left behind would still match their shortcuts.
            menu.removeAllItems()
        }
    }

    /// Answers for the menu, so AppKit doesn't fill it to look for a match.
    func menuHasKeyEquivalent(
        _ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
        action: UnsafeMutablePointer<Selector?>
    ) -> Bool { false }
}

/// Builds `NSApp.mainMenu` from scratch. With no storyboard or nib, and unlike
/// a SwiftUI `App`, AppKit supplies no standard items, so every one (About,
/// Services, Hide, Quit, Help) is added here.
///
/// The Edit and Window menus are left as empty placeholders: `AppMenuController`
/// replaces their contents wholesale (`hookEditMenu`, `hookWindowMenu`) so
/// responder-chain validation grays items out Finder-style. Tablet and
/// Profiles menus are inserted by `AppMenuController` as well.
@MainActor
enum MainMenuBuilder {

    static let editMenuTitle = String(localized: "Edit", comment: "Menu header: edit actions")
    static let viewMenuTitle = String(localized: "View", comment: "Menu header: view/navigate tabs")
    static let windowMenuTitle = String(localized: "Window", comment: "Menu header: window management")

    static func build() -> NSMenu {
        let mainMenu = NSMenu()

        mainMenu.addItem(buildAppMenuItem())
        mainMenu.addItem(buildEditMenuItem())
        mainMenu.addItem(buildViewMenuItem())
        mainMenu.addItem(buildWindowMenuItem())
        mainMenu.addItem(buildHelpMenuItem())

        return mainMenu
    }

    private static func buildAppMenuItem() -> NSMenuItem {
        let appName = "MockTab"
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenuItem.submenu = appMenu

        appMenu.addItem(withTitle: String(localized: "About \(appName)", comment: "App menu: show About panel"),
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")

        let updatesItem = NSMenuItem(title: String(localized: "Check for Updates…", comment: "App menu: open the update page in the browser"),
                                     action: #selector(AppMenuController.checkForUpdates), keyEquivalent: "")
        updatesItem.target = AppMenuController.shared
        updatesItem.toolTip = String(localized: "Opens the MockTab website in your browser.", comment: "Tooltip: Check for Updates menu item")
        appMenu.addItem(updatesItem)

        appMenu.addItem(.separator())

        let servicesItem = NSMenuItem(title: String(localized: "Services", comment: "App menu: Services submenu"),
                                       action: nil, keyEquivalent: "")
        servicesItem.submenu = ServicesMenu.shared.menu
        appMenu.addItem(servicesItem)

        appMenu.addItem(.separator())

        appMenu.addItem(withTitle: String(localized: "Hide \(appName)", comment: "App menu: hide the app"),
                        action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")

        let hideOthers = NSMenuItem(title: String(localized: "Hide Others", comment: "App menu: hide other apps"),
                                     action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)

        appMenu.addItem(withTitle: String(localized: "Show All", comment: "App menu: show all apps"),
                        action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")

        appMenu.addItem(.separator())

        appMenu.addItem(withTitle: String(localized: "Quit \(appName)", comment: "App menu: quit the app"),
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        return appMenuItem
    }

    private static func buildEditMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: editMenuTitle, action: nil, keyEquivalent: "")
        item.submenu = NSMenu(title: editMenuTitle)
        return item
    }

    private static func buildViewMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: viewMenuTitle, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: viewMenuTitle)

        // Keyed by SettingsWindowController.Tab.rawValue (the tag), not by
        // position in this array — showTabFromMainMenu looks the tab up by
        // label via showTab(_:Tab), so this list must mirror SettingsWindowController.Tab
        // exactly (same order, same members) or a shortcut will silently open the wrong pane.
        let tabs: [(tab: SettingsWindowController.Tab, title: String, image: String, key: String)] = [
            (.tabletArea, String(localized: "Tablet Area", comment: "Menu item: open Tablet Area tab"), "rectangle.dashed", "1"),
            (.penFeel, String(localized: "Pen Feel", comment: "Menu item: open Pen Feel tab"), "scribble.variable", "2"),
            (.buttons, String(localized: "Buttons", comment: "Menu item: open Buttons tab"), "square.grid.2x2.fill", "3"),
            (.touch, String(localized: "Touch", comment: "Menu item: open Touch tab"), "hand.point.up.left", "4"),
            (.display, String(localized: "Display", comment: "Menu item: open Display Mapping tab"), "display", "5"),
            (.devices, String(localized: "Devices", comment: "Menu item: open Devices tab"), "rectangle.on.rectangle", "6"),
            (.profiles, String(localized: "Profiles", comment: "Menu item: open Profiles tab"), "star.circle", "7"),
            (.scratchpad, String(localized: "Scratchpad", comment: "Menu item: open Scratchpad tab"), "pencil.and.outline", "8"),
            (.info, String(localized: "Info", comment: "Menu item: open Info tab"), "info.circle", "9"),
        ]
        for tab in tabs {
            let menuItem = NSMenuItem(title: tab.title, action: #selector(AppMenuController.showTabFromMainMenu(_:)), keyEquivalent: tab.key)
            menuItem.keyEquivalentModifierMask = .command
            menuItem.tag = tab.tab.rawValue
            menuItem.target = AppMenuController.shared
            menuItem.image = NSImage(systemSymbolName: tab.image, accessibilityDescription: nil)
            menu.addItem(menuItem)
        }

        // Show/Hide Tab Bar and the Text Size submenu are appended natively by
        // AppMenuController (hookTabBarItem, insertTextSizeSubmenu).

        item.submenu = menu
        return item
    }

    private static func buildWindowMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: windowMenuTitle, action: nil, keyEquivalent: "")
        item.submenu = NSMenu(title: windowMenuTitle)
        return item
    }

    private static func buildHelpMenuItem() -> NSMenuItem {
        let helpTitle = String(localized: "Help", comment: "Menu header: app help")
        let item = NSMenuItem(title: helpTitle, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: helpTitle)

        let helpItem = NSMenuItem(
            title: String(localized: "MockTab Help", comment: "Help menu: open help window"),
            action: #selector(AppMenuController.showHelpFromMainMenu),
            keyEquivalent: "")
        helpItem.target = AppMenuController.shared
        menu.addItem(helpItem)

        let collectItem = NSMenuItem(
            title: String(localized: "Collect Device Data…", comment: "Button label: start device data collection"),
            action: #selector(AppMenuController.collectDeviceDataFromMainMenu),
            keyEquivalent: "")
        collectItem.target = AppMenuController.shared
        menu.addItem(collectItem)

        let websiteItem = NSMenuItem(
            title: String(localized: "MockTab Website\u{2026}", comment: "Help menu: open MockTab website"),
            action: #selector(AppMenuController.showWebsiteFromMainMenu),
            keyEquivalent: "")
        websiteItem.target = AppMenuController.shared
        menu.addItem(websiteItem)

        item.submenu = menu
        NSApp.helpMenu = menu
        return item
    }
}
