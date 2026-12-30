// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Where a setting belongs. Today every tablet, pen, and tablet-wide setting
/// can sit in any layer; the group records where each one should live.
enum SettingGroup: String, Sendable {
    /// The tablet and its desk: calibration, orientation, panel controls.
    case hardware
    /// Arrangement settings for the tablet: mapping, controls, touch.
    case tablet
    /// Per-pen settings; at tablet scope they serve pens without a serial.
    case pen
    /// Read as bare keys, the same for every tablet.
    case appWide
    /// Item lists, identity, and housekeeping that MockTab keeps for itself.
    case registry
}

/// The type of value a setting stores.
enum SettingKind: String, Sendable {
    case bool, int, double, string, data, array, dictionary, date
}

/// A setting's built-in value, used when no layer holds one.
enum SettingDefault: Hashable, Sendable {
    case bool(Bool), int(Int), double(Double), string(String)
}

/// One settings key, declared once with its type, default, and range.
/// `SettingKey.all` lists every key MockTab reads or writes in its defaults
/// domain, including retired ones it may find there.
struct SettingKey: Hashable, Sendable {
    let name: String
    let group: SettingGroup
    let kind: SettingKind
    /// Nil where the call site works out the default, or where none applies.
    let defaultValue: SettingDefault?
    /// Values outside this range read as the nearest end.
    let clamp: ClosedRange<Double>?
    /// Nothing reads it any more; it may still sit in old domains.
    let retired: Bool
    /// `name` is a prefix, and each stored key adds its own suffix.
    let isFamily: Bool

    init(
        _ name: String, _ group: SettingGroup, _ kind: SettingKind,
        default defaultValue: SettingDefault? = nil, clamp: ClosedRange<Double>? = nil,
        retired: Bool = false, family: Bool = false
    ) {
        self.name = name
        self.group = group
        self.kind = kind
        self.defaultValue = defaultValue
        self.clamp = clamp
        self.retired = retired
        self.isFamily = family
    }

    var defaultBool: Bool {
        if case .bool(let v) = defaultValue { return v }
        assertionFailure("\(name) has no Bool default")
        return false
    }

    var defaultInt: Int {
        if case .int(let v) = defaultValue { return v }
        assertionFailure("\(name) has no Int default")
        return 0
    }

    var defaultDouble: Double {
        if case .double(let v) = defaultValue { return v }
        assertionFailure("\(name) has no Double default")
        return 0
    }

    var defaultString: String {
        if case .string(let v) = defaultValue { return v }
        assertionFailure("\(name) has no String default")
        return ""
    }

    /// `value` limited to `clamp`, if the key has one.
    func clamped(_ value: Double) -> Double {
        guard let clamp else { return value }
        return Swift.max(clamp.lowerBound, Swift.min(value, clamp.upperBound))
    }

    /// `value` limited to `clamp`, if the key has one.
    func clamped(_ value: Int) -> Int {
        guard let clamp else { return value }
        return Swift.max(Int(clamp.lowerBound), Swift.min(value, Int(clamp.upperBound)))
    }

    /// The catalog entry for a stored setting name, or nil if none.
    static func named(_ name: String) -> SettingKey? {
        if let key = byName[name] { return key }
        return all.first { $0.isFamily && name.hasPrefix($0.name) }
    }

    private static let byName: [String: SettingKey] =
        Dictionary(all.filter { !$0.isFamily }.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
}

// MARK: - Hardware and desk

extension SettingKey {
    static let calibrationJSON = SettingKey("calibrationJSON", .hardware, .string, default: .string(""))
    static let parallaxOffsetX = SettingKey("parallaxOffsetX", .hardware, .double, default: .double(0), clamp: -20...20)
    static let parallaxOffsetY = SettingKey("parallaxOffsetY", .hardware, .double, default: .double(0), clamp: -20...20)
    /// A `TabletOrientation` raw value.
    static let tabletOrientation = SettingKey("tabletOrientation", .hardware, .int, default: .int(0))
    static let penDeadBand = SettingKey("penDeadBand", .hardware, .int, default: .int(-1), clamp: -1...40)
    // -1: never set here, so nothing is sent and the hardware keeps its own value.
    static let displayBrightness = SettingKey("displayBrightness", .hardware, .int, default: .int(-1))
    static let displayContrast = SettingKey("displayContrast", .hardware, .int, default: .int(-1))
    static let displayGamma = SettingKey("displayGamma", .hardware, .int, default: .int(-1))
    static let displayColorMode = SettingKey("displayColorMode", .hardware, .int, default: .int(-1), clamp: -1...6)
    static let quickKeysOrientation = SettingKey("quickKeysOrientation", .hardware, .int, default: .int(-1))
    static let quickKeysSleepMinutes = SettingKey("quickKeysSleepMinutes", .hardware, .int, default: .int(-1))
    static let quickKeysOledBrightness = SettingKey("quickKeysOledBrightness", .hardware, .int, default: .int(-1))
    static let wirelessSleepMinutes = SettingKey("wirelessSleepMinutes", .hardware, .int, default: .int(-1))
    static let bezelLEDColor = SettingKey("bezelLEDColor", .hardware, .string, default: .string(""))
    /// `CintiqPanel.<model name>.0x<code>`, stored bare.
    static let cintiqPanel = SettingKey("CintiqPanel.", .hardware, .int, family: true)
}

// MARK: - Tablet arrangement

extension SettingKey {
    static let activeAreaX = SettingKey("activeAreaX", .tablet, .double, default: .double(0), clamp: 0...1)
    static let activeAreaY = SettingKey("activeAreaY", .tablet, .double, default: .double(0), clamp: 0...1)
    static let activeAreaWidth = SettingKey("activeAreaWidth", .tablet, .double, default: .double(1), clamp: 0.01...1)
    static let activeAreaHeight = SettingKey("activeAreaHeight", .tablet, .double, default: .double(1), clamp: 0.01...1)
    static let proportionalMapping = SettingKey("proportionalMapping", .tablet, .bool, default: .bool(true))
    static let targetDisplayIndex = SettingKey("targetDisplayIndex", .tablet, .int, default: .int(0))
    static let targetDisplayUUID = SettingKey("targetDisplayUUID", .tablet, .string, default: .string(""))
    static let toggleDisplayIDs = SettingKey("toggleDisplayIDs", .tablet, .string, default: .string(""))
    static let displayRegionX = SettingKey("displayRegionX", .tablet, .double, default: .double(0), clamp: 0...1)
    static let displayRegionY = SettingKey("displayRegionY", .tablet, .double, default: .double(0), clamp: 0...1)
    static let displayRegionWidth = SettingKey("displayRegionWidth", .tablet, .double, default: .double(1), clamp: 0.01...1)
    static let displayRegionHeight = SettingKey("displayRegionHeight", .tablet, .double, default: .double(1), clamp: 0.01...1)

    static let expressKeyBindings = SettingKey("expressKeyBindings", .tablet, .string, default: .string(""))
    static let bezelButtonBindings = SettingKey("bezelButtonBindings", .tablet, .string, default: .string(""))
    static let touchRingButtonBinding = SettingKey("touchRingButtonBinding", .tablet, .string, default: .string(""))
    static let touchRingButtonBinding2 = SettingKey("touchRingButtonBinding2", .tablet, .string, default: .string(""))
    static let touchRingSlotsJSON = SettingKey("touchRingSlotsJSON", .tablet, .data)
    static let rotariesJSON = SettingKey("rotariesJSON", .tablet, .data)
    static let touchRingActiveSlotIndex = SettingKey("touchRingActiveSlotIndex", .tablet, .int, default: .int(0))
    static let touchRingActiveSlotIndex2 = SettingKey("touchRingActiveSlotIndex2", .tablet, .int, default: .int(0))
    static let reverseRingDirection = SettingKey("reverseRingDirection", .tablet, .bool, default: .bool(false))

    /// Touch Reverse Direction, under its original name.
    static let naturalScrolling = SettingKey("naturalScrolling", .tablet, .bool, default: .bool(false))

    static let touchEnabled = SettingKey("touchEnabled", .tablet, .bool, default: .bool(false))
    static let touchSensitivity = SettingKey("touchSensitivity", .tablet, .double, default: .double(1.25), clamp: 0.25...4)
    static let tapToClick = SettingKey("tapToClick", .tablet, .bool, default: .bool(false))
    static let twoFingerScroll = SettingKey("twoFingerScroll", .tablet, .bool, default: .bool(true))
    static let twoFingerScrollMomentum = SettingKey("twoFingerScrollMomentum", .tablet, .bool, default: .bool(false))
    static let twoFingerRightClick = SettingKey("twoFingerRightClick", .tablet, .bool, default: .bool(false))
    static let threeFingerDrag = SettingKey("threeFingerDrag", .tablet, .bool, default: .bool(false))
    static let pinchZoomEnabled = SettingKey("pinchZoomEnabled", .tablet, .bool, default: .bool(false))
    static let rotateEnabled = SettingKey("rotateEnabled", .tablet, .bool, default: .bool(false))
    static let touchAreaX = SettingKey("touchAreaX", .tablet, .double, default: .double(0), clamp: 0...1)
    static let touchAreaY = SettingKey("touchAreaY", .tablet, .double, default: .double(0), clamp: 0...1)
    static let touchAreaWidth = SettingKey("touchAreaWidth", .tablet, .double, default: .double(1), clamp: 0.01...1)
    static let touchAreaHeight = SettingKey("touchAreaHeight", .tablet, .double, default: .double(1), clamp: 0.01...1)
}

// MARK: - Pen

extension SettingKey {
    static let pressureCurve = SettingKey("pressureCurve", .pen, .data)
    /// The cursor filter runs away just above 1.
    static let smoothingStrength = SettingKey("smoothingStrength", .pen, .double, default: .double(0), clamp: 0...1)
    static let pressureSmoothingStrength =
        SettingKey("pressureSmoothingStrength", .pen, .double, default: .double(0), clamp: 0...1)
    /// Its default depends on the model; see `ToolSettings.deviceDefaultPressureThreshold`.
    static let pressureThreshold = SettingKey("pressureThreshold", .pen, .double)
    static let tipBinding = SettingKey("tipBinding", .pen, .string, default: .string(""))
    static let eraserBinding = SettingKey("eraserBinding", .pen, .string, default: .string(""))
    static let penButton1Binding = SettingKey("penButton1Binding", .pen, .string, default: .string(""))
    static let penButton2Binding = SettingKey("penButton2Binding", .pen, .string, default: .string(""))
    static let penButton3Binding = SettingKey("penButton3Binding", .pen, .string, default: .string(""))
    static let penButton4Binding = SettingKey("penButton4Binding", .pen, .string, default: .string(""))
    static let penButton5Binding = SettingKey("penButton5Binding", .pen, .string, default: .string(""))
    /// Double-Click Distance, in points of pen travel (1/72 inch on the
    /// tablet), so it means the same nib movement on any mapping or display.
    static let doubleClickTravel = SettingKey("doubleClickTravel", .pen, .double, default: .double(4), clamp: 0...36)
    /// Double-Click Distance in screen points, as earlier builds saved it.
    /// Migration and import carry it into `doubleClickTravel`.
    static let doubleClickDistance = SettingKey("doubleClickDistance", .tablet, .double, retired: true)
    /// Matches `TouchdownGuard.defaultRadius`; a harness checks the two agree.
    static let dragThreshold = SettingKey("dragThreshold", .pen, .double, default: .double(5))
    static let tipUpAssistDelay = SettingKey("tipUpAssistDelay", .pen, .double, default: .double(0))
    /// A `RequireContactActions` raw value.
    static let requireContact = SettingKey("requireContact", .pen, .int, default: .int(0))
    static let relativeCursorMovement = SettingKey("relativeCursorMovement", .pen, .bool, default: .bool(false))
    static let invertRotation = SettingKey("invertRotation", .pen, .bool, default: .bool(false))
    static let panScrollSpeed = SettingKey("panScrollSpeed", .pen, .double, default: .double(1), clamp: 0...100)
    static let panScrollMomentum = SettingKey("panScrollMomentum", .pen, .bool, default: .bool(false))
    static let panScrollReverse = SettingKey("panScrollReverse", .pen, .bool, default: .bool(false))
    /// A mouse's own movement mode, apart from the pens' `relativeCursorMovement`.
    static let mouseRelativeMovement = SettingKey("mouseRelativeMovement", .pen, .bool, default: .bool(true))
    static let mouseSpeed = SettingKey("mouseSpeed", .pen, .double, default: .double(1), clamp: 0.25...4)
}

// MARK: - Double-Click Distance

extension SettingKey {
    /// Double-Click Distance's stops, in points of travel: Off, Low, Medium,
    /// High, and Max.
    static let doubleClickTravelStops: [Double] = [0, 2, 4, 6, 9]

    /// The stop for a distance saved in screen points, by the label it
    /// showed: Off, then Low below 8, Medium below 13, High below 17, and Max.
    static func doubleClickTravel(fromScreenPoints points: Double) -> Double {
        let stops = doubleClickTravelStops
        guard points.isFinite else { return doubleClickTravel.defaultDouble }
        switch points {
        case ...0: return stops[0]
        case ..<8: return stops[1]
        case ..<13: return stops[2]
        case ..<17: return stops[3]
        default: return stops[4]
        }
    }

    /// The stop nearest `travel`, as an index into `doubleClickTravelStops`.
    static func doubleClickStop(nearest travel: Double) -> Int {
        let stops = doubleClickTravelStops
        return stops.indices.min { abs(stops[$0] - travel) < abs(stops[$1] - travel) } ?? 2
    }

    /// Carries a layer's Double-Click Distance in screen points into
    /// `doubleClickTravel`, unless the layer already holds one.
    static func carryDoubleClickDistance(in settings: inout [String: Any]) {
        guard settings[doubleClickTravel.name] == nil,
              let points = (settings[doubleClickDistance.name] as? NSNumber)?.doubleValue
        else { return }
        settings[doubleClickTravel.name] = doubleClickTravel(fromScreenPoints: points)
    }
}

// MARK: - App-wide

extension SettingKey {
    // Hidden advanced keys; reloadAll still reads the touch two through the layers.
    static let touchOnsetDelayMs = SettingKey("touchOnsetDelayMs", .appWide, .double, default: .double(40), clamp: 0...500)
    static let touchTapStabilizationPt =
        SettingKey("touchTapStabilizationPt", .appWide, .double, default: .double(1.5), clamp: 0...4)
    static let mouseWheelSpeed = SettingKey("mouseWheelSpeed", .appWide, .double, default: .double(2), clamp: 0.1...10)
}

// MARK: - The whole catalog

extension SettingKey {
    static let all: [SettingKey] = hardware + tablet + pen + appWide + registry + retiredKeys

    private static let hardware: [SettingKey] = [
        .calibrationJSON, .parallaxOffsetX, .parallaxOffsetY, .tabletOrientation, .penDeadBand,
        .displayBrightness, .displayContrast, .displayGamma, .displayColorMode,
        .quickKeysOrientation, .quickKeysSleepMinutes, .quickKeysOledBrightness,
        .wirelessSleepMinutes, .bezelLEDColor, .cintiqPanel,
    ]

    private static let tablet: [SettingKey] = [
        .activeAreaX, .activeAreaY, .activeAreaWidth, .activeAreaHeight, .proportionalMapping,
        .targetDisplayIndex, .targetDisplayUUID, .toggleDisplayIDs,
        .displayRegionX, .displayRegionY, .displayRegionWidth, .displayRegionHeight,
        .expressKeyBindings, .bezelButtonBindings, .touchRingButtonBinding, .touchRingButtonBinding2,
        .touchRingSlotsJSON, .rotariesJSON, .touchRingActiveSlotIndex, .touchRingActiveSlotIndex2,
        .reverseRingDirection,
        .naturalScrolling,
        .touchEnabled, .touchSensitivity, .tapToClick, .twoFingerScroll, .twoFingerScrollMomentum,
        .twoFingerRightClick, .threeFingerDrag, .pinchZoomEnabled, .rotateEnabled,
        .touchAreaX, .touchAreaY, .touchAreaWidth, .touchAreaHeight,
    ]

    private static let pen: [SettingKey] = [
        .pressureCurve, .smoothingStrength, .pressureSmoothingStrength, .pressureThreshold,
        .tipBinding, .eraserBinding, .penButton1Binding, .penButton2Binding, .penButton3Binding,
        .penButton4Binding, .penButton5Binding,
        .panScrollSpeed, .panScrollMomentum, .panScrollReverse,
        .mouseRelativeMovement, .mouseSpeed,
    ] + oncePerTablet

    /// Pen settings that all of a tablet's pens shared in builds up to
    /// snapshot 20261227T1955Z. They're about the hand more than the pen, so
    /// a new pen starts with the last pen's.
    static let oncePerTablet: [SettingKey] = [
        .doubleClickTravel, .dragThreshold, .tipUpAssistDelay, .requireContact,
        .relativeCursorMovement, .invertRotation,
    ]

    private static let appWide: [SettingKey] = [
        .touchOnsetDelayMs, .touchTapStabilizationPt,
        SettingKey("dropPhysicalModifiersFromMoveEvents", .appWide, .bool),
        SettingKey("mouseLiftThreshold", .appWide, .int),
        .mouseWheelSpeed,
        SettingKey("eraserFlatTilt", .appWide, .double),
        SettingKey("senseBandFollowFrames", .appWide, .int),
        SettingKey("enabledTabletBrands", .appWide, .array),
        SettingKey("showInDock", .appWide, .bool),
        SettingKey("preferredTextSizeIndex", .appWide, .int),
        SettingKey("HelpWindowFontSizeStep", .appWide, .int),
        SettingKey("HelpWindowFrame", .appWide, .string),
        SettingKey("HelpWindowSelectedSection", .appWide, .string),
        SettingKey("HelpWindowWasOpen", .appWide, .bool),
        SettingKey("MockTab_OpenWindows", .appWide, .array),
        SettingKey("MockTab_OpenToolWindows", .appWide, .array),
        SettingKey("MockTab_BatteryReporters", .appWide, .array),
        SettingKey("NSQuitAlwaysKeepsWindows", .appWide, .bool),
        SettingKey("checkForUpdatesAutomatically", .appWide, .bool),
        SettingKey("updateLastChecked", .appWide, .date),
        SettingKey("UpdateFeedOverride", .appWide, .string),
        SettingKey("UpdateSimulateRunningVersion", .appWide, .string),
        SettingKey("lastActiveDeviceID", .appWide, .string),
        SettingKey("debugBodyCounts", .appWide, .bool),
        SettingKey("debugFallbackProductID", .appWide, .int),
        SettingKey("debugGenericFallback", .appWide, .bool),
        SettingKey("debugXencelabsAsUGEE", .appWide, .bool),
        SettingKey("debugPostedEventLog", .appWide, .string),
        SettingKey("debugUIStateLog", .appWide, .string),
    ]

    private static let registry: [SettingKey] = [
        // Per tablet.
        SettingKey("_presets", .registry, .data),
        SettingKey("_activeProfile", .registry, .string),
        SettingKey("_appOverrides", .registry, .data),
        SettingKey("_knownTools", .registry, .data),
        SettingKey("_lastToolID", .registry, .string),
        SettingKey("_lastToolCode", .registry, .int),
        SettingKey("_lastImport", .registry, .dictionary),
        // App-wide.
        SettingKey("_knownTablets", .registry, .data),
        SettingKey("_instanceClaims", .registry, .data),
        SettingKey("_captureFingerprintSalt", .registry, .data),
        SettingKey("_lastLaunchedBuild", .registry, .string),
        SettingKey("_settingsLayout", .registry, .int),
        SettingKey("_updateInstallPending", .registry, .dictionary),
        SettingKey("_updateInstallFailed", .registry, .string),
        SettingKey("_updateStaging", .registry, .string),
    ]

    private static let retiredKeys: [SettingKey] = [
        .doubleClickDistance,
        SettingKey("waitForTip", .tablet, .int, retired: true),
        SettingKey("hoverClick", .tablet, .bool, retired: true),
        SettingKey("screenAreaFitsTablet", .tablet, .bool, retired: true),
        SettingKey("smartZoomEnabled", .tablet, .bool, retired: true),
        SettingKey("twoFingerScrollCompatibilityMode", .tablet, .bool, retired: true),
        SettingKey("debugPenButton2SourceRaw", .tablet, .string, retired: true),
        SettingKey("rotationTiltMagnitude", .pen, .double, retired: true),
        SettingKey("rotationTiltOffsetDegrees", .pen, .double, retired: true),
        SettingKey("useRotationAsTilt", .pen, .bool, retired: true),
        SettingKey("wheelBinding", .pen, .string, retired: true),
        SettingKey("touchRingMode", .tablet, .string, retired: true),
        SettingKey("touchStrip1Mode", .tablet, .string, retired: true),
        SettingKey("touchStrip2Mode", .tablet, .string, retired: true),
        SettingKey("touchAbsoluteMode", .appWide, .bool, retired: true),
        SettingKey("experimentalBackgroundActivationWorkaround", .appWide, .bool, retired: true),
        SettingKey("_hardwareSerials", .registry, .data, retired: true),
        SettingKey("_placeholderSerialInstancesMerged", .registry, .bool, retired: true),
        SettingKey("_quickKeysDongleIdentityMerged", .registry, .bool, retired: true),
    ]
}
