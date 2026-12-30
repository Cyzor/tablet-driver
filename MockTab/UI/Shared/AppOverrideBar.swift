// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab Authors
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Requires macOS 13+ for .draggable / .dropDestination.

import AppKit
import os
import SwiftUI
import UniformTypeIdentifiers

// MARK: - AppOverrideBar

/// Per-tab application override selector.
///
/// Displays a horizontal, scrollable row of app chips — "Global" plus one chip per
/// app that has a registered override for this tab.
///
/// - Layout: the ScrollView spans the full bar width so the scrollbar track runs
///   edge to edge. Chip content is inset by `chipHorizontalPadding` on the leading
///   side and `addMenuSlotWidth` on the trailing side, for the addMenu panel. That
///   panel overlays `.topTrailing`, constrained to `chipAreaHeight` (the chip row's
///   own height, derived from `chipIconSize`) so it sits flush with the chips and
///   never overlaps a legacy scrollbar track below; its button fills the panel's
///   height (minus a 2 pt inset) to read as a sibling of the chips.
/// - Tap vs. drag (tablet-optimized): a quick tap selects the override; a
///   long-press (~0.45 s) then drag shows a ghost preview and allows reordering.
///   `armMaxDrift` is wider than the usual tap slop to absorb stylus jitter.
/// - Overflow: gradient-fade overlays signal clipped content in overlay-scrollbar
///   mode, suppressed when "Always show scrollbars" is on (the track already
///   signals it there).
/// - Drag-over: the hovered drop-target chip opens a gap to its left before the
///   drop lands.
/// - Chip appearance: unselected chips use the system `.quaternary` hierarchical
///   fill (tracks light/dark, vibrancy, Increase Contrast automatically). Selected
///   chips use a translucent accent tint rather than a full fill.  Global is
///   visible almost continuously and shouldn't demand attention; tone softens
///   further when the window isn't key.
/// - Icon size: all chip geometry derives from `chipIconSize`; changing it scales
///   chip height and `chipAreaHeight` together, keeping the addMenu panel sized.
/// - Right-click provides Rename / Reveal in Finder / Remove.
struct AppOverrideBar: View {
    private var accent: Color { .windowAccent(controlActiveState) }


    // MARK: - Domain key sets

    // The settings each pane shows that an app can override. The chip's dot
    // and the app's Reset Pane to Defaults go by these; settings-catalog-tests
    // checks that every such setting is in exactly one.

    static let areaKeys: Set<String> = [
        "activeAreaX", "activeAreaY", "activeAreaWidth", "activeAreaHeight",
        "proportionalMapping",
    ]

    static let displayKeys: Set<String> = [
        "targetDisplayIndex", "targetDisplayUUID", "toggleDisplayIDs",
        "displayRegionX", "displayRegionY", "displayRegionWidth", "displayRegionHeight",
    ]

    static let pressureKeys: Set<String> = [
        "pressureCurve", "smoothingStrength", "pressureSmoothingStrength", "pressureThreshold",
        "doubleClickTravel",
        "invertRotation", "relativeCursorMovement", "tipUpAssistDelay", "dragThreshold",
        "requireContact",
        "panScrollSpeed", "panScrollMomentum", "panScrollReverse",
        "mouseRelativeMovement", "mouseSpeed",
    ]

    static let buttonKeys: Set<String> = [
        "penButton1Binding", "penButton2Binding", "penButton3Binding",
        "penButton4Binding", "penButton5Binding",
        "tipBinding", "eraserBinding",
        "expressKeyBindings", "bezelButtonBindings",
        "touchRingButtonBinding", "touchRingButtonBinding2",
        "touchRingSlotsJSON", "touchRingActiveSlotIndex", "touchRingActiveSlotIndex2", "reverseRingDirection",
        "rotariesJSON",
    ]

    static let touchKeys: Set<String> = [
        "touchEnabled", "tapToClick", "twoFingerRightClick", "threeFingerDrag", "touchSensitivity",
        "twoFingerScroll", "naturalScrolling", "twoFingerScrollMomentum",
        "pinchZoomEnabled", "rotateEnabled",
        "touchAreaX", "touchAreaY", "touchAreaWidth", "touchAreaHeight",
    ]

    // MARK: - Properties

    @ObservedObject var settings: TabletSettings
    let domainKeys: Set<String>
    let productID: Int?
    /// The pen or mouse this window is for. Dots and resets then go by its own
    /// settings, not by every pen's.
    var shownTool: ToolSettings? = nil
    /// Restores this pane's fields to shipped defaults on the Global layer.
    /// It writes to the selected chip's layer, so the Global chip's menu
    /// selects Global before calling it.
    var onResetToDefaults: (() -> Void)? = nil
    /// Runs after an app chip's pane reset, for settings this pane shows that
    /// belong to another device.
    var onResetAppOverride: ((String) -> Void)? = nil
    /// Runs after apps were removed, all of them or one, for the Quick Keys or
    /// remote used with this tablet, which keeps its own settings for each.
    var onAppsRemoved: ((_ ids: [String], _ all: Bool) -> Void)? = nil

    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    @State private var isDropTargeted = false
    @State private var dragEnabledID: String? = nil
    /// The dragged chip's width, captured on arm — its live frame reads zero
    /// once it collapses to make room for the gap.
    @State private var dragSourceWidth: CGFloat? = nil
    @State private var dragHoverTargetID: String? = nil
    /// True when the hovered insertion point is past the last chip (append at
    /// end); the gap then opens on the last chippy-chip's trailing side.
    @State private var dragHoverAtEnd = false
    /// The chip settling into its slot after a drop, and its remaining
    /// offset from that slot. It starts where the ghost was released.
    @State private var landingChipID: String? = nil
    @State private var landingOffset: CGSize = .zero

    /// The row's and viewport's widths, kept out of view state: a live resize
    /// changes the viewport every frame, and only `chipsOverflow` should
    /// re-run the body.
    @State private var chipWidths = ChipRowWidths()
    @State private var chipsOverflow = false
    /// Chip frames and the drop zone's origin, for drop hit-testing.
    @State private var chipGeometry = ChipRowGeometry()

    // canScrollTrailing is intentionally imprecise: it stays true even when scrolled
    // all the way right, because the alternative (tracking exact offset via a named
    // coordinate space) causes floating-point noise that fires onPreferenceChange on
    // every layout pass, creating a display-rate render loop.
    private var canScrollTrailing: Bool { chipsOverflow }

    private func noteChipWidths(content: CGFloat? = nil, viewport: CGFloat? = nil) {
        if let content { chipWidths.content = content }
        if let viewport { chipWidths.viewport = viewport }
        let overflows = chipWidths.content > chipWidths.viewport
        if overflows != chipsOverflow { chipsOverflow = overflows }
    }

    @State private var alwaysShowScrollbars = (NSScroller.preferredScrollerStyle == .legacy)

    @State private var chipFocusGeneration: Int = 0

    @State private var iconCache: [String: NSImage] = [:]
    @State private var iconRequests = IconRequests()

    @State private var renamingBundleID: String? = nil
    @State private var renameText = ""
    @State private var pendingDropApps: [DroppedApp] = []
    @State private var showMultiDropAlert = false
    /// A removal that would change Device Defaults, waiting for an answer.
    @State private var pendingRemoval: Removal? = nil
    @State private var showRemovalAlert = false
    /// Where the add menu pops up; built on click, so a pane switch never
    /// builds an item per running app.
    @State private var addMenuAnchor = MenuAnchor.Box()
    /// True while the Option key is held — the banner's Reset button becomes
    /// Remove All. Tracked via a local flagsChanged monitor that lives only
    /// while the banner is on screen.
    @State private var optionKeyDown = false

    private var selectedBundleID: String? { settings.activeAppOverride?.bundleID }

    private var isControlActive: Bool {
        controlActiveState == .key
    }

    // MARK: - Constants

    private let longPressDuration: TimeInterval = 0.45
    private let longPressMaxDrift: CGFloat = 18
    /// Horizontal spacing between chips in the row (HStack spacing).
    private let chipRowSpacing: CGFloat = 5
    /// Gap opened ahead of the hovered drop target: wide enough to fit the
    /// chip being dragged, so it reads as "there's room for it here."
    private var dragHoverGap: CGFloat {
        guard let width = dragSourceWidth else { return 60 }
        return width + chipRowSpacing
    }

    private let chipVerticalPadding: CGFloat = 7
    private let chipHorizontalPadding: CGFloat = 14

    private let chipInternalVPadding: CGFloat = 4

    private let addMenuSlotWidth: CGFloat = 42
    private let addMenuButtonWidth: CGFloat = 28
    private let addMenuPanelFadeWidth: CGFloat = 20

    private let chipIconSize: CGFloat = 20

    private var chipAreaHeight: CGFloat {
        chipVerticalPadding * 2 + chipIconSize + chipInternalVPadding * 2
    }

    // MARK: - Body

    var body: some View {
        let _ = BodyCounter.note("AppOverrideBar")
        VStack(spacing: 0) {
            chipBarRow
                .background(TabletColorTheme.barBackgroundColor(for: productID))
                .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted, perform: handleDrop)
                .overlay(
                    isDropTargeted
                    ? RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .padding(.vertical, 2)
                    : nil
                )

            Divider()

            if let override = settings.activeAppOverride {
                overrideBanner(override)
                Divider()
            }
        }
        .alert(
            String(localized: "Rename App", comment: "Alert title when renaming an app override"),
            isPresented: Binding(
                get: { renamingBundleID != nil },
                set: { if !$0 { renamingBundleID = nil } }
            ),
            presenting: renamingBundleID
        ) { bundleID in
            TextField(
                String(localized: "App name", comment: "Placeholder text in app rename field"),
                text: $renameText
            )
            Button("Cancel", role: .cancel) {
                renamingBundleID = nil
            }
            Button("Rename") {
                commitRename(bundleID: bundleID)
            }
        }
        .alert(
            String(
                localized: "Add Multiple Apps?",
                comment: "Alert title when user drops multiple apps"
            ),
            isPresented: $showMultiDropAlert,
            presenting: pendingDropApps
        ) { apps in
            Button(
                String(
                    localized: "Add All (\(apps.count))",
                    comment: "Button label: add all apps from drag drop"
                )
            ) {
                addApps(apps)
            }

            Button("Add First 3 Only") {
                addApps(apps.prefix(3))
            }

            Button("Cancel", role: .cancel) {}
        } message: { apps in
            Text(
                String(
                    localized: "You dropped \(apps.count) apps. Add all of them as overrides?",
                    comment: "Alert when user drag-drops multiple apps into the override bar"
                )
            )
        }
        .alert(
            pendingRemoval.map(removalTitle) ?? "",
            isPresented: $showRemovalAlert,
            presenting: pendingRemoval
        ) { removal in
            Button(removalVerb(removal), role: .destructive) {
                perform(removal, fromDeviceDefaults: true)
            }
            if settings.profileHoldsSettings(forApps: removal.ids, keyScope: removal.keyScope, of: removal.tool) {
                Button(
                    String(
                        localized: "Only in This Profile",
                        comment: "Alert button: remove or reset an app's settings in the active profile and leave Device Defaults alone"
                    )
                ) {
                    perform(removal, fromDeviceDefaults: false)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(
                String(
                    localized: "These settings apply in every profile that doesn't have its own.",
                    comment: "Alert message when removing or resetting an app's settings that belong to Device Defaults"
                )
            )
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSScroller.preferredScrollerStyleDidChangeNotification
            )
        ) { _ in
            alwaysShowScrollbars = (NSScroller.preferredScrollerStyle == .legacy)
        }
    }

    // MARK: - Chip bar row

    private var chipBarRow: some View {
        scrollingChipRow
            .overlay(alignment: .topTrailing) {
                addMenuPanel
                    .frame(height: chipAreaHeight)
            }
            .background(
                ChipKeyboardProxy(
                    focusGeneration: chipFocusGeneration,
                    onLeft: { selectAdjacentChip(offset: -1) },
                    onRight: { selectAdjacentChip(offset: 1) }
                )
            )
    }

    // MARK: - addMenu panel

    private var addMenuPanel: some View {
        let barBG = TabletColorTheme.barBackgroundColor(for: productID)

        return HStack(spacing: 0) {
            LinearGradient(
                colors: [barBG.opacity(0), barBG],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: addMenuPanelFadeWidth)
            .allowsHitTesting(false)

            addMenu
                .frame(width: addMenuButtonWidth)
                .frame(maxHeight: .infinity)
                .padding(.vertical, 2)
                .padding(.trailing, chipHorizontalPadding)
                .background(barBG)
        }
    }

    // MARK: - Scrolling chip row

    private var scrollingChipRow: some View {
        let barBG = TabletColorTheme.barBackgroundColor(for: productID)
        let fadeWidth: CGFloat = 24

        // Suppress the scroller knob in overlay mode: its flash animation drives a
        // display-link that fires enqueueHoverUpdateIfNeeded at refresh rate, spiking CPU.
        // Gradient fades already serve as the overflow indicator in overlay mode.
        return ScrollView(.horizontal, showsIndicators: alwaysShowScrollbars) {
            chipRow
                .padding(.leading, chipHorizontalPadding)
                .padding(.trailing, addMenuSlotWidth)
                .padding(.vertical, chipVerticalPadding)
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .preference(key: ChipContentWidthKey.self, value: geo.size.width)
                    }
                )
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { noteChipWidths(viewport: geo.size.width) }
                    .onChange(of: geo.size.width) { noteChipWidths(viewport: $0) }
            }
        )
        .onPreferenceChange(ChipContentWidthKey.self) { noteChipWidths(content: $0) }
        // The drop zone spans the full scroll-view width (not just the chip
        // HStack) so drops past the last chip land in it — that's what makes
        // append-at-end reachable. Chip frames arrive in the row's coordinate
        // space; the drop zone converts using its own offset within that
        // space, reported via ChipDropZoneOffsetKey.
        .overlay(
            ChipRowDropZone(
                geometry: chipGeometry,
                orderedIDs: settings.appOverrides.map(\.bundleID),
                onHover: { targetID, atEnd in
                    dragHoverTargetID = targetID
                    dragHoverAtEnd = atEnd
                },
                onDrop: { sourceID, index, ghostOrigin in
                    landChip(sourceID, toInsertionIndex: index, from: ghostOrigin)
                }
            )
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: ChipDropZoneOffsetKey.self,
                        value: geo.frame(in: .named(ChipRowCoordinateSpace.name)).origin
                    )
                }
            )
        )
        .onPreferenceChange(ChipDropZoneOffsetKey.self) { chipGeometry.dropZoneOrigin = $0 }
        .overlay(alignment: .trailing) {
            if canScrollTrailing && !alwaysShowScrollbars {
                LinearGradient(
                    colors: [barBG.opacity(0), barBG],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: fadeWidth)
                .allowsHitTesting(false)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: canScrollTrailing)
            }
        }
        // Outside the ScrollView, so chip frames move with the scroll offset
        // and share an origin with the drop zone. Declared on the row, they
        // went stale once a narrow bar scrolled, and drops found no chip.
        .coordinateSpace(name: ChipRowCoordinateSpace.name)
    }

    // MARK: - Chip row

    private var chipRow: some View {
        HStack(spacing: 5) {
            appChip(
                label: String(
                    localized: "Global",
                    comment: "App override bar chip — settings apply to all apps not specifically overridden"
                ),
                icon: nil,
                bundleID: nil,
                isSelected: selectedBundleID == nil
            )

            ForEach(settings.appOverrides) { override in
                let isLast = override.bundleID == settings.appOverrides.last?.bundleID
                appChip(
                    label: override.appName,
                    icon: appIconCached(bundleID: override.bundleID),
                    bundleID: override.bundleID,
                    isSelected: selectedBundleID == override.bundleID,
                    domainKeyCount: heldKeyCount(override)
                )
                .offset(landingChipID == override.bundleID ? landingOffset : .zero)
                // While a gap is open the dragged chip gives up its slot, so
                // the row's width never changes. Growing it tipped a narrow
                // window in and out of overflow, flickering the scroll bar.
                .modifier(ChipCollapsedDragSource(
                    width: dragEnabledID == override.bundleID ? dragSourceWidth : nil,
                    collapsed: dragHoverTargetID != nil,
                    spacing: chipRowSpacing))
                .padding(.leading, dragHoverTargetID == override.bundleID && !dragHoverAtEnd ? dragHoverGap : 0)
                .padding(.trailing, dragHoverAtEnd && isLast ? dragHoverGap : 0)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: ChipFramesKey.self,
                            value: [override.bundleID: geo.frame(in: .named(ChipRowCoordinateSpace.name))]
                        )
                    }
                )
                // Above its neighbors while it settles.
                .zIndex(landingChipID == override.bundleID ? 1 : 0)
            }
        }
        .onPreferenceChange(ChipFramesKey.self) { chipGeometry.chipFrames = $0 }
        // Animated on the combined hover state: crossing from the last chip
        // to the end-of-row zone keeps the same target ID and only flips
        // `atEnd`, so keying on the ID alone would let that gap teleport.
        .animation(
            reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.75),
            value: ChipDragHoverState(targetID: dragHoverTargetID, atEnd: dragHoverAtEnd)
        )
        .animation(
            reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.8),
            value: settings.appOverrides.map(\.bundleID)
        )
    }

    /// Commits a chip drop so the chip settles from where the ghost was
    /// released, like a Dock tile. The open gap already sits where the chip
    /// lands, so the reorder and gap close change no other chip's position
    /// and commit without animation; only the chip's offset animates.
    private func landChip(_ sourceID: String, toInsertionIndex index: Int, from ghostOrigin: CGPoint) {
        let slot = reduceMotion ? nil : openGapOrigin()
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            reorderChip(from: sourceID, toInsertionIndex: index)
            if let slot {
                landingChipID = sourceID
                landingOffset = CGSize(width: ghostOrigin.x - slot.x, height: ghostOrigin.y - slot.y)
            }
            // Disarmed here rather than when the session ends, so the chip
            // lands at rest size instead of lifted.
            dragEnabledID = nil
            dragSourceWidth = nil
            dragHoverTargetID = nil
            dragHoverAtEnd = false
        }
        guard slot != nil else { return }
        // Next turn, once the chip shows at the release point.
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                landingOffset = .zero
            }
        }
        // Once settled, back in line with its neighbors, unless another drag took over.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if landingChipID == sourceID { landingChipID = nil }
        }
    }

    /// The open gap's top-leading corner in the row's coordinate space, which
    /// is where the dragged chip lands. Nil when no gap is open.
    private func openGapOrigin() -> CGPoint? {
        guard let targetID = dragHoverTargetID, let width = dragSourceWidth,
            let frame = chipGeometry.chipFrames[targetID]
        else { return nil }
        // The gap pads the target's leading side, or the last chip's
        // trailing side, and the frames include that padding.
        return CGPoint(x: dragHoverAtEnd ? frame.maxX - width : frame.minX, y: frame.minY)
    }

    /// Reorders `sourceID` to the given insertion index (0…count, where count
    /// means past the last chip), translating to the remove-then-insert
    /// semantics of `settings.reorderAppOverrides(from:to:)`.
    private func reorderChip(from sourceID: String, toInsertionIndex insertion: Int) {
        guard let sourceIdx = settings.appOverrides.firstIndex(where: { $0.bundleID == sourceID })
        else { return }
        let count = settings.appOverrides.count
        // After removing the source, indices past it shift down by one; the
        // destination is the insertion point adjusted for that shift,
        // clamped into valid array bounds.
        let destination = min(max(insertion - (insertion > sourceIdx ? 1 : 0), 0), count - 1)
        guard destination != sourceIdx else { return }

        settings.reorderAppOverrides(from: sourceIdx, to: destination)
    }

    private func selectAdjacentChip(offset: Int) {
        let ids: [String?] = [nil] + settings.appOverrides.map { Optional($0.bundleID) }
        guard !ids.isEmpty,
              let current = ids.firstIndex(where: { $0 == selectedBundleID })
        else { return }
        let next = (current + offset + ids.count) % ids.count
        settings.selectAppOverride(bundleID: ids[next])
    }

    // MARK: - App chip

    @ViewBuilder
    private func appChip(
        label: String,
        icon: NSImage?,
        bundleID: String?,
        isSelected: Bool,
        domainKeyCount: Int = 0
    ) -> some View {
        let isArmed = bundleID != nil && dragEnabledID == bundleID
        let content = chipContent(
            label: label,
            icon: icon,
            isSelected: isSelected,
            isWindowActive: isControlActive,
            domainKeyCount: domainKeyCount
        )
        // Armed (held long enough to drag): lift the chip so the hold has
        // visible confirmation before the pointer moves.
        .scaleEffect(isArmed ? 1.06 : 1)
        .shadow(color: .black.opacity(isArmed ? 0.25 : 0), radius: isArmed ? 4 : 0, y: 2)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isArmed)
        // The visual content stays out of the accessibility tree; the
        // interaction proxy's NSView carries the chip's accessibility element.
        .accessibilityHidden(true)
        .overlay(
            ChipInteractionProxy(
                label: label,
                isSelected: isSelected,
                armDuration: longPressDuration,
                armMaxDrift: longPressMaxDrift,
                onTap: {
                    settings.selectAppOverride(bundleID: bundleID)
                    chipFocusGeneration += 1
                },
                onDoubleTap: {
                    if let bundleID {
                        renamingBundleID = bundleID
                        renameText = label
                    }
                },
                onArm: {
                    landingChipID = nil
                    dragEnabledID = bundleID
                    dragSourceWidth = bundleID.flatMap { chipGeometry.chipFrames[$0]?.width }
                },
                onDisarm: {
                    dragEnabledID = nil
                    dragSourceWidth = nil
                    dragHoverTargetID = nil
                    dragHoverAtEnd = false
                },
                dragPayload: bundleID,
                ghostImage: {
                    renderChipGhost(
                        chipContent(
                            label: label,
                            icon: icon,
                            isSelected: true,
                            isWindowActive: true,
                            domainKeyCount: 0
                        ),
                        colorScheme: colorScheme,
                        scale: displayScale
                    )
                }
            )
        )

        content
        .contextMenu {
            if let bundleID {
                Button {
                    renamingBundleID = bundleID
                    renameText = label
                } label: {
                    Label("Rename…", systemImage: "pencil")
                }

                Button {
                    revealInFinder(bundleID: bundleID)
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }

                if isSelected {
                    Divider()
                    Button {
                        request(.pane(bundleID: bundleID, name: label))
                    } label: {
                        Label("Reset Pane to Defaults", systemImage: "arrow.counterclockwise")
                    }
                    .disabled(!canResetPane(for: bundleID))
                }

                Divider()

                Button(role: .destructive) {
                    request(.app(bundleID: bundleID, name: label))
                } label: {
                    Label("Remove", systemImage: "trash")
                }
            } else if let onResetToDefaults {
                Button {
                    settings.selectAppOverride(bundleID: nil)
                    settings.editingSelection(onResetToDefaults)
                } label: {
                    Label("Reset Pane to Defaults", systemImage: "arrow.counterclockwise")
                }
            }
        }
    }

    /// Whether a reset would clear anything. A tablet's window always offers it.
    private func canResetPane(for app: String) -> Bool {
        shownTool.map { settings.holdsSettings(forApp: app, domainKeys, of: $0) } ?? true
    }

    /// How many of this pane's settings an app holds, for its dot.
    private func heldKeyCount(_ override: TabletSettings.AppOverride) -> Int {
        let held = override.overriddenKeys.intersection(domainKeys)
        guard let shownTool, !held.isEmpty else { return held.count }
        return held.filter { settings.holdsSettings(forApp: override.bundleID, [$0], of: shownTool) }.count
    }

    // MARK: - Removing apps' settings

    private enum RemovalKind {
        /// This pane's settings for one app.
        case pane(bundleID: String, name: String)
        /// Everything for one app.
        case app(bundleID: String, name: String)
        case all
    }

    private struct Removal {
        let kind: RemovalKind
        let ids: [String]
        let keyScope: Set<String>?
        var tool: ToolSettings? = nil
        /// The profile it was asked for. The menu bar can switch profiles
        /// while the question is up.
        let profile: UUID?
    }

    /// Carries out a removal, asking first when it reaches past the profile in
    /// use. Otherwise the chip would stay and the command seem to do nothing.
    private func request(_ kind: RemovalKind) {
        let profile = settings.activeProfile?.id
        let removal = switch kind {
        case .pane(let id, _): Removal(kind: kind, ids: [id], keyScope: domainKeys, tool: shownTool, profile: profile)
        case .app(let id, _): Removal(kind: kind, ids: [id], keyScope: nil, profile: profile)
        case .all: Removal(kind: kind, ids: settings.appOverrides.map(\.bundleID), keyScope: nil, profile: profile)
        }
        if settings.appsInDeviceDefaults(removal.ids, keyScope: removal.keyScope, of: removal.tool).isEmpty {
            perform(removal, fromDeviceDefaults: true)
        } else {
            pendingRemoval = removal
            showRemovalAlert = true
        }
    }

    private func perform(_ removal: Removal, fromDeviceDefaults: Bool) {
        guard settings.activeProfile?.id == removal.profile else { return }
        switch removal.kind {
        case .pane(let id, _):
            settings.removeAppOverride(
                bundleID: id, keyScope: removal.keyScope, of: removal.tool, fromDeviceDefaults: fromDeviceDefaults)
            // A companion has no profiles of the tablet's, so its settings
            // stay when only this one is reset.
            if fromDeviceDefaults { onResetAppOverride?(id) }
        case .app(let id, _):
            settings.removeAppOverride(bundleID: id, fromDeviceDefaults: fromDeviceDefaults)
            onAppsRemoved?(removal.ids, false)
        case .all:
            settings.removeAllAppOverrides(removal.ids, fromDeviceDefaults: fromDeviceDefaults)
            onAppsRemoved?(removal.ids, true)
        }
    }

    private func removalTitle(_ removal: Removal) -> String {
        switch removal.kind {
        case .pane(_, let name):
            String(
                localized: "Reset \(name) in Device Defaults?",
                comment: "Alert title: reset one app's settings for this pane, which belong to Device Defaults rather than the active profile")
        case .app(_, let name):
            String(
                localized: "Remove \(name) from Device Defaults?",
                comment: "Alert title: remove one app's settings, which belong to Device Defaults rather than the active profile")
        case .all:
            String(
                localized: "Remove All Apps from Device Defaults?",
                comment: "Alert title: remove every app's settings, some of which belong to Device Defaults rather than the active profile")
        }
    }

    private func removalVerb(_ removal: Removal) -> LocalizedStringKey {
        switch removal.kind {
        case .pane: "Reset"
        case .app: "Remove"
        case .all: "Remove All"
        }
    }

    // MARK: - Chip visual

    @ViewBuilder
    private func chipContent(
        label: String,
        icon: NSImage?,
        isSelected: Bool,
        isWindowActive: Bool,
        domainKeyCount: Int
    ) -> some View {
        let showsActiveSelection = isSelected && isWindowActive
        let showsInactiveSelection = isSelected && !isWindowActive

        // Active selection uses a translucent accent tint rather than a full
        // accent fill; the Global chip is always visible, and a
        // solid accent pill reads as louder than a near-permanent element
        // should. Unselected chips use the system hierarchical fill, so light
        // and dark, vibrancy, and Increase Contrast come with it.
        let background: AnyShapeStyle = {
            if showsActiveSelection { return AnyShapeStyle(Color(nsColor: .controlAccentColor).opacity(0.22)) }
            if showsInactiveSelection { return AnyShapeStyle(Color(nsColor: .unemphasizedSelectedContentBackgroundColor)) }
            return AnyShapeStyle(.quaternary)
        }()

        let foreground: Color = {
            if showsActiveSelection { return Color(nsColor: .controlAccentColor) }
            if showsInactiveSelection { return Color(nsColor: .unemphasizedSelectedTextColor) }
            return .primary
        }()

        HStack(spacing: 4) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: chipIconSize, height: chipIconSize)
            } else {
                Image(systemName: "globe")
                    .appFont(size: chipIconSize * 0.77)
                    .frame(width: chipIconSize, height: chipIconSize)
                    .foregroundStyle(
                        showsActiveSelection
                            ? Color(nsColor: .controlAccentColor)
                            : Color.secondary
                    )
                    .accessibilityHidden(true)
            }

            Text(label)
                .appFont(size: 11, weight: isSelected ? .medium : .regular)
                .lineLimit(1)

            if domainKeyCount > 0 && !isSelected {
                Circle()
                    .fill(accent)
                    .frame(width: 5, height: 5)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, chipInternalVPadding)
        .background(background)
        .foregroundStyle(foreground)
        .clipShape(Capsule())
        .overlay(
            Capsule().strokeBorder(
                showsActiveSelection ? Color(nsColor: .controlAccentColor).opacity(0.5) : Color(NSColor.separatorColor),
                lineWidth: 0.5
            )
        )
    }

    // MARK: - Helpers

    private func commitRename(bundleID: String) {
        let trimmed = renameText.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        settings.renameAppOverride(bundleID: bundleID, to: trimmed)
        renamingBundleID = nil
    }

    private func revealInFinder(bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            NSSound.beep()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Add menu

    private var addMenu: some View {
        Button(action: showAddMenu) {
            // Titled, or the button takes the symbol's own description
            // ("Add to Home Screen") as its name.
            Label("Add app override", systemImage: "plus.app.fill")
                .labelStyle(.iconOnly)
                .appFont(size: 18, weight: .semibold)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.borderless)
        .background(MenuAnchor(box: addMenuAnchor))
        // Label color at half strength, the scroll-bar tone.
        .opacity(0.5)
        .help("Add a per-app override, or drag an app here from Finder or the Dock")
    }

    private func showAddMenu() {
        guard let anchor = addMenuAnchor.view else { return }
        let menu = NSMenu()
        let apps = runningAppsToOffer()
        if apps.isEmpty {
            let item = NSMenuItem(
                title: String(localized: "No other apps running"), action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        for app in apps {
            let icon = app.icon.map { Self.downsampledIcon($0, pointSize: chipIconSize) }
            menu.addItem(ClosureMenuItem(title: app.localizedName ?? "", image: icon) {
                addApp(bundleID: app.bundleIdentifier ?? "", name: app.localizedName ?? "")
            })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(
            title: String(localized: "Other…"),
            image: NSImage(systemSymbolName: "folder", accessibilityDescription: nil),
            handler: browseForApp))
        let below = anchor.isFlipped ? anchor.bounds.maxY + 4 : anchor.bounds.minY - 4
        menu.popUp(positioning: nil, at: NSPoint(x: anchor.bounds.minX, y: below), in: anchor)
    }

    // MARK: - Drop handling

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        // Item providers call back on arbitrary threads, possibly at once.
        // Keyed by position, so the apps keep their dragged order.
        let loaded = OSAllocatedUnfairLock(initialState: [Int: URL]())
        let group = DispatchGroup()

        for (index, provider) in providers.enumerated() where provider.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    loaded.withLock { $0[index] = url }
                }
                group.leave()
            }
        }

        // Reading an app on a slow drive can take a while. Without `@Sendable`
        // the closure belongs to the main thread, and running it here crashes.
        group.notify(queue: .global(qos: .userInitiated)) { @Sendable in
            let urls = loaded.withLock { $0 }.sorted { $0.key < $1.key }.map(\.value)
            let apps = urls.compactMap(DroppedApp.init)
            guard !apps.isEmpty else { return }
            Task { @MainActor in
                if apps.count <= 3 {
                    addApps(apps)
                } else {
                    pendingDropApps = apps
                    showMultiDropAlert = true
                }
            }
        }

        return true
    }

    private func addApps(_ apps: some Sequence<DroppedApp>) {
        for app in apps { addApp(bundleID: app.bundleID, name: app.name) }
    }

    private func browseForApp() {
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose an app to give its own settings", comment: "Message in the file picker for adding an app override")
        panel.prompt = String(localized: "Add App Override")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        guard panel.runModal() == .OK, let url = panel.url else { return }

        Task {
            if let app = await Task.detached(operation: { DroppedApp(url) }).value { addApps([app]) }
        }
    }

    private func addApp(bundleID: String, name: String) {
        guard bundleID != Bundle.main.bundleIdentifier else { return }
        settings.addAppOverride(bundleID: bundleID, appName: name)
    }

    /// The app's icon once it's loaded. The first call loads it away from
    /// the main thread; an app that isn't installed is asked about once.
    private func appIconCached(bundleID: String) -> NSImage? {
        if let hit = iconCache[bundleID] { return hit }
        guard iconRequests.bundleIDs.insert(bundleID).inserted else { return nil }
        let pointSize = chipIconSize
        Task {
            let bitmap = await Task.detached(priority: .userInitiated) {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).flatMap {
                    Self.downsampled(NSWorkspace.shared.icon(forFile: $0.path), pointSize: pointSize)
                }
            }.value
            if let bitmap {
                iconCache[bundleID] = NSImage(cgImage: bitmap, size: NSSize(width: pointSize, height: pointSize))
            }
        }
        return nil
    }

    /// `NSWorkspace` icons carry every representation up to the app's largest
    /// `.icns` size (often 1024pt+ at retina). Rendered at chip size that's a
    /// lot of wasted GPU-backed surface — rasterizing once to a small bitmap
    /// here, the same way `DisplayView.loadThumbnail` caps wallpaper
    /// thumbnails, keeps the cached icon's backing store proportional to what's
    /// actually drawn on screen.
    nonisolated private static func downsampled(_ image: NSImage, pointSize: CGFloat, scale: CGFloat = 2) -> CGImage? {
        let pixelSize = Int(pointSize * scale)
        guard pixelSize > 0,
            let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
            let context = CGContext(
                data: nil, width: pixelSize, height: pixelSize,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
        return context.makeImage()
    }

    private static func downsampledIcon(_ image: NSImage, pointSize: CGFloat) -> NSImage {
        downsampled(image, pointSize: pointSize).map {
            NSImage(cgImage: $0, size: NSSize(width: pointSize, height: pointSize))
        } ?? image
    }

    private func runningAppsToOffer() -> [NSRunningApplication] {
        let myBundleID = Bundle.main.bundleIdentifier ?? ""
        let registered = Set(settings.appOverrides.map(\.bundleID))

        return NSWorkspace.shared.runningApplications
            .filter {
                $0.activationPolicy == .regular
                && ($0.bundleIdentifier ?? "") != myBundleID
                && !registered.contains($0.bundleIdentifier ?? "")
                && $0.bundleIdentifier != nil
                && $0.localizedName != nil
            }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    // MARK: - Override banner

    private func overrideBanner(_ override: TabletSettings.AppOverride) -> some View {
        HStack(spacing: 6) {
            if let icon = appIconCached(bundleID: override.bundleID) {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 14, height: 14)
            }

            Text(
                String(
                    localized: "Settings for \(override.appName)",
                    comment: "Override banner label — which app's settings are being edited"
                )
            )
            .appFont(.settingsLabel)
            .help(
                String(
                    localized: "Changes apply only when \(override.appName) is active",
                    comment: "Tooltip on the override banner — per-app overrides only apply to that app"
                )
            )

            Spacer()

            Button(
                optionKeyDown
                    ? String(
                        localized: "Remove All",
                        comment: "Override banner button while Option is held — removes every app's overrides for this tablet"
                    )
                    : String(
                        localized: "Reset",
                        comment: "Override banner button — removes this app's overrides for this tab"
                    )
            ) {
                // Read the modifier at click time rather than trusting the
                // displayed state, so a release between render and click
                // can't remove more than the label promised.
                if NSEvent.modifierFlags.contains(.option) {
                    request(.all)
                } else {
                    request(.pane(bundleID: override.bundleID, name: override.appName))
                }
            }
            .disabled(!optionKeyDown && !canResetPane(for: override.bundleID))
            .appFont(.settingsLabel)
            .appControlSize(.small)
            .help(
                optionKeyDown
                    ? String(
                        localized: "Remove every app's overrides for this tablet",
                        comment: "Help: Option-click removes all per-app overrides for this tablet"
                    )
                    : String(
                        localized: "Remove all \(override.appName) overrides for this tab",
                        comment: "Help: remove all per-app overrides for current tab"
                    )
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(Color.accentColor.opacity(0.08))
        .tracksOptionKey($optionKeyDown)
    }
}

/// Apps whose icons were asked for; writes don't invalidate views.
private final class IconRequests {
    var bundleIDs: Set<String> = []
}

/// An app the user dropped or chose, read from its bundle.
private struct DroppedApp: Sendable {
    let bundleID: String
    let name: String

    init?(_ url: URL) {
        guard let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier else { return nil }
        self.bundleID = bundleID
        name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? url.deletingPathExtension().lastPathComponent
    }
}

/// Plain storage for the chip row's widths; writes don't invalidate views.
private final class ChipRowWidths {
    var content: CGFloat = 0
    var viewport: CGFloat = 0
}
