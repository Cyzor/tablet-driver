// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import IOKit.hid
import TabletKit

// MARK: - Device Mode Init

/// One device-mode init attempt made during a capture session.
///
/// Modern Wacom devices boot emitting a reduced (or no) pen stream until the
/// host writes a data-mode feature report; a read-only capture then records
/// nothing useful and looks like "the device reports no tilt". Legacy families
/// use feature report `0x02` value `2`; on current `HID_GENERIC` devices the
/// report ID is whatever carries the vendor DATAMODE usage (`0xff0d1002`), and
/// on Precision-Touchpad-style multitouch interfaces the standard Device Mode
/// usage (`0x0d`/`0x52`) plays the same role. Either must be read out of the raw
/// descriptor — IOKit surfaces those fields as `usage 0x00`, so the element
/// list can't reveal it. Hence the manual entry: a tester with modern hardware
/// can try candidate report IDs and ship the outcome back in the capture file.
/// See Notes/Wacom-Mode-Switching.md.
struct CaptureInitReport: Codable, Identifiable {
    let reportID: Int
    let value: Int
    let succeeded: Bool
    /// `IOReturn` as hex when the write failed; nil on success.
    var ioReturn: String?
    /// True for writes the driver made on its own (`initSteps` at open and the
    /// idle-recovery retries), false for a manual send from the capture UI. An
    /// automatic failure means the tablet was never armed, so every other
    /// observation in that file describes a device in reduced reporting mode.
    /// Optional so older captures decode unchanged.
    var automatic: Bool?
    /// Primary usage page of the interface written to, hex. The PTK-870
    /// failure was about targeting — the vendor (`0xFFD1`) and pen (`0x0001`)
    /// interfaces both declare feature reports, but only the latter accepts
    /// DataMode — so a failed write is meaningless without it.
    var interfaceUsagePage: String?

    var id: String { "\(reportID)-\(value)-\(ioReturn ?? "ok")" }

    var reportIDHex: String { String(format: "0x%02X", reportID) }
    var valueHex: String { String(format: "0x%02X", value) }
}

/// One read the driver made while setting a tablet up, and the reply.
///
/// With the descriptor, these are what a replay needs to stand in for the
/// tablet at connect.
struct CaptureInitRead: Codable {
    /// "mode read-back", "hardware serial", or "touch mode".
    let purpose: String
    let reportID: Int
    /// `IOReturn` as hex when the read failed; nil on success.
    var ioReturn: String?
    /// The reply as hex, empty when nothing came back. A hardware serial's
    /// serial bytes are zeroed.
    let reply: String
    /// Primary usage page of the interface read, hex.
    var interfaceUsagePage: String?
}

/// Reports of one ID that decoded to nothing. `changingBytes` stops
/// at `enough`, more than an idle status stream changes.
struct CaptureUnreadReports: Codable, Equatable, Sendable {
    static let enough = 4
    var count: Int
    var changingBytes: Int
}

/// A pen the tablet sensed without identifying it: reports with position
/// only. `longestSeconds` is the longest unbroken stretch.
struct CaptureSenseOnlyPen: Codable {
    let reports: Int
    let longestSeconds: Double
}

// MARK: - Capture Result

/// Output of a capture session. Records every report ID seen and, for each,
/// which byte positions varied and what values they took.
///
/// Consumed by `TabletKit/tools/triage-discovery.py` and read by hand when adding a new
/// device to the registry.
struct CaptureResult: Codable {
    /// Format history. Every field added since 8 is optional or defaults to
    /// zero, so older readers and files still decode.
    /// - 5: `byteStats` replaces `byteSampleValues`; adds `maxLength`,
    ///   `lengthVaried`, `optionalBytes`, and `observedToolCodes`.
    /// - 6: `byteStatsByDiscriminator`, byte stats split by byte 1, for IDs
    ///   that carry more than one packet shape.
    /// - 7: `interfaces`, every interface of the device recorded at once.
    /// - 8: `touchSettings` and `touchPipeline`.
    /// - 9: gesture toggles in `touchSettings`; scroll wind-down and
    ///   momentum counters in `touchPipeline`.
    /// - 10: `appVersion` and `appBuildDate`; `penProximityForcedExits` and
    ///   `palmRejectionBrokeTwoFingerFrames`.
    /// - 11: `touchOnsetDelayMs` and the onset-window counters.
    /// - 12: `twoFingerResolvedBoth` and `twoFingerLateJoins`.
    /// - 13: `bluetoothLink`, signal samples for Bluetooth devices; distrust
    ///   them when `addressLikelyWrong` is set.
    /// - 14: the top-level `reports` come from the interface that declares
    ///   pen fields, not the first to attach; adds `arrivalGaps`.
    /// - 15: `tabletOrientationRawValue`.
    /// - 16: `findings`, derived at export.
    /// - 17: `appSettings`, recorded for every vendor; `interfaces` entries
    ///   gain `productID` and `deviceName`.
    /// - 18: `observedPenActivity`.
    /// - 19: `hardwareSurvey`: displays with their DDC/CI answers, and the
    ///   USB devices around each tablet.
    /// - 20: `epicProvider` per display.
    /// - 21: `settingsIdentity`, `appEnvironment`, and more touch counts.
    /// - 22: palm diagnostics in the touch pipeline.
    /// - 23: `ddcReadProbes` per display.
    /// - 24: `appSettings.penBindings`.
    /// - 25: settings come from the recorded tablet; adds
    ///   `settingsIdentity.windowProductID` and `knownTablets`.
    /// - 26: `coverage`; `bluetoothLink` no longer carries an address.
    /// - 27: `initReads`.
    /// - 28: `appEnvironment.otherMockTabCopies` and `competingDrivers`.
    /// - 29: `appSettings.penBindings` from the pen in use at the end, with
    ///   `penBindingSources` and `penBindingsTool`.
    /// - 30: `competingDrivers` holds process names and bundle IDs;
    ///   `appEnvironment.otherWacomApps`.
    /// - 31: `appSettings.penDeadBand`.
    /// - 32: `appEnvironment.macOSVersion` and `architecture`.
    /// - 33: the primary entry in `interfaces` leaves out `reports` and
    ///   `hidReportDescriptor`; the top level holds them.
    /// - 34: `senseOnlyPen`.
    /// - 35: `appSettings.appOverrides`, and log notes for each posted
    ///   press and release (target kind, offset from the window top, and
    ///   whether the window moved).
    /// - 36: `appSettings` pressure curve and smoothing come from the pen
    ///   named in `penBindingsTool`, not the tablet-wide values.
    /// - 37: `settingsIdentity` profile and override counts, and `lastImport`.
    /// - 38: `unreadReports`; `everSeenTools` lists this tablet's tools only.
    ///   Before, it listed every tablet's. `observedToolCodes` no longer
    ///   misses pens on a tablet whose reports arrive on another interface
    ///   than the one it connected through, such as the Xencelabs Medium.
    var captureVersion: Int = 38
    /// App marketing version and build-date stamp (`MockTabBuildDate` from the
    /// bundle) of the binary that recorded this capture. Nil only if the keys
    /// are somehow absent.
    var appVersion: String?
    var appBuildDate: String?
    let capturedAt: Date
    let mode: String  // always "discovery", which triage reads
    let duration: TimeInterval
    let deviceInfo: CaptureDeviceRecord
    /// The primary interface's reports: the pen interface when there is one
    /// (`captureVersion` 14+ picks it by descriptor contents). Triage reads
    /// this block, so it repeats `interfaces[0]` when there are several.
    var reports: [String: CaptureReportSummary]
    /// Likewise the primary interface's descriptor.
    var hidReportDescriptor: LiveHIDDescriptorInspector.Parsed?
    /// Every interface recorded, primary first — present only when there was
    /// more than one, so single-interface captures (the overwhelming majority)
    /// stay byte-for-byte the shape they always were.
    var interfaces: [CaptureInterface]?
    /// Device-mode init writes attempted during the session, in order, both
    /// the automatic `initSteps` sent at open and any the tester triggered by
    /// hand — `automatic` tells them apart. Empty only when neither happened.
    var initReports: [CaptureInitReport]?
    /// Setup reads the driver made since launch, oldest first. Nil when
    /// there were none.
    var initReads: [CaptureInitRead]?
    /// Wacom tool codes observed while collecting, as hex (e.g. `0x0802` pen,
    /// `0x080A` eraser). The clearest evidence of which tools a device reports
    /// distinctly, which no amount of byte-level analysis recovers on its own.
    var observedToolCodes: [String]?
    /// Tools this app has ever recorded for this tablet, from the persisted
    /// device registry, not from this session. `observedToolCodes` says
    /// whether a pen was used while recording; this says whether the tablet
    /// has ever seen one, which tells an unused pen from an undetected one.
    var everSeenTools: [String]?
    /// True when a decoder read at least one pen frame in proximity or under
    /// pressure this session, from `CaptureActivityProbe`.
    ///
    /// Distinct from `observedToolCodes`, which only fills from a tool-identity
    /// frame: a protocol that carries no tool code (Wacom One S report 0x1F)
    /// leaves that empty however much the pen is used, so tool codes alone
    /// cannot answer "was a pen used". Both findings below read this instead.
    var observedPenActivity: Bool?
    /// Reports from this tablet that decoded to nothing, by report ID. Nil
    /// when there were none. A working tablet sends some, such as status.
    var unreadReports: [String: CaptureUnreadReports]?
    /// Reports of a pen the tablet sensed but never identified, and the
    /// longest stretch of them. Nil when there were none.
    var senseOnlyPen: CaptureSenseOnlyPen?
    /// The touch-related settings in force during the session. Present only
    /// for a device whose spec declares finger touch — on everything else
    /// these settings are inert and would be misleading noise.
    var touchSettings: CaptureTouchSettings?
    /// Mapping and pen-feel settings in force during the session. Recorded
    /// for every device, unlike `touchSettings` — see `CaptureAppSettings`.
    var appSettings: CaptureAppSettings?
    /// Where this tablet's settings are stored — see `CaptureSettingsIdentity`.
    var settingsIdentity: CaptureSettingsIdentity?
    /// Every tablet the app remembers, connected or not. A capture otherwise
    /// lists only what's attached, so a window left open on a tablet that
    /// isn't connected left no trace of that tablet in the file.
    var knownTablets: [CaptureKnownTablet]?
    /// Permissions and install location — see `CaptureAppEnvironment`.
    var appEnvironment: CaptureAppEnvironment?
    /// Per-stage tallies of what the touch injection pipeline did with the
    /// contacts it decoded. Present only when the pipeline saw at least one
    /// frame, so a pen-only session doesn't carry a block of zeroes.
    var touchPipeline: CaptureTouchPipeline?
    /// RSSI/link-quality samples taken during the session, Bluetooth only.
    /// See `captureVersion` 13's doc line for the address-match caveat.
    var bluetoothLink: CaptureBluetoothLink?
    /// Displays and USB hardware around the tablet, read once when the
    /// capture starts. See `HardwareSurveyProbe`.
    var hardwareSurvey: CaptureHardwareSurvey?
    /// Precomputed observations for triage — see `CaptureFinding`. Omitted
    /// when nothing notable was found, so a clean capture doesn't carry an
    /// empty block.
    var findings: [CaptureFinding]?
    /// Each feature the registry claims for this model, how well it's
    /// proven, and whether this session exercised it. Nil for unknown models.
    var coverage: [CaptureFeatureCoverage]?
    var notes: String?
    var submitterContact: String?
}

/// What `HardwareSurveyProbe` found. Read-only by construction: DDC/CI
/// traffic is limited to Get VCP Feature and Capabilities requests.
struct CaptureHardwareSurvey: Codable {
    var displays: [CaptureDisplay]
    var usbDevices: [CaptureUSBDevice]
}

struct CaptureDisplay: Codable {
    var name: String?
    /// EDID vendor and product, hex.
    let vendorID: String
    let productID: String
    /// `answered`, `noReply` (transport found, panel silent), or
    /// `noTransport` (no DDC path from this Mac: Intel, or no AV service).
    var ddc: String
    /// Whether the Mac sees an HDMI sink. Some Macs' HDMI ports don't pass
    /// DDC/CI through.
    var hdmi: Bool?
    /// Display-port controller class behind this display (Apple silicon).
    /// `AppleDCPMCDP29XX` is the Mac's own HDMI port; anything else is a
    /// USB-C/Thunderbolt DisplayPort link, possibly adapted to HDMI.
    var epicProvider: String?
    /// I2C address that answered, hex.
    var ddcAddress: String?
    /// Which checksum the panel accepted: `spec` (0x6E^0x51^…) or `short`
    /// (0x6E^…, what the August probe used).
    var ddcChecksum: String?
    /// VCP code (hex) → value, for codes that replied with a nonzero max.
    /// Every code the capabilities string advertises, minus write-only ones.
    var vcp: [String: CaptureVCPValue]?
    /// MCCS capabilities string, as far as it could be read.
    var capabilities: String?
    /// One brightness read per read offset, no retries.
    var ddcReadProbes: [CaptureDDCProbe]?
}

struct CaptureDDCProbe: Codable {
    /// I2C read offset, hex.
    let readOffset: String
    /// `ok`, `writeFailed`, `readFailed`, `badChecksum`, or `wrongReply`
    /// (checksum fine, but not a brightness reply).
    let result: String
    /// The reply as read, hex; absent when the write or read failed.
    var reply: String?
}

struct CaptureVCPValue: Codable {
    let current: Int
    let max: Int
}

struct CaptureUSBDevice: Codable {
    let vendorID: String
    let productID: String
    var name: String?
    let locationID: String
    /// Why it's listed: `tablet` (Wacom or Xencelabs), `bridgeChip`
    /// (FTDI, Silicon Labs, TI), `hub` (the hub a tablet hangs from, climbed
    /// through the vendor's own internal hubs), or `underHub` (anything else
    /// in that hub's tree).
    let reason: String
    /// Driver classes attached below the device, e.g. `AppleUSBFTDI`.
    var drivers: [String]
}

/// RSSI and link-quality summary for a Bluetooth capture session. See
/// `BluetoothLinkMonitor` for how it's gathered and the address-match
/// caveat this block exists to carry along with the numbers.
struct CaptureBluetoothLink: Codable {
    // The address used to find the device is left out: it identifies the
    // tablet, like a serial.
    let sampleCount: Int
    let disconnectedSampleCount: Int
    /// True if the resolved device's own `isConnected` state ever disagreed
    /// with the fact that reports were actively arriving from some
    /// Bluetooth tablet during this session. When true, treat every other
    /// field in this block as describing the wrong device.
    let addressLikelyWrong: Bool
    let rssiMin: Int?
    let rssiMax: Int?
    let rssiAvg: Double?
    let rawRSSIMin: Int?
    let rawRSSIMax: Int?
    let rawRSSIAvg: Double?
}

/// One claimed feature of the recorded model.
struct CaptureFeatureCoverage: Codable {
    let feature: String
    /// The registry's evidence level: claimed, sourced, recorded, or hardware.
    let level: String
    /// Nil for features a session can't show, such as key displays.
    var exercised: Bool?
}

/// One precomputed observation, for whoever triages the file. Facts that
/// otherwise need comparing keys across every interface, such as declared
/// reports that never arrived.
///
/// Observations, never verdicts: "these declared reports never arrived" is a
/// fact; "the pen is broken" would be wrong for a user who never touched it
/// down.
struct CaptureFinding: Codable {
    /// Stable machine-readable kind, so tooling can group findings without
    /// parsing prose.
    let kind: String
    /// Which device this is about, as hex product ID — findings now span a
    /// whole desk, not one tablet.
    var productID: String?
    /// One plain sentence stating the observation.
    let detail: String
}

/// Derive triage observations from a finished result.
///
/// A free function, not a `CaptureEngine` method: it needs no device, session
/// or main actor, which lets `tools/tests/capture-findings-tests` run it
/// against real capture files without linking AppKit. Collects nothing new.
func captureFindings(for result: CaptureResult) -> [CaptureFinding] {
    var found: [CaptureFinding] = []
    let pid = result.deviceInfo.productID

    // Every interface — the silent one is usually the interesting one.
    // Each interface carries its own product ID: a whole-desk capture spans
    // several devices, and tagging all of them with the primary's misattributes.
    let switchedPages = Set((result.initReports ?? []).compactMap { report in
        report.succeeded ? report.interfaceUsagePage : nil
    })
    var switchedLabels: [String: Bool] = [:]
    let allInterfaces:
        [(LiveHIDDescriptorInspector.Parsed?, [String: CaptureReportSummary], String?, String)] =
        result.interfaces.map { list in
            list.map { iface in
                // Named so several findings from one device don't read as
                // the same line repeated.
                let label = [iface.usagePage, iface.usage]
                    .compactMap { $0 }
                    .joined(separator: "/")
                switchedLabels[label] = iface.usagePage.map { switchedPages.contains($0) } ?? false
                let primary = iface.isPrimary
                return (
                    iface.hidReportDescriptor ?? (primary ? result.hidReportDescriptor : nil),
                    iface.reports ?? (primary ? result.reports : [:]),
                    label.isEmpty ? nil : label,
                    iface.productID ?? pid)
            }
        } ?? [(result.hidReportDescriptor, result.reports, nil, pid)]

    for (descriptor, reports, interfaceLabel, interfacePID) in allInterfaces {
        guard let descriptor else { continue }
        // Descriptor keys are "<direction>:0x<id>", `reports` bare "0x<id>"
        // — same ID formatting, so removing the prefix is enough.
        let declared = descriptor.reports.keys
            .filter { $0.hasPrefix("input:") }
            .map { String($0.dropFirst("input:".count)) }
        let observed = Set(reports.keys)
        let missing = declared.filter { !observed.contains($0) }.sorted()
        guard !missing.isEmpty else { continue }
        let noun: String = missing.count == 1 ? "report" : "reports"
        let list: String = missing.joined(separator: ", ")
        let seconds: String = String(format: "%.1f", result.duration)
        let on: String = interfaceLabel.map { " on interface \($0)" } ?? ""
        var detail: String =
            "Declared input \(noun) \(list)\(on) never arrived during \(seconds)s."
        // A mode switch replaces the default-mode report stream, so silence
        // there is expected (DTH-2700 touch: 0x88 gives way to 0x81).
        if switchedLabels[interfaceLabel ?? ""] == true {
            detail += " A mode switch succeeded on this interface, so reports it only sends in"
                + " its default mode are expected to stay silent."
        }
        found.append(
            CaptureFinding(
                kind: "declaredReportsNeverObserved", productID: interfacePID, detail: detail))
    }

    // Position without tip, buttons, or identity: the pen moves the cursor
    // but can't click, which no other field shows.
    let senseOnly = result.senseOnlyPen.map { $0.longestSeconds >= 1 } ?? false
    if let pen = result.senseOnlyPen, senseOnly {
        found.append(
            CaptureFinding(
                kind: "penSensedWithoutIdentity",
                productID: pid,
                detail: String(
                    format: "The tablet sensed the pen without identifying it for up to %.1f s at a time "
                        + "(%d reports). Those reports carry position only, with no tip, pressure, side "
                        + "buttons, or pen identity, so the pen could move the cursor but not click.",
                    pen.longestSeconds, pen.reports)))
    }

    // Reports arrived but none decoded as a pen. Without this, a decoder that
    // rejects every pen report reads as a pen nobody used. A pen in range
    // sends over a hundred a second, and its position, pressure, and tilt
    // change many bytes; an idle status stream changes one or two. Only the
    // unread reports count, since touch and keys can share their ID.
    let unread = (result.unreadReports ?? [:]).filter { $0.value.changingBytes >= CaptureUnreadReports.enough }
    let penUnread = !senseOnly && result.observedPenActivity != true
        && (result.observedToolCodes?.isEmpty ?? true) && unread.values.reduce(0) { $0 + $1.count } >= 50
    if penUnread {
        let list = unread.sorted { $0.key < $1.key }.map { "\($0.value.count) of \($0.key)" }.joined(separator: ", ")
        found.append(
            CaptureFinding(
                kind: "reportsNotRead",
                productID: pid,
                detail: "MockTab read no pen, but this tablet sent reports it got nothing from: \(list). "
                    + "If the pen was used, MockTab failed to read it, which is a fault in MockTab "
                    + "and not in the tablet or the pen."))
    }

    // Already in `notes` as prose; here as a structured fact.
    if result.observedToolCodes?.isEmpty ?? true {
        found.append(
            CaptureFinding(
                kind: "noToolCodeObserved",
                productID: pid,
                detail: {
                    let base = "No pen tool code was observed during this capture. "
                    // Pen frames decoded, so the absence is about the protocol
                    // carrying no tool code — not about pen detection. Saying
                    // otherwise tells a reporter whose pen works that it was
                    // never seen.
                    if senseOnly {
                        return base
                            + "The tablet sensed the pen but never identified it; see penSensedWithoutIdentity."
                    }
                    if penUnread {
                        return base + "Reports arrived that MockTab could not read; see reportsNotRead."
                    }
                    if result.observedPenActivity == true {
                        return base
                            + "Pen frames were decoded regardless, so this device reports no "
                            + "tool identity rather than having gone undetected."
                    }
                    switch result.everSeenTools {
                    case .some(let tools) where !tools.isEmpty:
                        // The registry remembers a pen, so the hardware has
                        // reported one before — this session simply didn't use
                        // it. That rules out the alarming reading outright.
                        return base
                            + "This app has recorded \(tools.count) tool(s) for this tablet "
                            + "previously (\(tools.joined(separator: ", "))), so the pen has "
                            + "been detected before and was just not used while recording."
                    case .some:
                        return base
                            + "This app has never recorded any tool for this tablet, across "
                            + "every session — so either a pen has never been used with it, "
                            + "or one has been used and never detected."
                    case .none:
                        return base
                            + "Either no pen entered proximity, or the tablet never reported "
                            + "one — this file cannot tell those apart."
                    }
                }()))
    }

    // What the session never exercised. A capture records what arrived; it
    // cannot record what the tester meant to try, so a whole subsystem sitting
    // at zero reads identically to a broken one. Naming the untested ones up
    // front is what stops a reader inferring a fault from an untouched
    // control: on issue #14 nine captures across a week showed no pen report,
    // which was read as evidence about the pen until it turned out no capture
    // had ever involved picking it up.
    var untested: [String] = []
    // Decoded frames, not tool codes — a tool code is absent for a whole
    // protocol family whose pen works fine.
    if result.observedPenActivity != true, !senseOnly, !penUnread, result.observedToolCodes?.isEmpty ?? true {
        untested.append("the pen")
    }
    let sawTouch = (result.interfaces ?? []).contains { iface in
        iface.sampleCount > 0 && iface.usagePage != "0x0001"
    }
    // Touch can share the pen's interface (Bluetooth containers), so decoded
    // contacts count too.
    let decodedTouch = (result.touchPipeline?.framesDecoded ?? 0) > 0
    if result.touchSettings?.touchEnabled == true, !sawTouch, !decodedTouch {
        untested.append("finger touch")
    }
    if !untested.isEmpty {
        found.append(
            CaptureFinding(
                kind: "subsystemsNotExercised",
                productID: pid,
                detail: "This capture contains no data for: \(untested.joined(separator: ", ")). "
                    + "That is a gap in what was tried, not a fault — rerun and "
                    + "use each one deliberately to say anything about it."))
    }

    // A setting that independently explains the symptom.
    // The settings are read when the capture starts, so tracked frames mean
    // touch came on later and the setting explains nothing.
    if result.touchSettings?.touchEnabled == false {
        if (result.touchPipeline?.framesTracked ?? 0) > 0 {
            found.append(
                CaptureFinding(
                    kind: "touchSwitchedOnDuringCapture",
                    productID: pid,
                    detail: "Finger touch was off in MockTab's settings when this capture started and was switched on during it."))
        } else {
            found.append(
                CaptureFinding(
                    kind: "touchDisabledInSettings",
                    productID: pid,
                    detail: "Finger touch was switched off in MockTab's settings during this capture."))
        }
    }

    // Relative mode integrates deltas, so sensor noise accumulates as cursor
    // motion instead of rounding away against a screen pixel. A jitter report
    // reads identically either way until someone checks the setting; this cost
    // a full round-trip on the PTH-850 once.
    if result.appSettings?.relativeCursorMovement == true {
        found.append(
            CaptureFinding(
                kind: "relativeModeActive",
                productID: pid,
                detail: "The pen was in relative mode during this capture, where sensor noise "
                    + "accumulates into cursor motion rather than rounding away. Compare against "
                    + "absolute mode before treating jitter as a decoding fault."))
    }

    // A tool the catalog doesn't know gets a generic name and is flagged as
    // missing pressure and tilt it may well have. On #14 this sat in two
    // captures' logs, unflagged, until someone read them line by line.
    let family = Int(pid.dropFirst(2), radix: 16).flatMap { WacomDeviceRegistry.spec(for: $0)?.family }
    let unknownTools = (result.observedToolCodes ?? []).filter { hex in
        guard let code = UInt16(hex.dropFirst(2), radix: 16) else { return false }
        return !ToolCatalog.capabilities(forToolCode: code, family: family).isSupported
    }
    if !unknownTools.isEmpty {
        found.append(
            CaptureFinding(
                kind: "toolCodeNotInCatalog",
                productID: pid,
                detail: "Tool code(s) \(unknownTools.joined(separator: ", ")) are not cataloged for "
                    + "this tablet, so the app names them generically and assumes no pressure or "
                    + "tilt. Check the pen's frames before trusting that."))
    }

    if let touch = result.touchPipeline {
        if touch.contactsDecoded > 0, touch.contactsWithSize == 0 {
            found.append(
                CaptureFinding(
                    kind: "touchReportsNoContactSize",
                    productID: pid,
                    detail: "None of \(touch.contactsDecoded) touch contacts carried a size, so "
                        + "palms can only be told apart by count or timing, not area."))
        }
        if touch.touchScreenMatchedPanel == false {
            found.append(
                CaptureFinding(
                    kind: "touchScreenNotMatched",
                    productID: pid,
                    detail: "Direct touch could not identify the pen display's own screen by name "
                        + "and used the screen under the pen's mapping instead."))
        }
    }

    if let identity = result.settingsIdentity, identity.knownUnitsOfModel > 1 {
        found.append(
            CaptureFinding(
                kind: "multipleUnitsOfModel",
                productID: pid,
                detail: "The app remembers \(identity.knownUnitsOfModel) units of this model. On a "
                    + "desk with one, the tablet's identity changed between sessions and its "
                    + "settings split across namespaces."))
    }

    if let window = result.settingsIdentity?.windowProductID {
        found.append(
            CaptureFinding(
                kind: "collectedFromOtherWindow",
                productID: pid,
                detail: "Collected from the settings window of \(window), not this tablet's. "
                    + "Settings changed in that window don't apply to this tablet."))
    }

    if let env = result.appEnvironment {
        var missing: [String] = []
        if !env.accessibilityGranted { missing.append("Accessibility") }
        if !env.inputMonitoringGranted { missing.append("Input Monitoring") }
        if !missing.isEmpty {
            found.append(
                CaptureFinding(
                    kind: "permissionsMissing",
                    productID: nil,
                    detail: "macOS had not granted \(missing.joined(separator: " or ")) while "
                        + "recording."))
        }
        if let copies = env.otherMockTabCopies, copies > 0 {
            found.append(
                CaptureFinding(
                    kind: "otherMockTabRunning",
                    productID: nil,
                    detail: (copies == 1
                        ? "Another copy of MockTab ran while recording."
                        : "\(copies) other copies of MockTab ran while recording.")
                        + " Each one clicks, so a tap can click twice."))
        }
        if let drivers = env.competingDrivers, !drivers.isEmpty {
            found.append(
                CaptureFinding(
                    kind: "competingDriverRunning",
                    productID: nil,
                    detail: "Also running while recording: \(drivers.joined(separator: ", "))."))
        }
        if env.installLocation == "translocated" {
            found.append(
                CaptureFinding(
                    kind: "appTranslocated",
                    productID: nil,
                    detail: "The app ran from a quarantined download, not Applications. macOS "
                        + "may treat each copy as a new app."))
        }
    }

    if let survey = result.hardwareSurvey {
        found += surveyFindings(survey)
    }

    return found
}

/// Wiring observations from the hardware survey. A pen display's pen and
/// touch can be separate USB products behind its internal hub; one of them
/// missing from USB is a cable or connection fact no report data can show.
/// The Cintiq Pro 16 (DTH-167), for one, needs a USB cable alongside HDMI.
func surveyFindings(_ survey: CaptureHardwareSurvey) -> [CaptureFinding] {
    var found: [CaptureFinding] = []
    let hex = { (pid: Int) in String(format: "0x%04X", pid) }
    let wacomPIDs = Set(survey.usbDevices.compactMap { device -> Int? in
        guard device.vendorID == "0x056A" else { return nil }
        return Int(device.productID.dropFirst(2), radix: 16)
    })

    for pid in wacomPIDs.sorted() {
        let pair: (partner: Int, role: String)?
        if let touch = WacomDeviceRegistry.spec(for: pid)?.touchCompanionPID {
            pair = (touch, "touch sensor")
        } else if let pen = WacomDeviceRegistry.knownDevices.first(where: { $0.touchCompanionPID == pid }) {
            pair = (pen.productID, "pen interface")
        } else {
            pair = nil
        }
        guard let pair, !wacomPIDs.contains(pair.partner) else { continue }
        found.append(
            CaptureFinding(
                kind: "companionNotOnUSB",
                productID: hex(pid),
                detail: "\(hex(pid)) is on USB, but its paired \(pair.role) \(hex(pair.partner)) "
                    + "never enumerated. Check how the display is cabled before reading "
                    + "anything into missing reports."))
    }

    // EISA "WAC" — the EDID manufacturer of every Wacom-made display.
    for display in survey.displays where display.vendorID == "0x5C23" {
        let name = display.name ?? "Wacom display \(display.productID)"
        let path: String
        switch (display.epicProvider, display.hdmi) {
        case ("AppleDCPMCDP29XX"?, _):
            path = "the Mac's own HDMI port"
        case (_?, true?):
            // Usually a USB-C adapter; a newer Mac's own HDMI port may
            // not use the MCDP29xx, so don't claim which.
            path = "HDMI from a DisplayPort controller (adapter or dock likely)"
        case (_?, _):
            path = "USB-C or Thunderbolt DisplayPort"
        case (nil, true?):
            path = "HDMI"
        case (nil, _):
            path = "an undetermined video link"
        }
        found.append(
            CaptureFinding(
                kind: "wacomDisplayVideoPath",
                productID: nil,
                detail: "\(name) is connected over \(path); DDC/CI \(display.ddc)."))
    }
    return found
}

/// The app-side settings in force during a capture. Each can explain a
/// symptom: a flattened pressure curve reads as "no pressure", a cropped
/// area as "the pen only reaches part of the screen".
///
/// Left out because they identify the user rather than explain behavior:
/// per-app override bundle IDs, nicknames, and serial numbers.
/// Which settings namespace the tablet resolved to, without the serial that
/// picks it. A tablet that reappears as a new unit starts from empty settings,
/// and these fields tell that apart from settings that are stored but unused.
struct CaptureSettingsIdentity: Codable {
    /// Whether the tablet reported a USB serial, which keys its settings.
    var usbSerialReported: Bool?
    /// True for the model's first-seen unit (`device-0x{PID}.`), false for a
    /// later unit keyed by its serial.
    let sharedNamespace: Bool
    /// Units of this model the app remembers. More than one on a desk with
    /// one tablet means its identity changed.
    let knownUnitsOfModel: Int
    /// Stored values under this tablet's namespace, per-pen ones included.
    let storedSettingCount: Int
    /// The model of the window that collected this, when it isn't the
    /// recorded tablet. Edits made in that window never reach this tablet.
    var windowProductID: String?
    /// Profiles saved for this tablet, and whether one is active.
    var profileCount: Int?
    var profileActive: Bool?
    /// App overrides the tablet's own settings hold, and each profile's, in
    /// profile list order.
    var baseOverrideCount: Int?
    var profileOverrideCounts: [Int]?
    /// The last configuration file this tablet took settings from.
    var lastImport: CaptureLastImport?
}

/// When a configuration import last wrote this tablet's settings.
struct CaptureLastImport: Codable {
    let date: Date
    /// "current", or "older" for a file written before format 3.
    let format: String
}

/// One remembered tablet, by model only: nicknames are user text and
/// serials identify the owner.
struct CaptureKnownTablet: Codable {
    let productID: String
    let model: String
    let connected: Bool
    /// The tablet whose window collected this capture.
    let isWindowTablet: Bool
}

/// What macOS granted the app and where it runs from. An app copied over an
/// old one that loses its permissions, or runs from a quarantined copy, looks
/// to its user like it forgot its settings.
struct CaptureAppEnvironment: Codable {
    let accessibilityGranted: Bool
    let inputMonitoringGranted: Bool
    /// "applications", "translocated" (run from a quarantined download), or
    /// "other". Never the path itself, which names the user.
    let installLocation: String
    /// Other running copies of MockTab. Each reads the tablet and clicks too.
    var otherMockTabCopies: Int? = nil
    /// Other tablet drivers running, by process name or bundle ID (the
    /// Conflicts row's labels before version 30).
    var competingDrivers: [String]? = nil
    /// Wacom apps running that leave the tablet alone, such as its updater.
    var otherWacomApps: [String]? = nil
    /// "13.6.1", for example.
    var macOSVersion: String? = nil
    /// "arm64" or "x86_64". An Intel build on Apple silicon runs under Rosetta.
    var architecture: String? = nil
}

struct CaptureAppSettings: Codable {
    // Mapping — explains "the pen reaches the wrong part of the screen".
    var activeAreaX: Double?
    var activeAreaY: Double?
    var activeAreaWidth: Double?
    var activeAreaHeight: Double?
    var proportionalMapping: Bool?
    var tabletOrientationRawValue: Int?
    var targetDisplayIndex: Int?
    var displayRegionX: Double?
    var displayRegionY: Double?
    var displayRegionWidth: Double?
    var displayRegionHeight: Double?
    /// True when a calibration has been applied at all. The entries
    /// themselves are a per-user measurement, and their presence is the part
    /// that explains an offset.
    var hasCalibration: Bool?

    // Pen feel — explains "pressure is wrong" / "strokes lag or go missing".
    /// Control points as a compact string, the same shape `BezierCurve`
    /// serializes to. `nil` when the curve is linear (the default), so a file
    /// only carries it when it could be the cause.
    var pressureCurve: String?
    var smoothingStrength: Double?
    var pressureSmoothingStrength: Double?
    var dragThreshold: Double?
    var tipUpAssistDelay: Double?
    /// Side-button actions that wait for the tip, by kind.
    var requireContact: [String]?
    var doubleClickTravel: Double?
    var relativeCursorMovement: Bool?
    /// The mouse's own movement mode and speed; nil unless one was in use.
    var mouseRelativeMovement: Bool?
    var mouseSpeed: Double?
    var invertRotation: Bool?
    /// The pen dead band just after capture start, as the pen thread holds it:
    /// width from the current settings, width last applied to a report (0
    /// before the pen first enters range), the stored setting (-1 for the
    /// tablet's default), and the product IDs the default came from.
    var penDeadBand: CapturePenDeadBand?

    // Buttons — explains "a pen button does nothing".
    /// The active pen's actions as the injector reads them, by kind only, so
    /// no key combo is recorded. Keys: tip, eraser, button1 through button3.
    /// Read when the capture ends, from the pen used last.
    var penBindings: [String: String]?
    /// Where each of `penBindings` is stored: appOverride, pen, tablet, or
    /// builtIn for the factory default.
    var penBindingSources: [String: String]?
    /// The pen `penBindings` belong to, named as in `everSeenTools`. Nil
    /// when no pen entered since launch, so they're the tablet's defaults.
    var penBindingsTool: String?

    /// Apps with their own settings: Apple's by bundle ID, others by kind
    /// only, with the setting keys each changes. Nil when there are none.
    var appOverrides: [CaptureAppOverride]?
}

/// See `CaptureAppSettings.appOverrides`.
struct CaptureAppOverride: Codable {
    /// An `AppFamily` raw value: apple, electron, chromium, or other.
    var family: String
    /// Set for Apple's apps only.
    var bundleID: String?
    var keys: [String]
}

/// See `CaptureAppSettings.penDeadBand`.
struct CapturePenDeadBand: Codable, Sendable {
    var width: Int
    var lastApplied: Int
    var setting: Int
    var productID: String
    var pairedProductID: String?
}

/// `CaptureAppSettings`' pen fields, read when the capture ends.
struct CapturePenBindings {
    var bindings: [String: String]
    var sources: [String: String]
    var tool: String?
    var pressureCurve: String?
    var smoothingStrength: Double
    var pressureSmoothingStrength: Double
}

/// The user's touch configuration at capture time.
///
/// Every field here can independently silence touch, and none of them is
/// visible in a report stream. Recording them turns "touch does nothing" from
/// a question that has to be asked into a fact the file already carries.
struct CaptureTouchSettings: Codable {
    let touchEnabled: Bool
    let tapToClick: Bool
    let twoFingerScroll: Bool
    let pinchZoom: Bool
    /// Gesture toggles that are otherwise invisible in a report stream and had
    /// to be asked about after the fact — `reverseScrollDirection` alone
    /// explains a "scroll goes the wrong way" report, and `twoFingerScrollMomentum`
    /// being off makes "no coasting" expected rather than a bug. Optional so a
    /// v8 capture file (which lacks them) still decodes.
    var twoFingerScrollMomentum: Bool?
    var reverseScrollDirection: Bool?
    var rotateEnabled: Bool?
    var twoFingerRightClick: Bool?
    var threeFingerDrag: Bool?
    /// Milliseconds a touch sequence emits nothing after landing
    /// (`TabletSettings.touchOnsetDelayMs`, default 40). User-settable via a
    /// `defaults` key with no UI, so it is invisible in a report stream: a
    /// value of 0 makes "a palm moved the cursor" or "no onset pause" expected
    /// rather than a bug, and a large value explains a laggy-feeling touch
    /// start. Optional so pre-v11 files still decode.
    var touchOnsetDelayMs: Double?
    let sensitivity: Double
    /// Touch-area crop as a fraction of the surface (x, y, width, height),
    /// stored raw (un-oriented) — same space as `TabletSettings.touchAreaX/
    /// Y/Width/Height`, not the oriented space the Touch pane UI now draws
    /// this rect in (see `DisplayMapper.orientedCropRect`). A crop that
    /// excludes where the tester's fingers actually landed loses every
    /// contact at projection — indistinguishable from dead touch without
    /// this.
    let areaX: Double
    let areaY: Double
    let areaWidth: Double
    let areaHeight: Double
    /// The tablet orientation active at capture time. Needed to interpret
    /// `areaX/Y/Width/Height` the way the Touch pane UI displayed them (or to
    /// reconstruct the oriented touch-mapping math at all) — without it, a
    /// capture from a rotated tablet can't be cross-checked against what the
    /// user saw and dragged. Optional so pre-`captureVersion` 15 files still
    /// decode; raw `TabletOrientation.rawValue` rather than the enum so an
    /// unrecognized future case doesn't fail the whole decode.
    var tabletOrientationRawValue: Int?
}

/// How far touch contacts got through the injection pipeline. Read top to
/// bottom, the counts name the stage that stopped a touch.
///
/// Counts are of *frames* where the whole frame was rejected, and of
/// *contacts* filtered out of a surviving frame, which still reaches the
/// gesture tracker.
struct CaptureTouchPipeline: Codable {
    /// Frames the decoder emitted (`TabletEvent.touch`), and the total
    /// contacts across them. A nonzero `framesDecoded` with everything else
    /// zero means the decode half is working and the loss is downstream.
    var framesDecoded: Int = 0
    var contactsDecoded: Int = 0
    /// Frames rejected because "Enable Finger Touch" was off.
    var framesTouchDisabled: Int = 0
    /// Frames rejected because no injection snapshot existed yet — a startup
    /// race, not a user setting.
    var framesNoSnapshot: Int = 0
    /// Frames rejected by pen arbitration (`touchPenConfirmedBusy` or inside
    /// `touchArbitrationGrace`). A large count here with the pen untouched is
    /// the signature of a latched proximity state.
    var framesPenBusy: Int = 0
    /// Pen frames delivered to `InputInjector.inject(point:settings:)`.
    /// Against `framesPenBusy`: pen frames streaming through a busy run mean
    /// the pen really was in range; near zero means `touchPenConfirmedBusy`
    /// stuck on. See `longestPenBusyStreak`.
    var framesPenDelivered: Int = 0
    /// Longest unbroken run of touch frames dropped by pen-busy arbitration
    /// in a row, with no non-busy touch frame in between.
    var longestPenBusyStreak: Int = 0
    var currentPenBusyStreak: Int = 0
    /// `point.inProximity` transitions seen by `inject`, each direction
    /// counted. Enters far outrunning exits means exit frames are lost
    /// before `inject`; roughly equal means proximity really toggled.
    var penProximityEnters: Int = 0
    /// Every committed proximity exit, whichever path triggered it — the
    /// report-driven transition, the Xencelabs debounce, or the leak-watchdog.
    /// (Before v10 this counted only the report-driven transition, so a device
    /// whose clean exit reports don't arrive — a BT PTH-660 — showed enters
    /// with zero exits and read as a stuck latch when the watchdog was in fact
    /// recovering it every time.)
    var penProximityExits: Int = 0
    /// A **subset** of `penProximityExits` (not a separate total — don't add
    /// them): how many of those exits were forced by the leak-watchdog rather
    /// than driven by a real exit report. A high count means the device is
    /// genuinely failing to report proximity loss and only the timeout
    /// recovers it — the real shape of "bug C", distinct from touch being
    /// suppressed.
    var penProximityForcedExits: Int = 0
    /// Touch frames let through by the `staleBusyTimeout` escape hatch —
    /// i.e. `touchPenConfirmedBusy` was true, but with no tip contact for
    /// long enough that arbitration treated it as an idle, ambiguously-near
    /// pen rather than genuine use. Nonzero confirms the mechanism actually
    /// engaged during a capture.
    var framesStaleBusyRecovered: Int = 0
    /// Momentum tails (`panMomentumTail`/`touchMomentumTail`) terminated by
    /// one of the non-gesture-restart release paths (tool change, disconnect,
    /// proximity exit, app switch, sleep, quit), broken down by which path —
    /// added for macOS 27's stuck-gesture auto-cancel timer, which can now
    /// force-cancel a tail an app never received a terminal event for.
    /// Nonzero counts here are expected in ordinary use (app-switching mid-
    /// coast is common); this exists to confirm the `.stop()` call sites are
    /// actually being reached, not to flag a problem by itself.
    var momentumTailsStoppedOnToolChange: Int = 0
    var momentumTailsStoppedOnDisconnect: Int = 0
    var momentumTailsStoppedOnProximityExit: Int = 0
    var momentumTailsStoppedOnAppSwitch: Int = 0
    var momentumTailsStoppedOnSleep: Int = 0
    var momentumTailsStoppedOnTerminate: Int = 0

    mutating func noteTouchPenBusy() {
        framesPenBusy += 1
        currentPenBusyStreak += 1
        longestPenBusyStreak = Swift.max(longestPenBusyStreak, currentPenBusyStreak)
    }

    mutating func noteTouchNotPenBusy() {
        currentPenBusyStreak = 0
    }
    /// Contacts removed by `TouchPalmRejector`, on the tablets it has a palm
    /// size for, or held back as the pen hand.
    var contactsPalmRejected: Int = 0
    /// Times a ≥2-contact frame left palm filtering with fewer than two,
    /// counted once per entry, not per frame. Nonzero during a failed pinch
    /// or scroll means palm rejection was too aggressive. The name says
    /// `Frames` for file compatibility.
    var palmRejectionBrokeTwoFingerFrames: Int = 0
    /// Contacts dropped by `TouchStateTracker.screenPoint` returning nil —
    /// i.e. falling outside the touch-area crop above.
    var contactsOffArea: Int = 0
    /// Extremes of the raw contact coordinates the decoder produced, in device
    /// units, before any projection.
    ///
    /// Whether the registry's `touchMaxX`/`touchMaxY` match what the sensor
    /// reaches: a ceiling set too high makes a full swipe cover only part of
    /// the screen. Trace the four edges during a capture to record the range.
    ///
    /// Nil until the first contact, so a session with no touch records no
    /// misleading zeroes.
    var observedMinX: Int?
    var observedMaxX: Int?
    var observedMinY: Int?
    var observedMaxY: Int?

    /// Frames by contact count: index n holds frames with n contacts, the
    /// last index everything at or above it. A resting palm on a sensor that
    /// reports no contact size shows up here as extra contacts, not as area.
    var contactsPerFrame: [Int] = []
    /// Contacts that carried a contact size. Zero with contacts decoded means
    /// the sensor reports none, so palm rejection cannot go by size.
    var contactsWithSize: Int = 0

    /// Where finger-under-cursor touch put the surface, in global screen
    /// points: a pen display's own screen when `touchScreenMatchedPanel`,
    /// else the whole screen under the pen's mapping. Nil for trackpad-style
    /// touch. Compare with where the tester's finger landed.
    var touchScreenMatchedPanel: Bool?
    var touchScreenX: Double?
    var touchScreenY: Double?
    var touchScreenWidth: Double?
    var touchScreenHeight: Double?

    /// Multi-contact frames by the distance between their two closest
    /// contacts, center to center: under 10, 10–20, 20–30, 30–50 and 50+ mm.
    /// Wacom groups contacts closer than a threshold as one palm on sensors
    /// that report no size, so this is what a palm rule would be tuned from.
    var closestContactSpacingMM: [Int] = []
    var minContactSpacingMM: Double?

    /// Contacts that got past palm rejection while a palm was down, counted
    /// once each, by distance to the nearest palm contact: under 5, 5–10,
    /// 10–20, 20–30, 30–50, and 50+ mm. Fragments of the palm land low, a
    /// separate finger high; a group-rejection radius is tuned from this.
    var palmNeighborSpacingMM: [Int]?
    /// The same contacts by their own size (larger axis), index n for size
    /// n and the last for 9 and up. Contacts without a size aren't counted.
    var palmNeighborSize: [Int]?
    /// Touch sequences with a rejected palm in them, and what they did:
    /// cursor moves, clicks (taps and right-clicks), and scroll or gesture
    /// starts. Any of these is a palm reaching the screen.
    var palmSequences: Int?
    var palmSequencePointerMoves: Int?
    var palmSequenceClicks: Int?
    var palmSequenceGestures: Int?
    /// Clicks and cursor moves dropped because their touch included a palm
    /// or a pen-held contact, or began with the pen in hand.
    var taintedActionsDropped: Int?
    /// Three-finger drags started.
    var threeFingerDrags: Int?
    /// Three-finger touches that didn't arm a drag, by reason: landedApart,
    /// tooClose, moved, tooLong, moreThanThree, or blocked (typing, pen in
    /// hand, or palm).
    var threeFingerTapMisses: [String: Int]?

    mutating func notePalmNeighbor(mm: Double, size: Int?) {
        let bucket = [5.0, 10, 20, 30, 50].firstIndex { mm < $0 } ?? 5
        if palmNeighborSpacingMM == nil { palmNeighborSpacingMM = [0, 0, 0, 0, 0, 0] }
        palmNeighborSpacingMM![bucket] += 1
        guard let size else { return }
        if palmNeighborSize == nil { palmNeighborSize = Array(repeating: 0, count: 10) }
        palmNeighborSize![Swift.min(Swift.max(size, 0), 9)] += 1
    }

    mutating func noteContactSpacing(mm: Double) {
        let bucket = [10.0, 20, 30, 50].firstIndex { mm < $0 } ?? 4
        if closestContactSpacingMM.isEmpty { closestContactSpacingMM = [0, 0, 0, 0, 0] }
        closestContactSpacingMM[bucket] += 1
        minContactSpacingMM = Swift.min(minContactSpacingMM ?? mm, mm)
    }

    mutating func noteFrameContacts(_ count: Int, withSize: Int) {
        let bucket = Swift.min(count, 10)
        if contactsPerFrame.count <= bucket {
            contactsPerFrame += Array(repeating: 0, count: bucket + 1 - contactsPerFrame.count)
        }
        contactsPerFrame[bucket] += 1
        contactsWithSize += withSize
    }

    /// Fold one contact's raw position into the observed extents.
    mutating func noteExtent(x: Int, y: Int) {
        observedMinX = Swift.min(observedMinX ?? x, x)
        observedMaxX = Swift.max(observedMaxX ?? x, x)
        observedMinY = Swift.min(observedMinY ?? y, y)
        observedMaxY = Swift.max(observedMaxY ?? y, y)
    }

    /// Largest same-ID frame-to-frame movement seen, in raw device units.
    /// A finger cannot cross a large fraction of the surface in one ~10ms
    /// report period; a value here that's a large fraction of touchMaxX/Y
    /// is a contact "teleporting" — the signature of a noisy, wet, or dirty
    /// capacitive surface reporting a spurious position, not a real touch.
    /// Nil until two consecutive frames share a contact id.
    var maxContactJump: Int?
    /// Contacts that appeared and vanished again within a handful of
    /// frames (see `TabletCallbacks.shortLivedContactFrames`) — flickering
    /// touchdown/liftoff rather than a deliberate tap or lift. A high count
    /// here alongside a normal-looking `maxContactJump` still points at a
    /// marginal surface: the symptom just shows up as chatter instead of
    /// large jumps.
    var shortLivedContacts: Int = 0

    /// Longest run of frames, just before a contact disappeared, in which its
    /// position didn't change while still down: the sensor's coordinate
    /// stalling before liftoff, likely as contact area shrinks near an edge.
    /// No setting can scale a frozen coordinate. `stallAreaAtLift`,
    /// `stallX`, and `stallY` record the longest stall; a cluster at one place
    /// supports the edge theory. Nil until a contact moves and then lifts.
    var maxStallBeforeLift: Int?
    var stallAreaAtLift: Int?
    var stallX: Int?
    var stallY: Int?

    /// Frames that reached the gesture tracker with at least one contact.
    var framesTracked: Int = 0
    /// Intents the tracker produced, by kind. All zero while `framesTracked`
    /// is large means the gesture tracker is receiving contacts and refusing
    /// to commit to a gesture.
    var pointerMoves: Int = 0
    var scrolls: Int = 0
    var zooms: Int = 0
    var rotates: Int = 0
    var taps: Int = 0

    /// How two-or-more-finger sequences resolved, once per sequence (at
    /// commit, or at teardown if nothing committed). Tells a misread gesture
    /// (resolved as pan) from an undetected one (`twoFingerResolvedNone`).
    var twoFingerResolvedPan: Int = 0
    var twoFingerResolvedPinch: Int = 0
    var twoFingerResolvedRotate: Int = 0
    var twoFingerResolvedNone: Int = 0

    /// Largest combined pen and touch frame count in one Bluetooth-batched
    /// report, and the number of batches at or above `largeBatchThreshold`.
    /// Pen and touch frames together over-slice the report interval and
    /// delay the last frame, so this shows whether stalls with the pen near
    /// track batch size.
    var maxBatchFrameCount: Int = 0
    var largeBatchCount: Int = 0
    static let largeBatchThreshold = 6

    mutating func noteBatch(frameCount: Int) {
        maxBatchFrameCount = Swift.max(maxBatchFrameCount, frameCount)
        if frameCount >= Self.largeBatchThreshold { largeBatchCount += 1 }
    }

    /// Frames a committed two-finger pan scroll ran with only one contact
    /// present, and the longest unbroken run of them. A `.pan` gesture kept
    /// alive on a single finger keeps scrolling from that finger's motion —
    /// large numbers here are the signature of "scroll gets stuck, one finger
    /// keeps scrolling the view". `TouchStateTracker.scrollSingleContactGrace`
    /// now winds the gesture down once such a run exceeds the grace window;
    /// `scrollWindDowns` counts how often that fired.
    var scrollSingleContactFrames: Int = 0
    var longestScrollSingleContactRun: Int = 0
    var currentScrollSingleContactRun: Int = 0
    var scrollWindDowns: Int = 0

    mutating func noteScrollSingleContactFrame() {
        scrollSingleContactFrames += 1
        currentScrollSingleContactRun += 1
        longestScrollSingleContactRun =
            Swift.max(longestScrollSingleContactRun, currentScrollSingleContactRun)
    }

    mutating func noteScrollTwoContactFrame() {
        currentScrollSingleContactRun = 0
    }

    /// Momentum-tail outcomes at scroll release. `momentumTailStarts`: a
    /// coast began. `momentumSuppressedStale`: a fast sample existed, but
    /// motion stopped more than `momentumRecencyWindow` before release (a
    /// brake, or a delivery gap that looks like one). `momentumSuppressedSlow`:
    /// every other release. `maxReleaseVelocity` (points/sec) that looks
    /// implausible points at corrupted frame timing.
    var momentumTailStarts: Int = 0
    var momentumSuppressedStale: Int = 0
    var momentumSuppressedSlow: Int = 0
    var maxReleaseVelocity: Double = 0

    /// At each scroll release, the largest gap since the last `.scroll` frame
    /// (`maxReleaseFrameGap`) and since the last one that moved
    /// (`maxReleaseMotionGap`), in seconds, plus how often each exceeded
    /// `releaseGapThreshold`. Motion gaps high with frame gaps low: fingers
    /// held still, a real brake. Both high: frames stopped arriving.
    var maxReleaseFrameGap: Double = 0
    var maxReleaseMotionGap: Double = 0
    var releaseFrameGapExceeded: Int = 0
    var releaseMotionGapExceeded: Int = 0
    /// Seconds. A gap beyond this at release is well past both
    /// `peakVelocityWindow` (0.06) and `momentumRecencyWindow` (0.05), so it's
    /// a real stall, not report jitter.
    static let releaseGapThreshold: Double = 0.1

    mutating func noteReleaseGaps(frameGap: Double, motionGap: Double) {
        if frameGap >= 0 {
            maxReleaseFrameGap = Swift.max(maxReleaseFrameGap, frameGap)
            if frameGap > Self.releaseGapThreshold { releaseFrameGapExceeded += 1 }
        }
        if motionGap >= 0 {
            maxReleaseMotionGap = Swift.max(maxReleaseMotionGap, motionGap)
            if motionGap > Self.releaseGapThreshold { releaseMotionGapExceeded += 1 }
        }
    }

    /// Touch frames whose measured `dt` since the previous frame was under a
    /// millisecond, and the number of frames the `BatchFramePacer` delivered
    /// via an immediate `flush()` rather than a paced tick. A batched-Bluetooth
    /// stream whose frames arrive bunched (near-zero `dt`) produces a wildly
    /// inflated per-frame velocity estimate; these two localize that to the
    /// pacer's flush path.
    var subMillisecondDtFrames: Int = 0
    var pacerFlushDeliveredFrames: Int = 0

    /// Onset-window lifecycle. `onsetWindowsEntered` counts `.idle` → `.pending`
    /// transitions, one per touch sequence; `onsetWindowsReArmedWithin`, those
    /// that started within `reArmWindow` of the last teardown. A slow drag
    /// that dips below the contact threshold pays the onset delay at every
    /// re-land. `longestSingleContactDragMs` is the longest unbroken drag.
    ///
    /// The probe is global, so with two tablets connected the counts sum both.
    var onsetWindowsEntered: Int = 0
    var onsetWindowsReArmedWithin: Int = 0
    var longestSingleContactDragMs: Int = 0
    /// Concurrent pinch and rotate. The per-component tallies can't say
    /// whether one sequence ran both; `twoFingerResolvedBoth` counts
    /// sequences that did, and `twoFingerLateJoins` components that joined
    /// after the sequence committed.
    var twoFingerResolvedBoth: Int = 0
    var twoFingerLateJoins: Int = 0
    /// Seconds. A gap between one sequence's teardown and the next's onset
    /// shorter than this reads as one interrupted drag rather than two
    /// deliberate touches.
    static let reArmWindow: Double = 0.25

    /// True when the pipeline saw anything at all, so a pen-only capture can
    /// omit the block entirely.
    var isEmpty: Bool {
        framesDecoded == 0 && framesTouchDisabled == 0 && framesNoSnapshot == 0
            && framesPenBusy == 0
    }
}

/// One HID interface of a captured device, with the reports it sent and the
/// descriptor it declared.
///
/// A multi-interface tablet puts pen and touch on separate interfaces, and
/// which one matters can't be judged up front, so all are recorded.
///
/// An interface with `sampleCount` 0 stays: one that said nothing for a
/// whole session is what a device in a reduced boot mode looks like.
struct CaptureInterface: Codable {
    /// HID primary usage page/usage, as hex. Together these name the
    /// interface's role — `0x000D`/`0x0002` a pen digitizer, `0x000D`/`0x0004`
    /// a touchscreen, `0xFF00`+ a vendor-private tunnel.
    var usagePage: String?
    var usage: String?
    /// Which device this interface belongs to. Redundant while a capture
    /// covered one tablet; required now that a session spans every
    /// known-vendor device attached, where "interface 0xFF0A/0x0001" alone
    /// can't say whether a silent interface is the display's or a dongle's.
    var productID: String?
    var deviceName: String?
    /// True for the interface whose reports and descriptor sit at the top
    /// level of `CaptureResult`. Exactly one interface has this.
    let isPrimary: Bool
    /// Reports recorded on this interface alone.
    let sampleCount: Int
    /// Nil on the primary entry from `captureVersion` 33; read the top level.
    var reports: [String: CaptureReportSummary]?
    /// This interface's own descriptor — the one every `descriptorReadable`
    /// flag in `reports` above was judged against. Nil on the primary entry
    /// from `captureVersion` 33.
    var hidReportDescriptor: LiveHIDDescriptorInspector.Parsed?
}

struct CaptureDeviceRecord: Codable {
    let vendorID: String
    let productID: String
    let name: String
    var manufacturer: String?
    var transport: String?
    var locationID: String?
}

/// What one byte position did across every sample of a report.
struct CaptureByteStat: Codable {
    let min: Int
    let max: Int
    /// Number of distinct values observed at this position.
    let distinctCount: Int
    /// Observed values, ascending. Complete when `distinctCount` is small;
    /// otherwise the lowest and highest dozen, so the *range* stays visible.
    /// (Naively truncating a sorted list hides a pressure byte's ceiling.)
    let values: [Int]
    /// True when `values` omits some observed values.
    var truncated: Bool?
    /// Every observed value as a 256-bit mask, low byte first, hex encoded.
    /// Authoritative when `truncated` is set — see
    /// `ByteValueSet.valueMaskHex` for why the list alone misleads.
    var valueMask: String?
    /// Largest magnitude when this byte is read as signed. Compare a candidate
    /// tilt divisor against this, not against `max`, which reads 255 for any
    /// field that simply goes negative.
    var signedMagnitudeMax: Int?
    /// Bit positions that took both 0 and 1 across the session.
    ///
    /// On a device whose descriptor is opaque — every classic Wacom pad and
    /// remote — this is the closest thing to a button map the capture can
    /// offer, because each key is one toggling bit. Reading it beats deriving
    /// it from `values` by hand, which is what triaging such a device
    /// otherwise requires.
    var bitsToggled: Int?
    /// Bit positions set in at least one sample. A bit present here but
    /// absent from `bitsToggled` was set in every sample, marking it a
    /// constant flag rather than a control.
    var bitsSet: Int?
}

struct CaptureReportSummary: Codable {
    let reportID: UInt8
    /// Length of the first sample seen. Equal to `maxLength` unless
    /// `lengthVaried`.
    let length: Int
    /// Longest sample seen for this report ID.
    var maxLength: Int
    /// True when this report ID arrived with more than one length. Byte
    /// positions beyond the shortest sample are reported in `optionalBytes`
    /// rather than being called constant or varying.
    var lengthVaried: Bool
    let sampleCount: Int
    var varyingBytes: [Int]           // positions present in every sample that took >1 value
    var constantBytes: [Int]          // positions present in every sample that took exactly 1
    /// Positions present in only *some* samples (short reports). Neither
    /// constant nor varying can be claimed honestly for these.
    var optionalBytes: [Int]?
    var firstSample: String?          // hex string of first captured sample
    var constantValues: [Int]?        // values at `constantBytes`, same order
    /// Per-byte statistics, keyed by byte index. Covers every position that
    /// took more than one value, plus every optional position.
    var byteStats: [Int: CaptureByteStat]?
    /// Whether the HID report descriptor exposes at least one standard-usage
    /// field for this report ID (see `LiveHIDDescriptorInspector.Field.isReadable`).
    /// `false` flags a report whose bytes vary (real signal, per the above
    /// fields) but whose meaning is opaque from the descriptor alone — the
    /// triage-relevant case, since those bytes need a captured-sample
    /// correlation pass instead of a descriptor read. `nil` if no descriptor
    /// was available to check.
    var descriptorReadable: Bool?
    /// Repeating byte-stride structure found in this report's own varying
    /// bytes — see `RepeatingReportStructureDetector` in TabletKit.
    ///
    /// For reports with no readable descriptor, this shows when the varying
    /// bytes are, say, four repeats of a 43-byte touch frame rather than one
    /// 174-byte record. Nil when nothing repeats, the common case.
    var repeatingStructure: CaptureRepeatingStructure?
    /// `byteStats` further split by the value at byte position 1 — see
    /// `CaptureAccumulator.ReportStats.discriminatorByteIndex`. Keyed by
    /// that value as a two-digit uppercase hex string (JSON object keys must
    /// be strings; hex keeps it legible next to `firstSample`).
    ///
    /// Present only when byte 1 looks like a packet-type field: more than
    /// one but at most `CaptureEngine.discriminatorMaxDistinct` values.
    var byteStatsByDiscriminator: [String: CaptureDiscriminatedStats]?
    /// How long this report ID went between arrivals — `captureVersion` 14+.
    /// `captureVersion` 13 and earlier recorded what each report *contained*
    /// but nothing about when it arrived, so a Bluetooth stream that stalls
    /// mid-gesture — the two-finger-scroll coast that dies because the touch
    /// stream stopped feeding the momentum path before the finger lifted —
    /// left no trace in the file. Present for every report ID; `nil` only for
    /// a report that arrived exactly once (no gap to measure).
    var arrivalGaps: CaptureArrivalGaps?
}

/// Inter-arrival timing for one report ID: a fixed-bucket histogram of the
/// gaps between consecutive reports, plus the longest few kept whole with
/// the session-elapsed time each ended at.
///
/// The histogram shows a stall's shape (one long dropout, or a gradual
/// thinning); the retained gaps show where it fell.
///
/// `inGestureBuckets` / `idleBuckets` split `buckets` by whether a touch
/// contact was down at both ends of the gap. Both are nil unless the driver
/// supplied touch state, which it doesn't for the Bluetooth 0x80 wrapper;
/// there `buckets` is the wrapper's arrival cadence.
struct CaptureArrivalGaps: Codable {
    /// Upper edges of the histogram buckets, in milliseconds, copied from
    /// `CaptureAccumulator.ReportStats.gapBucketEdgesMs` so a reader has
    /// them without the source. Each bucket array is one longer — the final
    /// slot counts everything at or above the last edge.
    let bucketEdgesMs: [Double]
    /// Gap count per bucket, every gap regardless of contact state.
    /// `buckets[0]` is `< bucketEdgesMs[0]`; the last entry is
    /// `>= bucketEdgesMs.last`.
    let buckets: [Int]
    /// Subset of `buckets`: gaps with a contact down at both ends — a stall
    /// mid-gesture. Nil when no touch state was available.
    let inGestureBuckets: [Int]?
    /// Subset of `buckets`: gaps with no contact at one or both ends — idle
    /// between gestures, or the lift boundary. Nil when no touch state was
    /// available.
    let idleBuckets: [Int]?
    /// The longest gaps, largest first.
    let longestGaps: [Gap]

    /// One retained gap: its length and the session-elapsed time it closed at.
    struct Gap: Codable {
        let ms: Double
        /// Milliseconds from session start to the arrival that ended this gap.
        let endedAtSessionMs: Double
    }
}

/// One discriminator-value bucket of `CaptureReportSummary
/// .byteStatsByDiscriminator` — the byte stats for every sample of a report
/// where byte 1 held one particular value, plus how many samples that was.
struct CaptureDiscriminatedStats: Codable {
    let sampleCount: Int
    var byteStats: [Int: CaptureByteStat]
}

/// One reported run of repeating byte-stride structure, at one nesting level.
/// Mirrors `TabletKit.RepeatingRun` for JSON output — see that type's doc
/// comment for what each field claims and how it is scored.
struct CaptureRepeatingRun: Codable {
    let startOffset: Int
    let period: Int
    let repeatCount: Int
    let matchFraction: Double
}

/// A detected repeating structure, with an optional one-level-deeper nested
/// run. Mirrors `TabletKit.RepeatingReportStructure`.
struct CaptureRepeatingStructure: Codable {
    let outer: CaptureRepeatingRun
    let nested: CaptureRepeatingRun?
}

/// An interface a capture session can record from, weakly held.
///
/// A device can have several interfaces that reach a driver (PTH-850 pen
/// and touch), and `CaptureGuideView` records all of them. Interfaces with
/// no driver never produce a sample, so they aren't listed.
final class CaptureInterfaceCandidate {
    weak var device: IOHIDDevice?
    let usagePage: Int

    init(device: IOHIDDevice, usagePage: Int) {
        self.device = device
        self.usagePage = usagePage
    }
}

// MARK: - Device Context for Capture

/// Lightweight descriptor of a device being captured.
/// Passed to CaptureEngine when collection starts.
struct CaptureDeviceInfo {
    let vendorID: Int
    let productID: Int
    let name: String
    let locationID: String?
    var manufacturer: String? = nil
    var transport: String? = nil
    var parsedDescriptor: LiveHIDDescriptorInspector.Parsed? = nil
    /// HID primary usage page/usage of the specific interface this describes.
    /// Every field above is a property of the *tablet* and is identical across
    /// its interfaces; these two are what tell them apart in the capture file.
    var usagePage: Int? = nil
    var usage: Int? = nil

    var vendorIDHex: String   { String(format: "0x%04X", vendorID) }
    var productIDHex: String  { String(format: "0x%04X", productID) }
}
