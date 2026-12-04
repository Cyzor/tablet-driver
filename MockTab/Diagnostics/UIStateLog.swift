// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

#if DEBUG
import Combine
import TabletKit
#endif

/// Debug builds only: writes one line per change to the state the panes
/// show, so two builds replaying the same recording can be compared on what
/// the user would see, not only on the events MockTab posts. Off unless the
/// `debugUIStateLog` default holds a file path:
///
///     defaults write com.cyzor.mocktab debugUIStateLog /tmp/ui-state.log
///
/// Each line: uptime, the tablet's key, the value's name, and the value.
/// Touch contacts log their count only when it changes; the live publish
/// runs on a timer, so its frames vary between runs.
@MainActor
enum UIStateLog {
    #if DEBUG
    private static let file = DebugLogFile(defaultsKey: "debugUIStateLog")
    private static var watched: [DeviceInstanceKey: [AnyCancellable]] = [:]
    private static var managerWatch: [AnyCancellable] = []
    private static var lastContactCount = -1
    #endif

    /// Starts watching `manager`, its tablets as they come and go, and the
    /// live touch contacts.
    static func watch(_ manager: TabletManager) {
        #if DEBUG
        guard file.isOn, managerWatch.isEmpty else { return }
        managerWatch = [
            manager.$activeContext.sink { note("-", "activeContext", $0.map { key($0.instanceKey) } ?? "nil") },
            manager.$deviceContexts.sink { watchContexts($0) },
            manager.liveTouch.$contacts.sink { contacts in
                guard contacts.count != lastContactCount else { return }
                lastContactCount = contacts.count
                note("-", "touchContacts", "\(contacts.count)")
            },
        ]
        #endif
    }

    /// Records a value the panes show that no published property carries.
    static func note(_ name: String, _ value: String) {
        #if DEBUG
        note("-", name, value)
        #endif
    }

    #if DEBUG
    private static func note(_ tablet: String, _ name: String, _ value: String) {
        file.append("\(tablet)\t\(name)\t\(value)")
    }

    private static func key(_ k: DeviceInstanceKey) -> String {
        String(format: "%04x/", k.productID) + k.instance
    }

    private static func watchContexts(_ contexts: [DeviceInstanceKey: DeviceContext]) {
        for gone in watched.keys where contexts[gone] == nil {
            watched[gone] = nil
            note(key(gone), "context", "removed")
        }
        for (k, c) in contexts where watched[k] == nil {
            let t = key(k)
            note(t, "context", "added")
            func on<V>(_ p: Published<V>.Publisher, _ name: String) -> AnyCancellable {
                p.sink { note(t, name, String(describing: $0)) }
            }
            watched[k] = [
                on(c.$isConnected, "isConnected"),
                on(c.$transport, "transport"),
                on(c.$pairedProductID, "pairedProductID"),
                on(c.$wirelessLinked, "wirelessLinked"),
                on(c.$batteryPercent, "batteryPercent"),
                on(c.$batteryCharging, "batteryCharging"),
                on(c.$activeToolSerial, "activeToolSerial"),
                on(c.$activeToolIsMouse, "activeToolIsMouse"),
                on(c.$activeToolCode, "activeToolCode"),
                on(c.$lastKnownToolCode, "lastKnownToolCode"),
                on(c.$activeToolID, "activeToolID"),
                on(c.$liveButtons, "liveButtons"),
                on(c.$dialsTurning, "dialsTurning"),
                on(c.$mouseWheelTurning, "mouseWheelTurning"),
            ]
        }
    }
    #endif
}
