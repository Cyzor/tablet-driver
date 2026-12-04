// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CoreGraphics
import os

/// What kind of app an app is, for captures. Names only the kind, so a
/// capture never lists the other apps someone uses.
enum AppFamily: String, Codable, Sendable {
    /// Apple's own apps, `com.apple.*`.
    case apple
    /// Electron, Chromium in an app shell.
    case electron
    /// Chrome and other Chromium browsers, and apps that embed Chromium.
    case chromium
    case other

    private static let cache = OSAllocatedUnfairLock(initialState: [String: AppFamily]())

    /// Electron and Chromium start window drags differently from AppKit
    /// title bars, so a report that only they misbehave is telling.
    static func of(bundleID: String?, bundleURL: URL?) -> AppFamily {
        if bundleID?.hasPrefix("com.apple.") == true { return .apple }
        guard let bundleURL else { return .other }
        let path = bundleURL.path
        if let known = cache.withLock({ $0[path] }) { return known }
        let family = scan(bundleURL)
        cache.withLock { $0[path] = family }
        return family
    }

    private static func scan(_ bundleURL: URL) -> AppFamily {
        let frameworks = bundleURL.appendingPathComponent("Contents/Frameworks")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: frameworks.path)) ?? []
        if names.contains("Electron Framework.framework") { return .electron }
        if names.contains("Chromium Embedded Framework.framework") { return .chromium }
        // Every Chromium app runs pages in a "… (Renderer).app" helper, kept
        // beside the frameworks or in a browser framework's Helpers. Edge
        // renames Chromium's resource packs, so they're no marker.
        if names.contains(where: isRenderer) { return .chromium }
        for name in names where name.hasSuffix(".framework") {
            let helpers = frameworks.appendingPathComponent(name).appendingPathComponent("Helpers")
            let inside = (try? FileManager.default.contentsOfDirectory(atPath: helpers.path)) ?? []
            if inside.contains(where: isRenderer) { return .chromium }
        }
        return .other
    }

    private static func isRenderer(_ name: String) -> Bool {
        name.hasSuffix("(Renderer).app")
    }
}

/// Notes in the capture log what each posted press landed on and whether
/// that window moved by the release. Shows a refused window drag ("stayed"
/// after a long drag near the top) without the capture naming the app.
///
/// Lookups run on a utility queue, never on HIDThread: the window list is a
/// WindowServer round trip.
enum PressTargetProbe {
    private struct Press {
        var window: Int
        var origin: CGPoint
        var point: CGPoint
        var family: AppFamily
        var number: Int64
    }

    private static let queue = DispatchQueue(label: "com.cyzor.mocktab.press-target", qos: .utility)
    private static let pending = OSAllocatedUnfairLock<Press?>(initialState: nil)

    /// HIDThread, from `finalizeAndPost`. Checks the type before the
    /// capture lock, so moves pay nothing.
    static func note(_ event: CGEvent) {
        let type = event.type
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp:
            guard HIDCapture.shared.isCapturing else { return }
        default:
            return
        }
        let point = event.location
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let flags = event.flags
            let number = event.getIntegerValueField(.mouseEventNumber)
            queue.async { down(type, at: point, flags: flags, number: number) }
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            queue.async { up(at: point) }
        default:
            return
        }
    }

    private static func down(_ type: CGEventType, at point: CGPoint, flags: CGEventFlags, number: Int64) {
        let button = type == .leftMouseDown ? "left" : type == .rightMouseDown ? "right" : "other"
        let mods = modifierText(flags)
        guard let hit = window(at: point) else {
            pending.withLock { $0 = nil }
            HIDCapture.shared.recordNote(tag: "MockTab", "press \(button) #\(number)\(mods): no window under it")
            return
        }
        pending.withLock { $0 = Press(window: hit.number, origin: hit.bounds.origin, point: point, family: hit.family, number: number) }
        let below = Int((point.y - hit.bounds.minY).rounded())
        let layer = hit.layer == 0 ? "" : ", layer \(hit.layer)"
        HIDCapture.shared.recordNote(
            tag: "MockTab",
            "press \(button) #\(number)\(mods): \(hit.family.rawValue) window \(hit.number), \(below) pt below its top\(layer)")
    }

    private static func up(at point: CGPoint) {
        guard let press = pending.withLock({ p -> Press? in defer { p = nil }; return p }) else { return }
        let travel = Int(hypot(point.x - press.point.x, point.y - press.point.y).rounded())
        // Window tools that move through Accessibility land a moment after
        // the release; reading at once undercounts them.
        queue.asyncAfter(deadline: .now() + .milliseconds(200)) {
            let moved: String
            if let now = bounds(ofWindow: press.window) {
                let dx = Int((now.minX - press.origin.x).rounded())
                let dy = Int((now.minY - press.origin.y).rounded())
                moved = dx == 0 && dy == 0 ? "stayed" : "moved \(dx), \(dy) pt"
            } else {
                moved = "closed"
            }
            HIDCapture.shared.recordNote(
                tag: "MockTab",
                "release #\(press.number) after \(travel) pt: \(press.family.rawValue) window \(press.window) \(moved)")
        }
    }

    private static func window(at point: CGPoint) -> (number: Int, bounds: CGRect, layer: Int, family: AppFamily)? {
        let own = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                  let layer = w[kCGWindowLayer as String] as? Int, layer < 1000,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary), rect.contains(point),
                  let number = w[kCGWindowNumber as String] as? Int
            else { continue }
            if let alpha = w[kCGWindowAlpha as String] as? Double, alpha == 0 { continue }
            let app = NSRunningApplication(processIdentifier: pid)
            // The Dock keeps a screen-sized overlay above every app that
            // clicks pass through, and WindowServer's own indicators have
            // no bundle. Neither is what a press lands on.
            guard let id = app?.bundleIdentifier, id != "com.apple.dock" else { continue }
            return (number, rect, layer, AppFamily.of(bundleID: app?.bundleIdentifier, bundleURL: app?.bundleURL))
        }
        return nil
    }

    private static func bounds(ofWindow number: Int) -> CGRect? {
        let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number)) as? [[String: Any]] ?? []
        guard let dict = list.first?[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: dict as CFDictionary)
    }

    private static func modifierText(_ flags: CGEventFlags) -> String {
        let text = [(CGEventFlags.maskControl, "⌃"), (.maskAlternate, "⌥"), (.maskShift, "⇧"), (.maskCommand, "⌘")]
            .filter { flags.contains($0.0) }.map(\.1).joined()
        return text.isEmpty ? "" : " " + text
    }
}
