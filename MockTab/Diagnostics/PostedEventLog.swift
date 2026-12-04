// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import os

/// Debug builds only: writes one line per event MockTab posts, so two builds
/// replaying the same recording can be compared event by event. Off unless
/// the `debugPostedEventLog` default holds a file path:
///
///     defaults write com.cyzor.mocktab debugPostedEventLog /tmp/posted.log
///
/// Lines go out about once a second, appended, and the file reopens each
/// time, so a script can move it aside between runs.
enum PostedEventLog {
    #if DEBUG
    private static let path = UserDefaults.standard.string(forKey: "debugPostedEventLog")
    private static let pending = OSAllocatedUnfairLock(initialState: "")
    private static let queue = DispatchQueue(label: "com.cyzor.mocktab.posted-event-log", qos: .utility)
    private static let timer: DispatchSourceTimer? = {
        guard path != nil else { return nil }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { flush() }
        t.resume()
        return t
    }()
    #endif

    /// Records `event` as it's about to be posted.
    static func note(_ event: CGEvent) {
        #if DEBUG
        guard path != nil else { return }
        _ = timer
        let line = describe(event)
        pending.withLock { $0 += line + "\n" }
        #endif
    }

    #if DEBUG
    private static func flush() {
        guard let path else { return }
        let text = pending.withLock { p -> String in defer { p = "" }; return p }
        guard !text.isEmpty else { return }
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        handle.seekToEndOfFile()
        handle.write(Data(text.utf8))
        try? handle.close()
    }

    /// Uptime, then the fields a replay should repeat exactly.
    private static func describe(_ e: CGEvent) -> String {
        func f(_ v: Double) -> String { String(format: "%.2f", v) }
        func g(_ v: Double) -> String { String(format: "%.4f", v) }
        func i(_ field: CGEventField) -> Int64 { e.getIntegerValueField(field) }
        func d(_ field: CGEventField) -> Double { e.getDoubleValueField(field) }
        let modifiers = e.flags.rawValue & 0x00FF_0000
        var fields = [
            f(ProcessInfo.processInfo.systemUptime),
            "type=\(e.type.rawValue)",
            "x=\(f(e.location.x))", "y=\(f(e.location.y))",
            "mods=\(String(modifiers, radix: 16))",
        ]
        switch e.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
             .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            fields += ["button=\(i(.mouseEventButtonNumber))", "clicks=\(i(.mouseEventClickState))",
                       "subtype=\(i(.mouseEventSubtype))", "pressure=\(g(d(.mouseEventPressure)))"]
            if i(.mouseEventSubtype) == 1 {  // tablet point
                fields += ["tilt=\(g(d(.tabletEventTiltX))),\(g(d(.tabletEventTiltY)))",
                           "rotation=\(g(d(.tabletEventRotation)))",
                           "buttons=\(i(.tabletEventPointButtons))"]
            }
        case .tabletPointer:
            fields += ["point=\(i(.tabletEventPointX)),\(i(.tabletEventPointY))",
                       "pressure=\(g(d(.mouseEventPressure)))",
                       "tilt=\(g(d(.tabletEventTiltX))),\(g(d(.tabletEventTiltY)))",
                       "rotation=\(g(d(.tabletEventRotation)))", "buttons=\(i(.tabletEventPointButtons))"]
        case .tabletProximity:
            fields += ["enter=\(i(.tabletProximityEventEnterProximity))",
                       "pointer=\(i(.tabletProximityEventPointerType))",
                       "serial=\(i(.tabletProximityEventPointerID))"]
        case .scrollWheel:
            fields += ["dy=\(i(.scrollWheelEventPointDeltaAxis1))", "dx=\(i(.scrollWheelEventPointDeltaAxis2))",
                       "lines=\(i(.scrollWheelEventDeltaAxis1)),\(i(.scrollWheelEventDeltaAxis2))",
                       "phase=\(i(.scrollWheelEventScrollPhase))", "momentum=\(i(.scrollWheelEventMomentumPhase))"]
        case .keyDown, .keyUp, .flagsChanged:
            fields += ["key=\(i(.keyboardEventKeycode))"]
        default:
            break
        }
        return fields.joined(separator: "\t")
    }
    #endif
}
