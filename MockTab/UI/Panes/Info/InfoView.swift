// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Combine
import IOKit.hid
import ServiceManagement
import SwiftUI
import TabletKit

/// Status dashboard tab — shows live device state, system permissions,
/// and a collapsible diagnostic dump for technical analysis.
struct InfoView: View {
    @ObservedObject var tabletManager: TabletManager
    @ObservedObject var settings: TabletSettings
    let instanceKey: DeviceInstanceKey?
    /// Model axis of the bound unit — spec/catalog lookups key on this.
    var productID: Int? { instanceKey?.productID }

    // Permissions start false; `refresh()` in `onAppear` sets them before the
    // first frame. Calling the checks here repeated them on every rebuild.
    @State var accessibilityGranted = false
    /// Trusted for chosen apps only, which can't carry the pen's input.
    @State var accessibilityLimited = false
    /// Gates reading interfaces that present as a mouse or keyboard; denial
    /// also surfaces as "HID Manager: some interfaces refused" in the
    /// diagnostics, but this row names the cause and carries the fix.
    @State var inputMonitoringGranted = false
    @State var launchAtLogin = InfoView.knownLaunchAtLogin
    /// Follows the status menu's Show in Dock toggle too.
    @AppStorage(DockIcon.defaultsKey) var showsDockIcon = true
    @State var diagnosticsExpanded = false
    @State var diagnosticSnapshot = ""
    @State private var diagnosticSnapshotAt = Date()
    @State var conflicts: [ConflictFinding] = []
    @State var showCaptureGuide = false
    @State var rawCaptureRunning = false
    /// True when a *different* window's session holds the process-wide raw
    /// capture. Shown as a disabled button rather than a silent no-op: the
    /// singleton can only serve one session, and a button that appears to do
    /// nothing is worse than one that says why.
    @State var rawCaptureHeldElsewhere = false
    @State var rawCaptureReportCount = 0
    @State var rawCaptureSavedURL: URL?
    /// Polls `HIDCapture.shared.reportCount` while running — no publisher on
    /// the capture buffer, and a per-report UI update would be wasteful.
    @State var rawCaptureCountTimer: Timer?
    /// Refreshes the diagnostic snapshot on mouse-up; active only while the
    /// panel is expanded — see `.onChange(of: diagnosticsExpanded)` below.
    @State var mouseUpMonitor: Any?
    /// True between a mouse/pen-down that started inside the diagnostics
    /// text and its matching mouse-up. Guards refreshes during the drag.
    @State var selectionGestureActive = false
    /// Where `selectionGestureActive` began, for telling a real
    /// drag-selection from a bare click on mouse-up.
    @State var selectionGestureStart: CGPoint = .zero
    /// True once a real drag-selection has completed, and stays true after
    /// the gesture ends (unlike `selectionGestureActive`) so a later
    /// automatic refresh trigger doesn't wipe out a selection the user is
    /// still looking at. Cleared only by an actual refresh.
    @State var textHasSelection = false
    /// Per-window, not a shared singleton — two tablet windows collecting
    /// data must not see each other's state.
    @StateObject private var captureEngine = CaptureEngine()
    /// So another window's Updates section can bring this capture forward.
    @State private var windowRef = WindowRef()
    /// Owns this window's claim on the process-wide raw-capture buffer, so
    /// both collectors start and stop as one run. Per-window for the same
    /// reason `captureEngine` is.
    @State var diagnosticSession = DiagnosticSession()
    @ObservedObject var collectionRequest = DeviceDataCollectionRequest.shared

    var body: some View {
        let _ = BodyCounter.note("Info")
        SettingsPane(
            settings: settings, tabletManager: tabletManager, registry: DeviceRegistry.shared,
            instanceKey: instanceKey
        ) {
            if let unrecognizedDriver {
                Section {
                    Group {
                        if unrecognizedDriver.isWacomAndroidMode {
                            androidModeBanner
                        } else {
                            unknownDeviceBanner
                        }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
            Section {
                statusTable
                    .keepsWindowWideEnough()
            } header: {
                Text("Status").appFont(.headline)
            }
            Section {
                InfoUpdatesSection()
            } header: {
                updatesHeader
            }
            Section {
                LiveInputSectionContent(
                    deviceContext: deviceContext,
                    productID: productID,
                    orientation: settings.tabletOrientation,
                    liveTouch: tabletManager.liveTouch,
                    companion: productID
                        .flatMap { ButtonsView.companionProductID(forProductID: $0, in: tabletManager) }
                        .flatMap { tabletManager.contexts[$0] }
                )
            } header: {
                Text(String(localized: "Live Input", comment: "Section header: live input state and pen position"))
                    .appFont(.headline)
            }
            Section {
                captureSection
                diagnosticSection
            } header: {
                Text(String(localized: "Diagnostics", comment: "Section header: device diagnostics and data collection"))
                    .appFont(.headline)
            }
        }
        .onChange(of: tabletManager.accessibilityReading) { _ in
            accessibilityGranted = TabletManager.accessibilityInEffect
            accessibilityLimited = TabletManager.accessibilityLimitedToChosenApps
        }
        .onAppear {
            refresh()
            // A capture only runs while the guide sheet is up, but this view
            // can still disappear under it (tab switch), stopping the poll
            // timer. Resume it, or catch up on the auto-stop if
            // that fired while we weren't watching.
            if rawCaptureRunning {
                if !HIDCapture.shared.isCapturing {
                    finishRawCaptureTeardown()
                } else if rawCaptureCountTimer == nil {
                    startRawCapturePollTimer()
                }
            }
            rawCaptureHeldElsewhere = DiagnosticSession.rawCaptureHeldByOther(than: diagnosticSession)
            handleCollectionRequest()
        }
        .onReceive(collectionRequest.$target) { _ in DispatchQueue.main.async { handleCollectionRequest() } }
        .background(WindowReader(ref: windowRef))
        .onDisappear {
            rawCaptureCountTimer?.invalidate()
            rawCaptureCountTimer = nil
        }
        // No Escape handler here: the capture sheet owns Escape while it's up.
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSApplication.didBecomeActiveNotification)
        ) { _ in refresh() }
        .sheet(isPresented: $showCaptureGuide) {
            CaptureGuideView(
                engine: captureEngine,
                tabletManager: tabletManager,
                productID: productID ?? 0,
                onDismiss: {
                    showCaptureGuide = false
                    // Still running here means `onFinalizeRawCapture` never
                    // ran — the user cancelled. Discard rather than finalize:
                    // no package is built around it, so saving would leave a
                    // partial recording behind that looks like a real one.
                    if rawCaptureRunning { discardRawCapture() }
                    rawCaptureHeldElsewhere = DiagnosticSession.rawCaptureHeldByOther(
                        than: diagnosticSession)
                },
                onFinalizeRawCapture: {
                    // The raw log starts first, so it reaches the shared
                    // time limit a moment before the session does. It's
                    // saved by then; package that file.
                    if rawCaptureRunning { finishRawCaptureTeardown() }
                    return rawCaptureSavedURL
                },
                // Packaging moves the raw log into the zip and deletes it.
                onSaved: { rawCaptureSavedURL = $0 }
            )
            // Backstop, not the primary path: the raw capture starts before
            // the sheet is presented, so a dismissal route that skips
            // `onDismiss` — a startup error, Escape, or a future third exit
            // — would otherwise leave it recording with no UI to stop it.
            // Tied to the sheet's own disappearance, which every route
            // reaches. Idempotent via `ownsRawCapture`.
            .onAppear { CaptureActivity.shared.begin(captureEngine, in: windowRef) }
            .onDisappear {
                CaptureActivity.shared.end(captureEngine)
                // Same reasoning as `onDismiss`: reaching here still running
                // means no package was built, so the recording is incomplete.
                if rawCaptureRunning { discardRawCapture() }
                rawCaptureHeldElsewhere = DiagnosticSession.rawCaptureHeldByOther(
                    than: diagnosticSession)
            }
        }
    }

    // MARK: - Actions

    private func refresh() {
        refreshPermissions()
        launchAtLogin = Self.knownLaunchAtLogin
        // Both system queries are round trips to services, about 60 ms
        // together, so they run off the main thread, and main never waits
        // on the pen thread for its readings either.
        Task {
            let pen = await penReadings()
            if let names = Self.knownRunningAppNames { conflicts = detectConflicts(liveNames: names, pen: pen) }
            showDiagnostics(pen)
            async let login = Self.readLaunchAtLogin()
            async let names = Task.detached { Self.runningAppNames() }.value
            let (enabled, liveNames) = await (login, names)
            Self.knownRunningAppNames = liveNames
            launchAtLogin = enabled
            conflicts = detectConflicts(liveNames: liveNames, pen: pen)
            showDiagnostics(pen)
        }
    }

    /// Last login-item state read, so a new window shows it without waiting.
    static var knownLaunchAtLogin = false

    static func readLaunchAtLogin() async -> Bool {
        let enabled = await Task.detached { SMAppService.mainApp.status == .enabled }.value
        knownLaunchAtLogin = enabled
        return enabled
    }

    /// Running apps at the last check, so a new window lists conflicts at once.
    static var knownRunningAppNames: Set<String>?

    /// Reads the login-item state and running apps at launch, before any
    /// window asks for them.
    static func prewarmSystemQueries() {
        Task { _ = await readLaunchAtLogin() }
        Task { knownRunningAppNames = await Task.detached { runningAppNames() }.value }
    }

    nonisolated private static func runningAppNames() -> Set<String> {
        let running = NSWorkspace.shared.runningApplications
        var names = Set(running.compactMap { $0.localizedName })
        names.formUnion(running.compactMap { $0.bundleIdentifier })
        return names
    }

    /// Split out so a grant made in System Settings is picked up on app
    /// reactivation without rebuilding the whole snapshot.
    ///
    /// Re-opens the HID manager when Input Monitoring is now granted — a
    /// grant that arrives after launch leaves the manager closed from its
    /// failed open, so without this the row would read Granted while the
    /// tablet stayed dead.
    private func refreshPermissions() {
        accessibilityGranted = TabletManager.accessibilityInEffect
        accessibilityLimited = TabletManager.accessibilityLimitedToChosenApps
        inputMonitoringGranted =
            IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        if inputMonitoringGranted {
            tabletManager.reopenIfClosed()
        }
        tabletManager.refreshPermissionState()
    }

    /// Single choke point for updating `diagnosticSnapshot`, so every
    /// trigger also stamps `diagnosticSnapshotAt`.
    func refreshDiagnosticSnapshot() {
        Task { showDiagnostics(await penReadings()) }
    }

    private func showDiagnostics(_ pen: PenThreadReadings) {
        diagnosticSnapshot = buildDiagnosticText(pen: pen)
        diagnosticSnapshotAt = Date()
        textHasSelection = false
    }

    /// Copied on the pen thread, which updates these with every report.
    private func penReadings() async -> PenThreadReadings {
        await HIDThread.shared.value { [injector = tabletManager.activeContext?.injector] in
            PenThreadReadings(injector: injector, probe: .shared)
        }
    }

    /// Ask for Accessibility: the system alert when it can still appear,
    /// System Settings when it can't (the alert only shows on an app's
    /// first ask, silent forever after — its own button already covers the
    /// Settings route, so calling both would stack redundant windows).
    func requestAccessibility() {
        if tabletManager.promptForAccessibilityIfNeeded() { return }
        openSettingsPane(Self.accessibilityAnchor)
    }

    /// Undoes a grant limited to chosen apps, which System Settings won't
    /// let the user remove (its − stays dimmed), then asks again so MockTab
    /// is listed under Recently Requested, and opens the page.
    func startAccessibilityOver() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        Task.detached {
            for service in ["AccessibilityPerTarget", "Accessibility"] {
                let reset = Process()
                reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                reset.arguments = ["reset", service, id]
                try? reset.run()
                reset.waitUntilExit()
            }
            await MainActor.run {
                // The value of `kAXTrustedCheckOptionPrompt`.
                AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as NSDictionary)
                refreshPermissions()
                openSettingsPane(Self.accessibilityAnchor)
            }
        }
    }

    /// Ask for Input Monitoring, then open System Settings if it isn't
    /// granted: after a refusal, after an earlier denial, or on macOS 27.3,
    /// which shows no alert but lists MockTab there with its switch off.
    /// `IOHIDRequestAccess` returns only once answered, so its result holds.
    func requestInputMonitoring() {
        let granted = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        refreshPermissions()
        if !granted {
            openSettingsPane(Self.inputMonitoringAnchor)
        }
    }

    // Privacy & Security pane anchors, checked against macOS 27.3's
    // SecurityPrivacyExtension. There the Accessibility anchor opens System &
    // App Protection Override, whose + button lists apps that asked recently.
    static let inputMonitoringAnchor = "Privacy_ListenEvent"
    static let accessibilityAnchor = "Privacy_Accessibility"

    func openSettingsPane(_ anchor: String) {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
        else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Conflict detection

    enum ConflictFinding: Equatable {
        /// Process names or bundle IDs, for the diagnostics text.
        case driver(ConflictProcessMatcher.Vendor, names: [String])
        case interference(pointsPerSample: Double)

        /// What the Conflicts row shows when this is the only finding.
        var rowValue: String {
            switch self {
            case .driver(.wacom, _):
                String(localized: "Wacom driver", comment: "Conflicts status value: Wacom's driver is running")
            case .driver(.openTabletDriver, _):
                "OpenTabletDriver"
            case .driver(.xencelabs, _):
                String(localized: "Xencelabs driver", comment: "Conflicts status value: the Xencelabs driver is running")
            case .interference:
                Self.interferenceTitle
            }
        }

        static var interferenceTitle: String {
            String(localized: "Wireless interference", comment: "Conflicts status value and alert title: wireless interference makes the pen jitter")
        }
    }

    private func detectConflicts(liveNames: Set<String>, pen: PenThreadReadings) -> [ConflictFinding] {
        let drivers = ConflictProcessMatcher.matches(liveNames: liveNames).drivers
        var found = Dictionary(grouping: drivers, by: \.vendor)
            .sorted { $0.key < $1.key }
            .map { ConflictFinding.driver($0.key, names: $0.value.map(\.name)) }

        if pen.isJittery {
            found.append(.interference(pointsPerSample: pen.jitterLevel))
        }

        return found
    }

    func showConflictAlert() {
        var vendors: [ConflictProcessMatcher.Vendor] = []
        var interference = false
        for conflict in conflicts {
            switch conflict {
            case .driver(let vendor, _): vendors.append(vendor)
            case .interference: interference = true
            }
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        var paragraphs: [String] = []
        if let vendor = vendors.first, vendors.count == 1 {
            alert.messageText = Self.runningTitle(vendor)
            paragraphs.append(String(localized: "While it runs, the pointer may jump or click on its own. Quit or uninstall it.", comment: "Conflict alert body when one other tablet driver is running"))
        } else if !vendors.isEmpty {
            alert.messageText = String(localized: "Other tablet drivers are running", comment: "Conflict alert title when drivers from two or more vendors are running")
            let names = vendors.map(Self.sentenceName).formatted(.list(type: .and))
            paragraphs.append(String(localized: "While \(names) run, the pointer may jump or click on its own. Quit or uninstall them.", comment: "Conflict alert body when two or more other tablet drivers are running; the argument lists them, such as \"the Wacom driver and OpenTabletDriver\""))
        }
        if interference {
            if vendors.isEmpty {
                alert.messageText = ConflictFinding.interferenceTitle
                paragraphs.append(String(localized: "Move mouse, keyboard, and Wi-Fi receivers away from the tablet.", comment: "Conflict alert body for wireless interference"))
            } else {
                paragraphs.append(String(localized: "Wireless interference also affects the pen. Move mouse, keyboard, and Wi-Fi receivers away from the tablet.", comment: "Conflict alert paragraph for wireless interference, after the text about other drivers"))
            }
        }

        alert.informativeText = paragraphs.joined(separator: "\n\n")
        alert.addButton(withTitle: String(localized: "OK", comment: "Button that closes the conflict alert"))
        alert.runModal()
    }

    private static func runningTitle(_ vendor: ConflictProcessMatcher.Vendor) -> String {
        switch vendor {
        case .wacom:
            String(localized: "The Wacom driver is running", comment: "Conflict alert title")
        case .openTabletDriver:
            String(localized: "OpenTabletDriver is running", comment: "Conflict alert title")
        case .xencelabs:
            String(localized: "The Xencelabs driver is running", comment: "Conflict alert title")
        }
    }

    /// Mid-sentence name, for the list in the alert body.
    private static func sentenceName(_ vendor: ConflictProcessMatcher.Vendor) -> String {
        switch vendor {
        case .wacom:
            String(localized: "the Wacom driver", comment: "Mid-sentence name in a list of running drivers, such as \"the Wacom driver and OpenTabletDriver\"")
        case .openTabletDriver:
            "OpenTabletDriver"
        case .xencelabs:
            String(localized: "the Xencelabs driver", comment: "Mid-sentence name in a list of running drivers, such as \"the Xencelabs driver and OpenTabletDriver\"")
        }
    }

    func enableLaunchAtLogin() {
        do {
            try SMAppService.mainApp.register()
            refresh()
        } catch {
            openLoginItemsPane()
        }
    }

    /// Turn off launch-at-login, falling back to Login Items if the system
    /// refuses. Worth a real action, not just a link — we register this
    /// from one click in the same table, so it's the one item here a user
    /// can enable by accident and needs an easy way back from.
    func disableLaunchAtLogin() {
        do {
            try SMAppService.mainApp.unregister()
            refresh()
        } catch {
            openLoginItemsPane()
        }
    }

    private func openLoginItemsPane() {
        NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!
        )
    }
}

/// Pen-thread values the diagnostics text shows, copied on the pen thread so
/// none is read halfway through an update.
struct PenThreadReadings: Sendable {
    struct Probe: Sendable {
        let reportCount: UInt64
        let averageMs: Double
        let worstMs: Double
        let stallCount: UInt64
        let totalAverageMs: Double
        let totalWorstMs: Double
        let connectStallCount: UInt64
        let connectWorstMs: Double
        let gapHistogramMs: [UInt64]
    }

    /// The hover jitter the conflicts row warns about; false with no
    /// active tablet.
    let isJittery: Bool
    let jitterLevel: Double
    let deadBand: InputInjector.PenDeadBandReading?
    let probe: Probe

    init(injector: InputInjector?, probe p: LatencyProbe) {
        isJittery = injector?.isJittery ?? false
        jitterLevel = Double(injector?.jitterLevel ?? 0)
        deadBand = injector?.penDeadBandReading
        probe = Probe(
            reportCount: p.reportCount, averageMs: p.averageMs, worstMs: p.worstMs,
            stallCount: p.stallCount, totalAverageMs: p.totalAverageMs,
            totalWorstMs: p.totalWorstMs, connectStallCount: p.connectStallCount,
            connectWorstMs: p.connectWorstMs, gapHistogramMs: p.gapHistogramMs)
    }
}
