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
    private static let file = DebugLogFile(defaultsKey: "debugPostedEventLog")
    #endif

    /// Records `event` as it's about to be posted.
    static func note(_ event: CGEvent) {
        #if DEBUG
        guard file.isOn else { return }
        file.append(describe(event))
        #endif
    }

    #if DEBUG
    /// The fields a replay should repeat exactly.
    private static func describe(_ e: CGEvent) -> String {
        func f(_ v: Double) -> String { String(format: "%.2f", v) }
        func g(_ v: Double) -> String { String(format: "%.4f", v) }
        func i(_ field: CGEventField) -> Int64 { e.getIntegerValueField(field) }
        func d(_ field: CGEventField) -> Double { e.getDoubleValueField(field) }
        let modifiers = e.flags.rawValue & 0x00FF_0000
        var fields = [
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
                       "serial=\(i(.tabletProximityEventPointerID))",
                       "pen=\(i(.tabletProximityEventVendorPointerSerialNumber))",
                       "uid=\(i(.tabletProximityEventVendorUniqueID))",
                       "kind=\(String(i(.tabletProximityEventVendorPointerType), radix: 16))",
                       "can=\(String(i(.tabletProximityEventCapabilityMask), radix: 16))"]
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
