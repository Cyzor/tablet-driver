// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

// The pen thread reads a snapshot of the settings. A profile or app switch sets
// about 80 of them. MockTab rebuilds the snapshot once, with every new value in
// place, and never leaves a change out.
//
// `DeviceContext` can't be compiled here. `Watcher` listens to the real
// settings as its `observeInjectionSnapshot()` does.

import AppKit
import Combine
import Foundation
import TabletKit

let ud = UserDefaults.standard
let domain = ProcessInfo.processInfo.processName
let paint = "com.example.paint"
let ownID = Bundle.main.bundleIdentifier ?? ""

@MainActor final class Watcher {
    private(set) var snapshots: [InjectionSnapshot] = []
    /// Changes announced by the settings and the pen in use.
    private(set) var announced = 0
    /// Runs during a rebuild, after it takes the snapshot.
    var onRebuild: () -> Void = {}
    private var cancellables: Set<AnyCancellable> = []

    init(_ settings: TabletSettings) {
        settings.changesIncludingPen
            .sink { [unowned self] in announced += 1 }
            .store(in: &cancellables)
        settings.changesIncludingPen
            .oncePerRunLoopTurn()
            .sink { [unowned self] in
                snapshots.append(settings.makeInjectionSnapshot())
                onRebuild()
            }
            .store(in: &cancellables)
    }

    func stop() { cancellables.removeAll() }
    func forget() { snapshots = []; announced = 0 }
}

/// The pen in use's Drag Threshold. With no pen seen, that's the tablet's own.
extension TabletSettings {
    var dragThreshold: Double {
        get { activeTool.dragThreshold }
        set { activeTool.dragThreshold = newValue }
    }
}
extension InjectionSnapshot { var dragThreshold: Double { activeTool.dragThreshold } }

@MainActor func fresh() -> TabletSettings {
    ud.removePersistentDomain(forName: domain)
    let s = TabletSettings(productID: 0x0358)
    s.handleAppOverrideActivation(bundleID: ownID)
    return s
}

/// Lets the run loop turn once, without waiting. `.default` is its mode while
/// nothing tracks the mouse. False when it couldn't run in that mode.
@MainActor @discardableResult func turn(_ mode: RunLoop.Mode = .default) -> Bool {
    RunLoop.main.run(mode: mode, before: .distantPast)
}
@MainActor func settle() { for _ in 0..<5 { turn() } }

MainActor.assumeIsolated {
    _ = NSApplication.shared  // without it, the run loop has no tracking mode

    // 1. A profile switch: one rebuild, holding the profile's settings for the
    // tablet and for the pen.
    do {
        let s = fresh()
        s.saveAsProfile(name: "A"); let a = s.activeProfile!
        s.touchSensitivity = 2; s.activeTool.smoothingStrength = 0.5; s.touchRingActiveSlotIndex = 2
        s.activate(nil)
        let w = Watcher(s); settle(); w.forget()
        let before = s.makeInjectionSnapshot()
        s.activate(a); settle()
        expect(w.announced > 50, "a switch announces every setting — got \(w.announced)")
        expectEqual(w.snapshots.count, 1, "but rebuilds once")
        expect(w.snapshots.first == s.makeInjectionSnapshot() && w.snapshots.first != before, "with everything in place")
        expectEqual(w.snapshots.first?.touchSensitivity, 2, "the tablet's settings")
        expectEqual(w.snapshots.first?.activeTool.smoothingStrength, 0.5, "the pen's")
        w.forget(); s.activate(nil); settle()
        expect(w.snapshots == [before], "and going back is one rebuild too")
    }

    // 2. An app switch: one rebuild to or from an app with settings, none
    // between apps without.
    do {
        let s = fresh()
        s.addAppOverride(bundleID: paint, appName: "Paint"); s.dragThreshold = 7; s.selectAppOverride(bundleID: nil)
        let w = Watcher(s); settle(); w.forget()
        s.handleAppOverrideActivation(bundleID: "com.example.mail"); settle()
        expectEqual(w.snapshots.count, 0, "nothing changes for an app without settings")
        s.handleAppOverrideActivation(bundleID: paint); settle()
        expect(w.snapshots.map(\.dragThreshold) == [7], "one rebuild for an app with some")
        w.forget()
        s.handleAppOverrideActivation(bundleID: "com.example.mail"); settle()
        expect(w.snapshots.map(\.dragThreshold) == [s.dragThreshold] && s.dragThreshold != 7, "and one back")
    }

    // 3. Changes in different turns each arrive: the last is never missed.
    do {
        let s = fresh(), w = Watcher(s); settle(); w.forget()
        for value in [3.0, 4, 5] { s.dragThreshold = value; settle() }
        expect(w.snapshots.map(\.dragThreshold) == [3, 4, 5], "one rebuild a turn")
        for value in [6.0, 7, 8] { s.dragThreshold = value }
        settle()
        expect(w.snapshots.map(\.dragThreshold) == [3, 4, 5, 8], "one for a turn with three changes")
    }

    // 4. A change made during a rebuild gets a rebuild of its own.
    do {
        let s = fresh(), w = Watcher(s); settle(); w.forget()
        w.onRebuild = { if s.dragThreshold == 3 { s.dragThreshold = 4 } }
        s.dragThreshold = 3; settle()
        expect(w.snapshots.map(\.dragThreshold) == [3, 4], "neither is missed")
    }

    // 5. The pen in use when the tablet connects counts from the start.
    do {
        let s = fresh(), w = Watcher(s); settle(); w.forget()
        s.activeTool.smoothingStrength = 0.4; settle()
        expect(w.snapshots.map(\.activeTool.smoothingStrength) == [0.4], "its changes arrive")
    }

    // 6. Another pen takes over while a change to the first waits for a
    // rebuild: later changes to the tablet and to the new pen still arrive.
    do {
        let s = fresh(), w = Watcher(s)
        let first = s.toolSettings(forID: "0x1"), second = s.toolSettings(forID: "0x2")
        s.activeTool = first; settle(); w.forget()
        first.smoothingStrength = 0.3
        s.activeTool = second
        settle()
        expectEqual(w.snapshots.count, 1, "the change and the new pen share a rebuild")
        expect(w.snapshots.last == s.makeInjectionSnapshot(), "made for the new pen")
        second.smoothingStrength = 0.6; settle()
        expectEqual(w.snapshots.last?.activeTool.smoothingStrength, 0.6, "the new pen's changes arrive")
        s.touchSensitivity = 3; settle()
        expectEqual(w.snapshots.last?.touchSensitivity, 3, "and the tablet's")
        w.forget(); first.smoothingStrength = 0.1; settle()
        expectEqual(w.snapshots.count, 0, "the first pen's no longer count")
    }

    // 7. Unplugged while a change waits: nothing arrives after that, and
    // plugging in again starts over.
    do {
        let s = fresh(), w = Watcher(s); settle(); w.forget()
        s.dragThreshold = 3; w.stop(); settle()
        expectEqual(w.snapshots.count, 0, "a stopped watcher stays quiet")
        let again = Watcher(s); settle(); again.forget()
        s.dragThreshold = 4; settle()
        expect(again.snapshots.map(\.dragThreshold) == [4], "a new one hears the next change")
        expectEqual(w.snapshots.count, 0, "and the old one doesn't")
    }

    // 8. While a slider or a menu tracks the mouse, changes wait, then share
    // one rebuild with the last value.
    do {
        let s = fresh(), w = Watcher(s); settle(); w.forget()
        var turns = 0
        for value in 1...20 { s.dragThreshold = Double(value); turns += turn(.eventTracking) ? 1 : 0 }
        expect(turns == 20 && w.snapshots.isEmpty, "none during tracking — got \(w.snapshots.count) in \(turns) turns")
        settle()
        expect(w.snapshots.map(\.dragThreshold) == [20], "one after it, with the final value")
    }

    // 9. Each subscriber waits for its own turn, so one can't use up another's.
    do {
        let changes = PassthroughSubject<Void, Never>(), shared = changes.oncePerRunLoopTurn()
        var a = 0, b = 0
        let both = [shared.sink { a += 1 }, shared.sink { b += 1 }]
        changes.send(); changes.send(); settle()
        expect(a == 1 && b == 1, "both hear the change once — got \(a) and \(b)")
        withExtendedLifetime(both) {}
    }

    // 10. A delivery that's stuck doesn't block later changes: here, behind
    // work that runs the run loop itself.
    do {
        let s = fresh(), w = Watcher(s); settle(); w.forget()
        var during: [Double] = []
        RunLoop.main.perform {
            MainActor.assumeIsolated { s.dragThreshold = 4; settle(); during = w.snapshots.map(\.dragThreshold) }
        }
        s.dragThreshold = 3
        settle()
        expect(during == [4], "the later change arrives meanwhile — got \(during)")
        expectEqual(w.snapshots.count, 1, "and the stuck one adds nothing")
    }
}

ud.removePersistentDomain(forName: domain)
finish()
