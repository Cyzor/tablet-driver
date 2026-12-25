// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Checks for `captureFindings(for:)` — the triage observations computed at
// export from data a capture already carries.
//
// Runs against the real submitted capture set for Cyzor/tablet-driver#14 (a
// Cintiq 27QHD Touch) when it's present, because that case is the reason the
// findings block exists: across nine files and three rounds of follow-up,
// "the pen report never fired" was derivable from the first file and went
// unnoticed. Those fixtures live outside the repo, so their checks are
// skipped rather than failed when absent; the synthetic checks always run.

import Foundation
import TabletKit

// MARK: - Fixtures

func makeResult(
    productID: String = "0x032B",
    duration: TimeInterval = 21.4,
    declaredInput: [String] = [],
    observed: [String] = [],
    toolCodes: [String]? = nil,
    touchEnabled: Bool? = nil,
    penActivity: Bool? = nil,
    relativeMode: Bool? = nil
) -> CaptureResult {
    var layouts: [String: LiveHIDDescriptorInspector.ReportLayout] = [:]
    for id in declaredInput {
        layouts["input:\(id)"] = LiveHIDDescriptorInspector.ReportLayout(
            reportID: 0, direction: .input, fields: [])
    }
    var reports: [String: CaptureReportSummary] = [:]
    for id in observed {
        reports[id] = CaptureReportSummary(
            reportID: 0, length: 10, maxLength: 10, lengthVaried: false, sampleCount: 1,
            varyingBytes: [], constantBytes: [])
    }
    return CaptureResult(
        capturedAt: Date(),
        mode: "discovery",
        duration: duration,
        deviceInfo: CaptureDeviceRecord(
            vendorID: "0x056A", productID: productID, name: "Test Device"),
        reports: reports,
        hidReportDescriptor: LiveHIDDescriptorInspector.Parsed(
            rawHex: nil, rawLength: 0, reports: layouts),
        observedToolCodes: toolCodes,
        observedPenActivity: penActivity,
        touchSettings: touchEnabled.map { enabled in
            CaptureTouchSettings(
                touchEnabled: enabled, tapToClick: false, twoFingerScroll: false,
                pinchZoom: false, sensitivity: 1, areaX: 0, areaY: 0, areaWidth: 1,
                areaHeight: 1)
        },
        appSettings: relativeMode.map { relative in
            var s = CaptureAppSettings()
            s.relativeCursorMovement = relative
            return s
        })
}

// MARK: - Checks

func runChecks() {
// MARK: Setup reads

// `initReads` round-trips, and a file from before it still decodes.
do {
    var result = makeResult()
    result.initReads = [CaptureInitRead(
        purpose: "mode read-back", reportID: 2, reply: "0202", interfaceUsagePage: "0xFF0D")]
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let data = try! encoder.encode(result)
    let back = try? decoder.decode(CaptureResult.self, from: data)
    expect(back?.initReads?.first?.reply == "0202", "initReads round-trips")
    var json = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    json["initReads"] = nil
    let older = try? decoder.decode(
        CaptureResult.self, from: try! JSONSerialization.data(withJSONObject: json))
    expect(older != nil && older?.initReads == nil, "a file without initReads still decodes")
}

// MARK: Hardware survey wiring

// Issue #19's shape: only the Cintiq Pro 16's touch sensor reached USB.
func usb(_ pid: String) -> CaptureUSBDevice {
    CaptureUSBDevice(
        vendorID: "0x056A", productID: pid, name: nil, locationID: "0x02120000",
        reason: "tablet", drivers: [])
}
let touchOnly = surveyFindings(CaptureHardwareSurvey(displays: [], usbDevices: [usb("0x03B3")]))
expect(
    touchOnly.first { $0.kind == "companionNotOnUSB" }?.detail.contains("pen interface 0x03B2") == true,
    "a touch sensor without its pen interface is flagged")
let penOnly = surveyFindings(CaptureHardwareSurvey(displays: [], usbDevices: [usb("0x03B2")]))
expect(
    penOnly.first { $0.kind == "companionNotOnUSB" }?.detail.contains("touch sensor 0x03B3") == true,
    "a pen interface without its touch sensor is flagged")
let both = surveyFindings(
    CaptureHardwareSurvey(displays: [], usbDevices: [usb("0x03B2"), usb("0x03B3")]))
expect(!both.contains { $0.kind == "companionNotOnUSB" }, "a complete pair is not flagged")

func wacomDisplay(provider: String?, hdmi: Bool?) -> CaptureDisplay {
    var d = CaptureDisplay(
        name: "Cintiq Pro 16", vendorID: "0x5C23", productID: "0x0001", ddc: "answered")
    d.epicProvider = provider
    d.hdmi = hdmi
    return d
}
let paths: [(CaptureDisplay, String)] = [
    (wacomDisplay(provider: "AppleDCPMCDP29XX", hdmi: true), "the Mac's own HDMI port"),
    (wacomDisplay(provider: "AppleDCPDPTXController", hdmi: true), "HDMI from a DisplayPort controller"),
    (wacomDisplay(provider: "AppleDCPDPTXController", hdmi: false), "USB-C or Thunderbolt DisplayPort"),
]
for (display, expected) in paths {
    let detail = surveyFindings(CaptureHardwareSurvey(displays: [display], usbDevices: []))
        .first { $0.kind == "wacomDisplayVideoPath" }?.detail ?? ""
    expect(detail.contains(expected), "video path reads as \(expected)")
}
let other = CaptureDisplay(name: "LG", vendorID: "0x1E6D", productID: "0x0001", ddc: "answered")
expect(
    surveyFindings(CaptureHardwareSurvey(displays: [other], usbDevices: [])).isEmpty,
    "non-Wacom displays get no video-path finding")

// MARK: Declared-but-never-observed

// The issue #14 shape: five declared input reports, one ever arrives.
let partial = makeResult(
    declaredInput: ["0x01", "0x10", "0x11", "0x63", "0xAC"], observed: ["0x11"])
let partialFindings = captureFindings(for: partial)
let missingFinding = partialFindings.first { $0.kind == "declaredReportsNeverObserved" }
expect(missingFinding != nil, "reports declared but never observed are reported")
expect(
    missingFinding?.detail.contains("0x01, 0x10, 0x63, 0xAC") == true,
    "every missing report is listed, in ascending order")
expect(
    missingFinding?.detail.contains("0x11") == false,
    "the report that did arrive is not listed as missing")
expect(missingFinding?.productID == "0x032B", "finding is attributed to its device")

// A whole-desk capture: a silent interface on the remote's receiver must be
// attributed to the receiver, not to the primary tablet.
var desk = makeResult(declaredInput: ["0x11"], observed: ["0x11"], toolCodes: ["0x0802"])
desk.interfaces = [
    CaptureInterface(
        usagePage: "0x0001", usage: "0x0002", productID: "0x032B", deviceName: nil,
        isPrimary: true, sampleCount: 1, reports: desk.reports,
        hidReportDescriptor: desk.hidReportDescriptor),
    CaptureInterface(
        usagePage: "0xFF0C", usage: "0x0000", productID: "0x0331", deviceName: nil,
        isPrimary: false, sampleCount: 0, reports: [:],
        hidReportDescriptor: LiveHIDDescriptorInspector.Parsed(
            rawHex: nil, rawLength: 0,
            reports: ["input:0x11": LiveHIDDescriptorInspector.ReportLayout(
                reportID: 0x11, direction: .input, fields: [])])),
]
let deskFindings = captureFindings(for: desk).filter { $0.kind == "declaredReportsNeverObserved" }
expect(deskFindings.count == 1, "only the silent interface is reported")
expect(deskFindings.first?.productID == "0x0331", "a finding names the device it came from")

// From captureVersion 33 the primary entry leaves its data to the top level.
var lean = makeResult(declaredInput: ["0x01", "0x11"], observed: ["0x11"], toolCodes: ["0x0802"])
lean.interfaces = [
    CaptureInterface(
        usagePage: "0x000D", usage: "0x0002", productID: "0x032B", deviceName: nil,
        isPrimary: true, sampleCount: 1, reports: nil, hidReportDescriptor: nil),
    CaptureInterface(
        usagePage: "0xFF0C", usage: "0x0000", productID: "0x032B", deviceName: nil,
        isPrimary: false, sampleCount: 1, reports: [:], hidReportDescriptor: nil),
]
let leanFindings = captureFindings(for: lean).filter { $0.kind == "declaredReportsNeverObserved" }
expect(leanFindings.count == 1, "a primary entry without data reads the top level")
expect(leanFindings.first?.detail.contains("0x01") == true, "the top level's missing report is found")
if let data = try? JSONEncoder().encode(lean),
   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
   let first = (json["interfaces"] as? [[String: Any]])?.first {
    expect(first["reports"] == nil && first["hidReportDescriptor"] == nil,
           "the primary entry writes no reports or descriptor")
} else {
    expect(false, "the lean capture encodes")
}

// A device that sent everything it declared has nothing to say.
let complete = makeResult(
    declaredInput: ["0x01", "0x10"], observed: ["0x01", "0x10"], toolCodes: ["0x0802"])
expect(
    captureFindings(for: complete).isEmpty,
    "a capture with nothing notable produces no findings")

// Singular vs. plural, since this text is read by a human.
let single = makeResult(declaredInput: ["0x01", "0x10"], observed: ["0x10"])
let singleDetail = captureFindings(for: single)
    .first { $0.kind == "declaredReportsNeverObserved" }?.detail ?? ""
expect(singleDetail.contains("Declared input report 0x01"), "one missing report reads singular")
expect(!singleDetail.contains("reports"), "one missing report doesn't say 'reports'")

// A device with no readable descriptor can't have this finding claimed about
// it: absence of a declaration is not evidence a report didn't arrive.
var noDescriptor = makeResult(observed: ["0x11"], toolCodes: ["0x0802"])
noDescriptor.hidReportDescriptor = nil
expect(
    !captureFindings(for: noDescriptor).contains { $0.kind == "declaredReportsNeverObserved" },
    "no descriptor means no declared-report finding")

// MARK: - Proximity and settings

expect(
    captureFindings(for: makeResult(toolCodes: []))
        .contains { $0.kind == "noToolCodeObserved" },
    "an empty tool-code list reports no pen proximity")
expect(
    captureFindings(for: makeResult(toolCodes: ["0x0802"]))
        .contains { $0.kind == "noToolCodeObserved" } == false,
    "an observed tool code suppresses the proximity finding")
// A protocol that carries no tool code at all — Wacom One S report 0x1F. The
// pen frames decoded, so neither finding may claim the pen went undetected or
// untried. A working capture was told its pen had never been seen.
let noToolCodeProtocol = makeResult(toolCodes: [], penActivity: true)
let noToolCodeFound = captureFindings(for: noToolCodeProtocol)
expect(
    !noToolCodeFound.contains { $0.kind == "subsystemsNotExercised" },
    "decoded pen frames mean the pen is not reported as unexercised")
let noToolCodeDetail = noToolCodeFound
    .first { $0.kind == "noToolCodeObserved" }?.detail ?? ""
expect(
    noToolCodeDetail.contains("reports no tool identity"),
    "the tool-code finding attributes the gap to the protocol")
expect(
    !noToolCodeDetail.contains("never detected"),
    "the tool-code finding never claims an undetected pen when frames decoded")

// Issue #35, CTL-6100: 77.6 s of Sense-only reports (10,491) during the
// collection, the pen moving the cursor but never clicking. The file said the
// pen "was just not used while recording".
do {
    var result = makeResult(productID: "0x0375", toolCodes: [], penActivity: false)
    result.senseOnlyPen = CaptureSenseOnlyPen(reports: 10_491, longestSeconds: 77.6)
    let found = captureFindings(for: result)
    let sensed = found.first { $0.kind == "penSensedWithoutIdentity" }?.detail ?? ""
    expect(sensed.contains("77.6 s") && sensed.contains("not click"),
           "a long unidentified stretch is named, with its length and effect")
    let noTool = found.first { $0.kind == "noToolCodeObserved" }?.detail ?? ""
    expect(!noTool.contains("not used"), "a sensed pen is never called unused")
    expect(!found.contains { $0.kind == "subsystemsNotExercised" },
           "a sensed pen is not reported as unexercised")
    // A normal entry's few Sense-only reports say nothing.
    result.senseOnlyPen = CaptureSenseOnlyPen(reports: 5, longestSeconds: 0.0)
    expect(!captureFindings(for: result).contains { $0.kind == "penSensedWithoutIdentity" },
           "a short lead-in is not a finding")
}

// Xencelabs Pen Tablet Medium, 2026-12-22: a decoder threw away over 1,600
// pen reports, and the file said the pen was just not used while recording.
do {
    func moving(_ bytes: Int) -> [String: CaptureReportSummary] {
        ["0x02": CaptureReportSummary(
            reportID: 2, length: 10, maxLength: 10, lengthVaried: false, sampleCount: 1649,
            varyingBytes: Array(1...bytes), constantBytes: [])]
    }
    var result = makeResult(productID: "0x5201", toolCodes: [], penActivity: false)
    result.reports = moving(9)
    result.everSeenTools = ["Grip Pen (0x00000001)"]
    result.unreadReports = ["0x02": .init(count: 1649, changingBytes: 4)]
    let found = captureFindings(for: result)
    let notRead = found.first { $0.kind == "reportsNotRead" }?.detail ?? ""
    expect(notRead.contains("1649 of 0x02") && notRead.contains("fault in MockTab"), "unread reports are named")
    let noTool = found.first { $0.kind == "noToolCodeObserved" }?.detail ?? ""
    expect(!noTool.contains("not used") && noTool.contains("reportsNotRead"), "the pen isn't called unused")
    expect(!found.contains { $0.kind == "subsystemsNotExercised" }, "the pen isn't called unexercised")
    // A few status reports, or a pen that decoded, say nothing.
    result.unreadReports = ["0x02": .init(count: 3, changingBytes: 4)]
    let few = captureFindings(for: result)
    expect(!few.contains { $0.kind == "reportsNotRead" } && few.contains { $0.kind == "subsystemsNotExercised" },
           "a few unread reports leave the pen untried")
    // A wireless receiver repeating its status, with no pen in use. Touch on
    // the same report ID changes many bytes, but those reports decoded.
    result.unreadReports = ["0x02": .init(count: 900, changingBytes: 1)]
    expect(!captureFindings(for: result).contains { $0.kind == "reportsNotRead" }, "an idle stream is no pen")
    result.unreadReports = ["0x02": .init(count: 900, changingBytes: 4)]
    result.observedPenActivity = true
    expect(!captureFindings(for: result).contains { $0.kind == "reportsNotRead" }, "a pen that decoded is no fault")
}

// Without pen activity the original wording stands — an untouched pen really
// is untried, which is the issue #14 case the findings exist for.
expect(
    captureFindings(for: makeResult(toolCodes: [], penActivity: false))
        .contains { $0.kind == "subsystemsNotExercised" },
    "no pen activity still reports the pen as unexercised")

expect(
    captureFindings(for: makeResult(toolCodes: ["0x0802"], touchEnabled: false))
        .contains { $0.kind == "touchDisabledInSettings" },
    "touch switched off in settings is reported")
expect(
    captureFindings(for: makeResult(toolCodes: ["0x0802"], touchEnabled: true))
        .contains { $0.kind == "touchDisabledInSettings" } == false,
    "touch switched on produces no setting finding")

// The settings are read at the start, so tracked frames mean touch came on later.
do {
    var result = makeResult(toolCodes: ["0x0802"], touchEnabled: false)
    var touch = CaptureTouchPipeline()
    touch.framesDecoded = 12
    touch.framesTracked = 12
    result.touchPipeline = touch
    let kinds = captureFindings(for: result).map(\.kind)
    expect(
        kinds.contains("touchSwitchedOnDuringCapture") && !kinds.contains("touchDisabledInSettings"),
        "touch switched on during the capture isn't reported as off")
}

// Relative mode turns the same harmless noise floor into visible cursor
// jitter, and a capture reads identically either way without this.
expect(
    captureFindings(for: makeResult(toolCodes: ["0x0802"], relativeMode: true))
        .contains { $0.kind == "relativeModeActive" },
    "relative mode is surfaced as an explanation for jitter")
expect(
    captureFindings(for: makeResult(toolCodes: ["0x0802"], relativeMode: false))
        .contains { $0.kind == "relativeModeActive" } == false,
    "absolute mode produces no relative-mode finding")
expect(
    captureFindings(for: makeResult(toolCodes: ["0x0802"]))
        .contains { $0.kind == "relativeModeActive" } == false,
    "a capture with no app settings makes no claim about mode")

// MARK: Issue #14, 2026-09-29 capture

// The DTH-2700's Pro Pen folds to 0x1E02; once cataloged it must not be flagged.
do {
    let known = captureFindings(for: makeResult(toolCodes: ["0x1E02", "0x1E0A"], penActivity: true))
    expect(!known.contains { $0.kind == "toolCodeNotInCatalog" }, "cataloged Pro Pen is not flagged")
    let unknown = captureFindings(for: makeResult(toolCodes: ["0x7F02"], penActivity: true))
    expect(
        unknown.contains { $0.kind == "toolCodeNotInCatalog" && $0.detail.contains("0x7F02") },
        "uncataloged tool code is flagged")
}

do {
    var result = makeResult()
    var touch = CaptureTouchPipeline()
    touch.framesDecoded = 5
    touch.contactsDecoded = 7
    touch.touchScreenMatchedPanel = false
    result.touchPipeline = touch
    result.settingsIdentity = CaptureSettingsIdentity(
        usbSerialReported: true, sharedNamespace: false, knownUnitsOfModel: 2,
        storedSettingCount: 3)
    result.appEnvironment = CaptureAppEnvironment(
        accessibilityGranted: true, inputMonitoringGranted: false, installLocation: "translocated")
    // Profile, override, and import fields survive the file, and a file
    // without them still reads.
    var counted = result.settingsIdentity!
    counted.profileCount = 2
    counted.profileActive = true
    counted.baseOverrideCount = 3
    counted.profileOverrideCounts = [0, 1]
    counted.lastImport = CaptureLastImport(date: Date(timeIntervalSince1970: 1_800_000_000), format: "older")
    let read = try! JSONDecoder().decode(CaptureSettingsIdentity.self, from: JSONEncoder().encode(counted))
    expect(read.profileCount == 2 && read.profileActive == true && read.baseOverrideCount == 3
        && read.profileOverrideCounts == [0, 1] && read.lastImport?.format == "older"
        && read.lastImport?.date == Date(timeIntervalSince1970: 1_800_000_000), "profile and import fields round-trip")
    let bare = try! JSONDecoder().decode(CaptureSettingsIdentity.self, from: Data(
        #"{"sharedNamespace":true,"knownUnitsOfModel":1,"storedSettingCount":4}"#.utf8))
    expect(bare.profileCount == nil && bare.lastImport == nil, "a version 36 identity still reads")
    let kinds = Set(captureFindings(for: result).map(\.kind))
    for kind in [
        "touchReportsNoContactSize", "touchScreenNotMatched", "multipleUnitsOfModel",
        "permissionsMissing", "appTranslocated",
    ] {
        expect(kinds.contains(kind), "\(kind) is surfaced")
    }
    expect(!kinds.contains("collectedFromOtherWindow"), "own window is not flagged")
    expect(!kinds.contains("otherMockTabRunning"), "unrecorded copies aren't flagged")
    result.appEnvironment?.otherMockTabCopies = 0
    result.appEnvironment?.competingDrivers = []
    let quiet = Set(captureFindings(for: result).map(\.kind))
    expect(
        !quiet.contains("otherMockTabRunning") && !quiet.contains("competingDriverRunning"),
        "no other copies or drivers, no finding")
    result.appEnvironment?.otherMockTabCopies = 1
    result.appEnvironment?.competingDrivers = ["Wacom Tablet Driver"]
    let busy = captureFindings(for: result)
    expect(
        busy.contains { $0.kind == "otherMockTabRunning" && $0.detail.hasPrefix("Another copy") },
        "another running copy is flagged")
    expect(
        busy.contains { $0.kind == "competingDriverRunning" && $0.detail.contains("Wacom Tablet Driver") },
        "a competing driver is flagged")
    result.settingsIdentity?.windowProductID = "0x0357"
    expect(
        captureFindings(for: result).contains {
            $0.kind == "collectedFromOtherWindow" && $0.detail.contains("0x0357")
        },
        "another tablet's window is flagged")
}

do {
    var touch = CaptureTouchPipeline()
    touch.noteFrameContacts(2, withSize: 0)
    touch.noteFrameContacts(14, withSize: 0)
    expect(touch.contactsPerFrame == [0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1], "contact counts bucket, capped at 10")
    touch.noteContactSpacing(mm: 8)
    touch.noteContactSpacing(mm: 25)
    touch.noteContactSpacing(mm: 90)
    expect(touch.closestContactSpacingMM == [1, 0, 1, 0, 1], "contact spacing buckets by mm")
    expect(touch.minContactSpacingMM == 8, "closest spacing kept")
}

do {
    var touch = CaptureTouchPipeline()
    expect(touch.palmNeighborSpacingMM == nil, "no palm figures until a palm is seen")
    touch.notePalmNeighbor(mm: 3, size: 2)
    touch.notePalmNeighbor(mm: 22, size: nil)
    touch.notePalmNeighbor(mm: 400, size: 12)
    expect(touch.palmNeighborSpacingMM == [1, 0, 0, 1, 0, 1], "palm neighbors bucket by mm")
    expect(touch.palmNeighborSize == [0, 0, 1, 0, 0, 0, 0, 0, 0, 1], "sizes bucket, capped at 9, unsized skipped")
}

do {
    // Touch 0x88 goes quiet once the 0x83 mode switch lands.
    var result = makeResult(declaredInput: ["0x88"], observed: [])
    result.interfaces = [
        CaptureInterface(
            usagePage: "0xFF00", usage: "0x0001", productID: "0x032C", deviceName: nil,
            isPrimary: false, sampleCount: 0, reports: [:],
            hidReportDescriptor: result.hidReportDescriptor)
    ]
    result.initReports = [
        CaptureInitReport(reportID: 131, value: 2, succeeded: true, interfaceUsagePage: "0xFF00")
    ]
    let detail = captureFindings(for: result)
        .first { $0.kind == "declaredReportsNeverObserved" }?.detail ?? ""
    expect(detail.contains("mode switch succeeded"), "silence after a mode switch is explained")
}

do {
    // PTH-860 over Bluetooth: touch rides in the pen's 0x80 container.
    var result = makeResult(touchEnabled: true, penActivity: true)
    var touch = CaptureTouchPipeline()
    touch.framesDecoded = 906
    result.touchPipeline = touch
    let detail = captureFindings(for: result)
        .first { $0.kind == "subsystemsNotExercised" }?.detail ?? ""
    expect(!detail.contains("finger touch"), "decoded touch counts as exercised")
    let grip = captureFindings(for: makeResult(productID: "0x0361", toolCodes: ["0x0802"], penActivity: true))
    expect(!grip.contains { $0.kind == "toolCodeNotInCatalog" }, "Grip Pen is cataloged for PTH-860")
}

// MARK: - Real submitted captures

// Set MOCKTAB_SILENT_REPORT_CAPTURES to a folder of captures in
// which no pen ever came into range. Without it, these checks are skipped.
let fixtureDir = URL(fileURLWithPath:
    ProcessInfo.processInfo.environment["MOCKTAB_SILENT_REPORT_CAPTURES"] ?? "/nonexistent")

if let files = try? FileManager.default.contentsOfDirectory(atPath: fixtureDir.path) {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    var examined = 0
    for name in files.sorted() where name.hasSuffix(".json") {
        guard let data = try? Data(contentsOf: fixtureDir.appendingPathComponent(name)),
            let result = try? decoder.decode(CaptureResult.self, from: data)
        else { continue }
        examined += 1
        let found = captureFindings(for: result)
        // Every capture in this set observed exactly one of its declared
        // input reports — that is the whole point of the case.
        expect(
            found.contains { $0.kind == "declaredReportsNeverObserved" },
            "\(name): silent declared reports are surfaced")
        expect(
            found.contains { $0.kind == "noToolCodeObserved" },
            "\(name): no pen ever entered proximity in this set")
    }
    if examined > 0 {
        FileHandle.standardError.write(
            Data("note: checked \(examined) submitted capture files\n".utf8))
    }
}

}

// MARK: - Whose activity

/// Another tablet's working pen doesn't vouch for the one being recorded, and
/// a dial counts when it turns.
private func checkActivityByTablet() {
    func pen(pressure: Int) -> TabletEvent {
        .pen(TabletPoint(
            x: 1, y: 1, maxX: 10, maxY: 10, pressure: pressure, maxPressure: 100, tiltX: 0.1, tiltY: 0,
            penButton1: false, penButton2: false, eraser: false, inProximity: true, hoverDistance: 0))
    }
    CaptureActivityProbe.reset()
    CaptureActivityProbe.note([pen(pressure: 50)], productID: 0xB)
    CaptureActivityProbe.note([.dial(index: 0, delta: 1)], productID: 0xA)
    let own = CaptureActivityProbe.snapshot(of: [0xA]), all = CaptureActivityProbe.snapshot()
    expect(own.decoded == [.ringOrStrip] && own.features == [.dial], "only its own activity, the dial: \(own.features)")
    expect(all.decoded == [.ringOrStrip, .penTip], "the checklist sees both")
    let both = CaptureActivityProbe.snapshot(of: [0xA, 0xB])
    expect(both.decoded == all.decoded && both.features == all.features, "a tablet with two devices counts both")
    CaptureActivityProbe.note(
        [.pad(PadState(buttons: [false], rings: [RingState(position: nil, buttonDown: true)]))], productID: 0xC)
    expect(!CaptureActivityProbe.snapshot(of: [0xC]).features.contains(.dial), "a dial's middle key isn't a turn")
    CaptureActivityProbe.reset()
    expect(CaptureActivityProbe.snapshot(of: [0xA, 0xB]).decoded.isEmpty, "a new session starts empty")
}

// MARK: - Result

@main
enum CaptureFindingsTestRunner {
    static func main() {
        runChecks()
        checkActivityByTablet()
        finish()
    }
}
