// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

extension NSWindow {
    /// Grows the current frame up to `minSize` in either dimension if it's
    /// currently smaller, keeping the top-left corner anchored. No-op if the
    /// frame already meets `minSize`. Needed because `setFrame`/`setContentSize`
    /// don't enforce `minSize` themselves — only interactive resizing and
    /// `zoom(_:)` do.
    func clampToMinSize() {
        let current = frame
        let width = max(current.width, minSize.width)
        let height = max(current.height, minSize.height)
        guard width > current.width || height > current.height else { return }
        setFrame(
            NSRect(
                x: current.minX,
                y: current.maxY - height,
                width: width,
                height: height),
            display: false)
    }
}

// MARK: - ResizableWindow

final class ResizableWindow: NSWindow {

    @objc dynamic override var styleMask: NSWindow.StyleMask {
        get { super.styleMask }
        set { super.styleMask = newValue.union(.resizable) }
    }

    @objc dynamic override var maxSize: NSSize {
        get { NSSize(width: super.maxSize.width, height: .greatestFiniteMagnitude) }
        set { super.maxSize = NSSize(width: newValue.width, height: .greatestFiniteMagnitude) }
    }
}

// MARK: - ResizableTabViewController

final class ResizableTabViewController: NSTabViewController {

    /// The narrowest window the panes lay out in. A full tablet's toolbar
    /// already forces this, but a three-tab window (Quick Keys, ExpressKey
    /// Remote) would otherwise clip Info's status table.
    static let minimumPaneWidth: CGFloat = 640

    /// The window's minimum width for `tabCount` toolbar tabs: about 70 pt per
    /// tab plus 80 pt of chrome, and never narrower than the panes need.
    static func minimumWidth(forTabCount tabCount: Int) -> CGFloat {
        max(CGFloat(tabCount) * 70 + 80, minimumPaneWidth)
    }

    private var defaultTabSizes: [String: NSSize] = [:]

    /// The minimum width the toolbar needs. The visible pane may raise it.
    var toolbarFloorWidth: CGFloat = minimumPaneWidth {
        didSet { applyMinimumWidth() }
    }

    /// The visible pane's own minimum width, as its content reports it.
    private var paneMinimumWidth: CGFloat = 0

    func paneNeeds(width: CGFloat) {
        guard abs(paneMinimumWidth - width) > 0.5 else { return }
        paneMinimumWidth = width
        applyMinimumWidth()
    }

    private func applyMinimumWidth() {
        guard let window = view.window else { return }
        let width = max(toolbarFloorWidth, paneMinimumWidth.rounded(.up))
        guard abs(window.minSize.width - width) > 0.5 else { return }
        window.minSize = NSSize(width: width, height: 500)
        // setFrame and setContentSize don't enforce minSize on their own.
        isProgrammaticResize = true
        window.clampToMinSize()
        isProgrammaticResize = false
    }

    /// Set to true the first time the user manually resizes the window.
    /// Once set, tab switches no longer resize the window — the user's
    /// chosen size is used for all tabs.
    private var userHasResized = false

    /// Guards the toolbar-based minSize computation so we only apply it on the
    /// first appearance, not on every subsequent show (where window.frame.width
    /// could reflect a user-chosen large size and produce an inflated floor).
    private var hasAppliedMinSize = false

    /// True while this controller is itself resizing the window (tab-switch
    /// auto-size, min-size clamp) — `windowDidResize` must not mistake these
    /// for a user drag, or `userHasResized` latches true on the very first
    /// programmatic resize and every future tab switch stops auto-sizing.
    private var isProgrammaticResize = false

    /// Called when the active tab changes — used to notify TabletManager
    /// whether the Info tab is currently visible.
    var onTabSelected: ((String?) -> Void)?

    func register(defaultSize: NSSize, forTabLabeled label: String) {
        defaultTabSizes[label] = defaultSize
    }

    /// Suppress auto-sizing on tab switches — call this when restoring a
    /// window whose size was explicitly saved by the user.
    func suppressAutoResize() {
        userHasResized = true
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        // Don't set the tab's preferredContentSize here: `showTab(at:)` calls
        // `suppressAutoResize()` before the window is laid out, so it would
        // pin a zero size and leave the window unresizable.
        // `applyDefaultSize`'s `!userHasResized` guard already keeps a
        // user-sized window as it is.
        super.tabView(tabView, didSelect: tabViewItem)
        applyDefaultSize(for: tabViewItem)
        onTabSelected?(tabViewItem?.label)
        updateWindowTitle(for: tabViewItem)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        onTabSelected?(tabViewItems[safe: selectedTabViewItemIndex]?.label)
        updateWindowTitle(for: tabViewItems[safe: selectedTabViewItemIndex])

        // Begin tracking resize events now that the window exists.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidResize(_:)),
            name: NSWindow.didResizeNotification,
            object: view.window)

        // Derive minimum width from the toolbar's actual laid-out item frames.
        // Deferred by one main-queue cycle: viewDidAppear fires before the toolbar
        // finishes its own layout pass, so item frames can still be zero at this
        // point. Applied once; subsequent shows leave the measured value in place.
        if !hasAppliedMinSize, let window = view.window {
            hasAppliedMinSize = true
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                self.toolbarFloorWidth = max(self.toolbarMinWidth(in: window), Self.minimumPaneWidth)
            }
        }
    }

    @objc private func windowDidResize(_ notification: Notification) {
        guard !isProgrammaticResize else { return }
        userHasResized = true
    }

    private func applyDefaultSize(for item: NSTabViewItem?) {
        guard !userHasResized,
            let label = item?.label,
            let size = defaultTabSizes[label],
            let window = view.window
        else { return }
        if abs(window.frame.width - size.width) > 2
            || abs(window.frame.height - size.height) > 2
        {
            isProgrammaticResize = true
            window.setContentSize(size)
            window.clampToMinSize()
            isProgrammaticResize = false
        }
    }

    /// Rebuilds the cached per-tab titles after a device rename, then reapplies
    /// the visible one to the window.
    ///
    /// Walks `deviceTabLabels` rather than tab indices: a device that hides
    /// some tabs (the aux-only Quick Keys puck) shifts every index after the
    /// gap, so position is not a reliable stand-in for identity here.
    func retitleDeviceTabs(deviceLabel: String) {
        for item in tabViewItems {
            let label = item.label
            guard deviceTabLabels.contains(label) else { continue }
            let title = "\(label) — \(deviceLabel)"
            item.viewController?.title = title
            (item.viewController as? LazyHostingViewController)?.retitleHosted(title)
        }
        updateWindowTitle(for: tabViewItems[safe: selectedTabViewItemIndex])
    }

    /// Base labels of the tabs whose titles carry the device name. Populated by
    /// `addTab` as it builds them, so it reflects the tabs this window actually
    /// has rather than the full catalog.
    private var deviceTabLabels: Set<String> = []

    func markDeviceTab(label: String) {
        deviceTabLabels.insert(label)
    }

    private func updateWindowTitle(for item: NSTabViewItem?) {
        guard let window = view.window else { return }
        // hosting.title was set to "Label — DeviceName" for all tabs in addTab.
        if let title = item?.viewController?.title, !title.isEmpty {
            window.title = title
        }
    }

    /// Returns the minimum window width needed to show all toolbar tab items
    /// without overflow, measured from the actual laid-out views.
    ///
    /// `NSTabViewController(.toolbar)` items use standard (non-custom-view) toolbar
    /// items, so `NSToolbarItem.view` is nil and cannot be measured directly.
    /// Instead this locates the toolbar container in the window frame hierarchy
    /// and reads item positions from it. Falls back to a per-tab formula —
    /// independent of current window width, so it stays correct even when a
    /// previously-saved narrow frame is restored before this runs.
    private func toolbarMinWidth(in window: NSWindow) -> CGFloat {
        // Fast path: custom-view toolbar items (not the NSTabViewController case,
        // but included for completeness/future-proofing).
        if let toolbar = window.toolbar {
            let widths = toolbar.items.compactMap { $0.view?.frame.width }.filter { $0 > 8 }
            if !widths.isEmpty {
                return widths.reduce(0, +) + 32
            }
        }

        // Locate the toolbar container: it sits above the content view as a
        // sibling inside the window frame view, spanning most of the window width.
        let expectedCount = tabViewItems.count
        if let contentView = window.contentView,
            let frameView = contentView.superview
        {
            let contentTop = contentView.frame.maxY
            for candidate in frameView.subviews where candidate !== contentView {
                guard candidate.frame.minY >= contentTop - 2,
                    candidate.frame.width > window.frame.width * 0.5
                else { continue }
                // Sort children left-to-right; skip hairlines and zero-size views.
                let items = candidate.subviews
                    .filter { $0.frame.width > 20 }
                    .sorted { $0.frame.minX < $1.frame.minX }
                // Require all tab items to be visible. Fewer means the toolbar is
                // already in overflow (window too narrow) or this is the wrong view.
                guard items.count >= expectedCount else { continue }
                // The rightmost item edge plus a small trailing margin gives the
                // minimum window width. Item x-coordinates already account for the
                // window chrome on the left, so no additional chrome offset is needed.
                return (items.last?.frame.maxX ?? 0) + 8
            }
        }

        // Formula fallback: ~70 pt per tab item (icon + truncated label + spacing,
        // empirically stable across locales) plus ~80 pt for window chrome and
        // margins. Derived from tab count, so it adapts to Touch being present
        // or absent and does not depend on the current window width.
        return CGFloat(expectedCount) * 70 + 80
    }
}
