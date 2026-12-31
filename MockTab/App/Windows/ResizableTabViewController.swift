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

// MARK: - ResizableTabViewController

final class ResizableTabViewController: NSTabViewController {

    /// The narrowest window the panes lay out in. A full tablet's toolbar
    /// already forces this, but a three-tab window (Quick Keys, ExpressKey
    /// Remote) would otherwise clip Info's status table.
    static let minimumPaneWidth: CGFloat = 640

    /// The same for a pen's or mouse's own window, which has only the two panes
    /// that lay out narrower. Two then fit beside a tablet's window.
    static let minimumToolPaneWidth: CGFloat = 500
    /// Wide enough that no caption wraps in any language.
    static let defaultToolPaneWidth: CGFloat = 600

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
        keepWindowResizable()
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
    }

    @objc private func windowDidResize(_ notification: Notification) {
        guard !isProgrammaticResize else { return }
        userHasResized = true
    }

    /// Undoes any limit a pane switch put on the window. Not an `NSWindow`
    /// subclass overriding `styleMask`: AppKit reads that on a background
    /// queue, where a main-actor override traps.
    private func keepWindowResizable() {
        guard let window = view.window else { return }
        if !window.styleMask.contains(.resizable) { window.styleMask.insert(.resizable) }
        // AppKit's own "no limit".
        let unlimited = CGFloat(Float.greatestFiniteMagnitude)
        if window.maxSize.height < unlimited { window.maxSize.height = unlimited }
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
}
