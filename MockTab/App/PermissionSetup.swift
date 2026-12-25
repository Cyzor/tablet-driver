// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import ApplicationServices
import IOKit.hid

/// Something MockTab needs from System Settings, and what its notice says
/// and does. The status bar, the menu bar menu, and the Info pane all offer
/// the same action.
enum PermissionNeed: Equatable {
    /// Accessibility, or System & App Protection Override on macOS 27.3.
    case allowControl
    /// The override limits MockTab to chosen apps.
    case controlAllApps
    /// Input Monitoring, without which some tablets' pens stay closed.
    case allowReading
    /// Input Monitoring is granted, but takes effect only after a relaunch.
    case reopen

    var notice: String {
        switch self {
        case .allowControl:
            String(localized: "Allow MockTab to control the pointer.", comment: "Status bar notice while Accessibility or System & App Protection Override is missing")
        case .controlAllApps:
            String(localized: "Allow MockTab to control all apps, not just chosen ones.", comment: "Status bar notice while System & App Protection Override limits MockTab to chosen apps")
        case .allowReading:
            String(localized: "Allow MockTab to read your tablet.", comment: "Status bar notice while Input Monitoring is missing")
        case .reopen:
            String(localized: "Reopen MockTab to finish setup.", comment: "Status bar notice: Input Monitoring is granted but applies only after a relaunch")
        }
    }

    /// What to do in System Settings, when the notice alone doesn't say.
    var hint: String? {
        switch self {
        case .allowControl:
            PermissionSetup.overridePage
                ? String(localized: "Click +, add MockTab, choose Override System Protections, then enable each request.", comment: "Permission banner line and tooltip on Allow for System & App Protection Override on macOS 27.3; Override System Protections is a button of the sheet System Settings shows; each request is a switch System Settings then lists")
                : nil
        case .controlAllApps:
            String(localized: "Start over, then add MockTab again with Override System Protections and enable each request.", comment: "Permission banner line and tooltip on Start Over when MockTab may control only chosen apps")
        case .allowReading:
            PermissionSetup.overridePage
                ? String(localized: "Enable MockTab within Input Monitoring, then choose Quit & Reopen.", comment: "Permission banner line and tooltip on Allow for Input Monitoring on macOS 27.3, where MockTab is listed with its switch off")
                : nil
        case .reopen:
            String(localized: "Input Monitoring takes effect once MockTab opens again.", comment: "Permission banner line and tooltip on Reopen for Input Monitoring")
        }
    }

    var menuTitle: String {
        switch self {
        case .allowControl:
            String(localized: "Allow MockTab to Control the Pointer…", comment: "Status menu item while Accessibility or System & App Protection Override is missing")
        case .controlAllApps:
            String(localized: "Allow MockTab to Control All Apps…", comment: "Status menu item while System & App Protection Override limits MockTab to chosen apps")
        case .allowReading:
            String(localized: "Allow MockTab to Read Your Tablet…", comment: "Status menu item while Input Monitoring is missing")
        case .reopen:
            String(localized: "Reopen MockTab to Finish Setup", comment: "Status menu item: Input Monitoring is granted but applies only after a relaunch")
        }
    }

    var buttonTitle: String {
        switch self {
        case .allowControl, .allowReading: PermissionSetup.allowTitle
        case .controlAllApps: PermissionSetup.startOverTitle
        case .reopen: PermissionSetup.reopenTitle
        }
    }

    @MainActor
    func perform() {
        switch self {
        case .allowControl: PermissionSetup.allowControl()
        case .controlAllApps: PermissionSetup.startOver()
        case .allowReading: PermissionSetup.allowReading()
        case .reopen: PermissionSetup.reopen()
        }
    }
}

/// What MockTab still needs, at most one for each permission, so each
/// gets its own request.
struct PermissionNeeds: Equatable {
    /// `.allowControl` or `.controlAllApps`.
    var control: PermissionNeed?
    /// `.allowReading` or `.reopen`.
    var reading: PermissionNeed?

    var all: [PermissionNeed] { [control, reading].compactMap { $0 } }
    var isEmpty: Bool { control == nil && reading == nil }
}

@MainActor
enum PermissionSetup {
    /// macOS 27.3 and later: the Accessibility anchor opens System & App
    /// Protection Override, no alert appears without the assistive
    /// technology entitlement, and the override can limit an app to chosen apps.
    nonisolated static let overridePage: Bool = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return (v.majorVersion, v.minorVersion) >= (27, 3)
    }()

    static let inputMonitoringAnchor = "Privacy_ListenEvent"
    static let accessibilityAnchor = "Privacy_Accessibility"

    nonisolated static var allowTitle: String {
        String(localized: "Allow…", comment: "Button that asks for a system permission and opens its page in System Settings")
    }
    nonisolated static var startOverTitle: String {
        String(localized: "Start Over", comment: "Button when MockTab may control only chosen apps: removes that grant and opens System Settings to grant it again")
    }
    nonisolated static var reopenTitle: String {
        String(localized: "Reopen", comment: "Button that quits MockTab and opens it again, so a granted permission applies")
    }

    static func openSettings(_ anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
        else { return }
        NSWorkspace.shared.open(url)
    }

    /// The system alert when it can still appear, System Settings when it
    /// can't: it shows only on an app's first ask, and on macOS 27.3 only
    /// with the entitlement. Asking also lists MockTab under Recently Requested.
    /// On macOS 27.3, a per-app grant with no apps chosen reads exactly like
    /// no grant, and System Settings won't remove it, so this starts over;
    /// with no grant to remove, starting over just asks and opens the page.
    static func allowControl() {
        if overridePage { return startOver() }
        if TabletManager.shared.promptForAccessibilityIfNeeded() { return }
        openSettings(accessibilityAnchor)
    }

    /// Removes a grant limited to chosen apps, which System Settings won't
    /// (its − stays dimmed), asks again, and opens the page.
    static func startOver() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        Task.detached {
            for service in ["AccessibilityPerTarget", "Accessibility"] {
                let reset = Process()
                reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                reset.arguments = ["reset", service, id]
                try? reset.run()
                reset.waitUntilExit()
            }
            TabletManager.forgetFreshAnswer()
            await MainActor.run {
                // The value of `kAXTrustedCheckOptionPrompt`.
                AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as NSDictionary)
                TabletManager.shared.refreshPermissionState()
                openSettings(accessibilityAnchor)
            }
        }
    }

    /// Asks, then opens System Settings if that didn't grant it: after a
    /// refusal, after an earlier denial, or on macOS 27.3, which shows no
    /// alert but lists MockTab there with its switch off.
    static func allowReading() {
        let granted = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        TabletManager.shared.refreshPermissionState()
        if !granted { openSettings(inputMonitoringAnchor) }
    }

    /// Where MockTab is now. `Bundle.main` keeps the path it was opened from,
    /// which is gone after a move in the Finder.
    static var currentAppPath: String {
        let opened = Bundle.main.bundlePath
        guard !FileManager.default.fileExists(atPath: opened) else { return opened }
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = Int(proc_pidpath(getpid(), &buffer, UInt32(buffer.count)))
        guard length > 0 else { return opened }
        // Up from MockTab.app/Contents/MacOS/MockTab.
        let binary = URL(fileURLWithPath: String(decoding: buffer[..<length], as: UTF8.self))
        return binary.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
    }

    /// Quits and opens again once this copy has exited, since a new copy
    /// started earlier would hand off to this one and quit.
    static func reopen() {
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = [
            "-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\"",
            currentAppPath, String(ProcessInfo.processInfo.processIdentifier),
        ]
        do { try relaunch.run() } catch { return }
        NSApp.terminate(nil)
    }
}
