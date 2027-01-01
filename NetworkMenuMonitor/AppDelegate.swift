import AppKit
import Combine
import OSLog
import SwiftUI

private final class ResourcePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func performClose(_ sender: Any?) { close() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private enum Constants {
        static let popoverSizeExpanded = NSSize(width: 860, height: 620)
        static let popoverSizeCompact = NSSize(width: 860, height: 620)
        static let minimumStatusItemLength: CGFloat = 28
        static let minimumPopoverWidth: CGFloat = 648
        static let minimumPopoverHeight: CGFloat = 420
        static let popoverScreenMargin: CGFloat = 8
    }

    let viewModel = MenuBarViewModel()
    private lazy var popoverUpdates = PopoverUpdateRelay(viewModel: viewModel)
    private let responsivenessLog = Logger(subsystem: "com.klovinad.MacResourceBar", category: "Responsiveness")
    private var panel: ResourcePanel?
    private var panelVisible: Bool { panel?.isVisible == true }
    private var pendingPanelRelease: DispatchWorkItem?
    private let statusMenu = NSMenu()
    private var statusItem: NSStatusItem?
    private var renderedStatusItemToolTip: String?
    private var renderedStatusItemAccessibilityValue: String?
    private var appliedStatusItemLength: CGFloat?
    private var cachedGraphicPresentation: (
        style: MenuBarViewModel.MenuBarLabelStyle,
        entries: [MenuBarGraphicEntry],
        maximumWidth: CGFloat,
        presentation: StatusItemPresentation
    )?
    private var trayUpdateObserver: AnyCancellable?
    private var trayOrderingObserver: AnyCancellable?
    private var settingsObserver: NSObjectProtocol?
    private var statusItemEventMonitor: Any?
    private var globalStatusItemEventMonitor: Any?
    private var popoverDismissEventMonitor: Any?
    private var globalPopoverDismissEventMonitor: Any?
    private var settingsWindow: NSWindow?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        bindViewModel()
        observeSettingsRequests()
        ensureStatusItem()
        if CommandLine.arguments.contains("--show-popover") {
            showPopover()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        ensureStatusItem()
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel.stopMonitoring()
        if let statusItemEventMonitor {
            NSEvent.removeMonitor(statusItemEventMonitor)
            self.statusItemEventMonitor = nil
        }
        if let globalStatusItemEventMonitor {
            NSEvent.removeMonitor(globalStatusItemEventMonitor)
            self.globalStatusItemEventMonitor = nil
        }
        removePopoverDismissEventMonitor()
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        ensureStatusItem()
        showPopover()
        return true
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        false
    }

    func application(_ application: NSApplication, shouldSaveApplicationState coder: NSCoder) -> Bool {
        false
    }

    func application(_ application: NSApplication, shouldRestoreApplicationState coder: NSCoder) -> Bool {
        false
    }

    private func panelDidClose() {
        responsivenessLog.info("Panel closed")
        removePopoverDismissEventMonitor()
        viewModel.setPopoverVisible(false)
        popoverUpdates.pause()
        // Keep rapid reopenings warm, then release the hidden SwiftUI graph.
        // The model owns history, filters and the last process snapshot.
        pendingPanelRelease?.cancel()
        let release = DispatchWorkItem { [weak self] in
            guard let self, !self.panelVisible else { return }
            self.panel?.contentViewController = nil
            self.panel = nil
            self.pendingPanelRelease = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, !self.panelVisible else { return }
                // Return free pages after AppKit finishes tearing down the window.
                DispatchQueue.global(qos: .utility).async {
                    malloc_zone_pressure_relief(nil, 0)
                }
            }
        }
        pendingPanelRelease = release
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: release)
        updateStatusItemTitle()
        clearStatusItemHighlight()
        DispatchQueue.main.async { [weak self] in
            self?.clearStatusItemHighlight()
        }
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = item.button else { return }

        statusItem = item
        item.autosaveName = nil
        item.behavior = []
        item.isVisible = true
        configureStatusMenu()
        button.target = self
        button.action = #selector(activateStatusItem(_:))
        button.sendAction(on: [.leftMouseUp])
        if let buttonCell = button.cell as? NSButtonCell {
            buttonCell.highlightsBy = []
            buttonCell.showsStateBy = []
        }
        button.imageScaling = .scaleNone
        button.alignment = .left
        button.image = nil
        button.title = ""
        button.attributedTitle = NSAttributedString(string: "")
        button.setAccessibilityLabel("MacResourceBar")

        installStatusItemEventMonitor()
        updateStatusItemTitle()
    }

    private func ensureStatusItem() {
        if let button = statusItem?.button, button.window != nil {
            return
        }

        if let existingItem = statusItem {
            NSStatusBar.system.removeStatusItem(existingItem)
            statusItem = nil
            renderedStatusItemToolTip = nil
            renderedStatusItemAccessibilityValue = nil
            appliedStatusItemLength = nil
        }

        configureStatusItem()
        updateStatusItemTitle()
        statusItem?.isVisible = true
    }

    private func configureStatusMenu() {
        statusMenu.removeAllItems()
        let launchItem = NSMenuItem(
            title: "Launch at login",
            action: #selector(toggleLaunchAtLoginFromMenu(_:)),
            keyEquivalent: ""
        )
        launchItem.target = self
        statusMenu.addItem(launchItem)
        let refreshItem = NSMenuItem(
            title: "High Refresh (1s)",
            action: #selector(toggleHighRefreshFromMenu(_:)),
            keyEquivalent: ""
        )
        refreshItem.target = self
        statusMenu.addItem(refreshItem)
        statusMenu.addItem(.separator())
        statusMenu.addItem(
            withTitle: "Show Popover",
            action: #selector(togglePopoverFromMenu(_:)),
            keyEquivalent: ""
        )
        statusMenu.addItem(
            withTitle: "Settings…",
            action: #selector(openSettings(_:)),
            keyEquivalent: ","
        )
        statusMenu.addItem(.separator())
        statusMenu.addItem(
            withTitle: "Quit",
            action: #selector(quitApplication(_:)),
            keyEquivalent: "q"
        )
        statusMenu.items.forEach { $0.target = self }
    }

    private func installStatusItemEventMonitor() {
        guard statusItemEventMonitor == nil else { return }
        statusItemEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            guard self.eventHitsStatusItemButton(event) else { return event }
            self.showStatusMenuFromStatusItem()
            return nil
        }

        globalStatusItemEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.rightMouseDown]) { [weak self] event in
            let screenPoint = event.locationInWindow
            Task { @MainActor [weak self] in
                guard let self, self.screenPointHitsStatusItemButton(screenPoint) else { return }
                self.showStatusMenuFromStatusItem()
            }
        }
    }

    private func installPopoverDismissEventMonitor() {
        guard popoverDismissEventMonitor == nil else { return }

        popoverDismissEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseUp, .rightMouseUp, .otherMouseUp, .keyDown]
        ) { [weak self] event in
            guard let self, self.panelVisible else { return event }

            if event.type == .keyDown, event.keyCode == 53 {
                self.panel?.close()
                return nil
            }

            if event.type == .leftMouseUp
                || event.type == .rightMouseUp
                || event.type == .otherMouseUp
            {
                let popoverWindow = self.panel
                let statusItemWindow = self.statusItem?.button?.window
                if let eventWindow = event.window,
                   eventWindow !== popoverWindow,
                   eventWindow !== statusItemWindow
                {
                    self.panel?.close()
                }
            }
            return event
        }

        globalPopoverDismissEventMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseUp, .rightMouseUp, .otherMouseUp]
        ) { [weak self] event in
            let screenPoint = event.locationInWindow
            Task { @MainActor [weak self] in
                guard let self, self.panelVisible else { return }
                guard !self.screenPointHitsStatusItemButton(screenPoint) else { return }
                guard !self.screenPointHitsPopover(screenPoint) else { return }
                self.panel?.close()
            }
        }
    }

    private func removePopoverDismissEventMonitor() {
        if let popoverDismissEventMonitor {
            NSEvent.removeMonitor(popoverDismissEventMonitor)
            self.popoverDismissEventMonitor = nil
        }
        if let globalPopoverDismissEventMonitor {
            NSEvent.removeMonitor(globalPopoverDismissEventMonitor)
            self.globalPopoverDismissEventMonitor = nil
        }
    }

    private func eventHitsStatusItemButton(_ event: NSEvent) -> Bool {
        guard let button = statusItem?.button, event.window === button.window else {
            return false
        }

        let point = button.convert(event.locationInWindow, from: nil)
        return button.bounds.contains(point)
    }

    private func screenPointHitsStatusItemButton(_ screenPoint: NSPoint) -> Bool {
        guard let button = statusItem?.button, let window = button.window else {
            return false
        }

        let buttonFrameInWindow = button.convert(button.bounds, to: nil)
        let buttonFrameOnScreen = window.convertToScreen(buttonFrameInWindow)
        return buttonFrameOnScreen.insetBy(dx: -2, dy: -2).contains(screenPoint)
    }

    private func screenPointHitsPopover(_ screenPoint: NSPoint) -> Bool {
        guard let window = panel else {
            return false
        }
        return window.frame.contains(screenPoint)
    }

    private func bindViewModel() {
        trayUpdateObserver = viewModel.trayNeedsUpdate
            .debounce(for: .milliseconds(100), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusItemTitle()
            }

        let externalDiskStructure = viewModel.$externalDiskActivities
            .map { activities in
                activities.map { "\($0.bsdName)|\($0.displayName)" }
            }
            .removeDuplicates()

        trayOrderingObserver = viewModel.$trayMetricOrder
            .removeDuplicates()
            .combineLatest(
                viewModel.$selectedTrayMetrics.removeDuplicates(),
                externalDiskStructure,
                viewModel.$menuBarLabelStyle.removeDuplicates()
            )
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _, _, _ in
                self?.updateStatusItemTitle(force: true)
            }
    }

    private func togglePopoverFromStatusItem() {
        if panelVisible {
            panel?.close()
        } else {
            showPopover()
        }
    }

    @objc
    private func activateStatusItem(_ sender: AnyObject?) {
        if NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            showStatusMenuForCurrentEvent()
        } else {
            togglePopoverFromStatusItem()
        }
    }

    private func showStatusMenuForCurrentEvent() {
        guard let button = statusItem?.button, let event = NSApp.currentEvent else { return }
        showStatusMenu(for: event, in: button)
    }

    private func showStatusMenuFromStatusItem() {
        guard let button = statusItem?.button else { return }
        if panelVisible {
            panel?.close()
        }
        updateStatusMenu()
        statusMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 2), in: button)
    }

    private func showStatusMenu(for event: NSEvent, in button: NSStatusBarButton) {
        if panelVisible {
            panel?.close()
        }
        updateStatusMenu()
        NSMenu.popUpContextMenu(statusMenu, with: event, for: button)
    }

    @objc
    private func togglePopoverFromMenu(_ sender: AnyObject?) {
        if panelVisible {
            panel?.close()
        } else {
            showPopover()
        }
    }

    @objc
    private func quitApplication(_ sender: AnyObject?) {
        NSApp.terminate(sender)
    }

    @objc
    func openSettings(_ sender: AnyObject?) {
        showSettingsWindow()
    }

    @objc
    private func toggleLaunchAtLoginFromMenu(_ sender: AnyObject?) {
        viewModel.setLaunchAtLoginEnabled(!viewModel.launchAtLoginEnabled)
        updateStatusMenu()
        if let message = viewModel.settingsErrorMessage {
            let alert = NSAlert()
            alert.messageText = "Launch at Login"
            alert.informativeText = message
            alert.alertStyle = .warning
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }

    @objc
    private func toggleHighRefreshFromMenu(_ sender: AnyObject?) {
        viewModel.setHighRefreshEnabled(!viewModel.highRefreshEnabled)
        updateStatusMenu()
        updateStatusItemTitle()
    }

    private func updateStatusMenu() {
        statusMenu.item(at: 0)?.state = viewModel.launchAtLoginEnabled ? .on : .off
        statusMenu.item(at: 1)?.state = viewModel.highRefreshEnabled ? .on : .off
        statusMenu.item(at: 3)?.title = panelVisible ? "Hide Popover" : "Show Popover"
    }

    private func observeSettingsRequests() {
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .networkMenuMonitorOpenSettings,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.showSettingsWindow()
            }
        }
    }

    private func resizeSettings(height: CGFloat) {
        guard let window = settingsWindow, let content = window.contentView else { return }
        var frame = window.frame
        let delta = height - content.bounds.height
        guard abs(delta) >= 1 else { return }
        frame.origin.y -= delta
        frame.size.height += delta
        if let screen = window.screen {
            frame.size.height = min(screen.visibleFrame.height, frame.height)
            frame.origin.y = max(screen.visibleFrame.minY, min(frame.minY, screen.visibleFrame.maxY - frame.height))
        }
        window.setFrame(frame, display: true)
    }

    private func showSettingsWindow() {
        if panelVisible {
            panel?.close()
        }

        if let settingsWindow {
            viewModel.setSettingsVisible(true)
            settingsWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let controller = NSHostingController(rootView: SettingsView(viewModel: viewModel) { [weak self] height in
            // The first measurement can arrive while NSWindow is still attaching the hosting view.
            Task { @MainActor [weak self] in
                self?.resizeSettings(height: height)
            }
        })
        let window = NSWindow(contentViewController: controller)
        window.title = "MacResourceBar Settings"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(SettingsView.size)
        window.contentMinSize = SettingsView.size
        window.center()
        settingsWindow = window
        viewModel.setSettingsVisible(true)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? ResourcePanel, closing === panel {
            closing.orderOut(nil)
            panelDidClose()
            return
        }
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        viewModel.setSettingsVisible(false)
        settingsWindow?.contentViewController = nil
        settingsWindow = nil
    }

    func windowDidMiniaturize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        viewModel.setSettingsVisible(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        viewModel.setSettingsVisible(true)
    }

    private func showPopover() {
        guard !panelVisible else { return }
        let started = ProcessInfo.processInfo.systemUptime
        let reused = panel?.contentViewController != nil
        defer {
            let milliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1000
            responsivenessLog.info("Popover layout: \(milliseconds, privacy: .public) ms; reused: \(reused, privacy: .public)")
        }
        ensureStatusItem()
        guard let button = statusItem?.button, let anchor = button.window else { return }

        pendingPanelRelease?.cancel()
        pendingPanelRelease = nil
        popoverUpdates.resume()
        let window = panel ?? makePanel()
        panel = window
        let buttonFrame = anchor.convertToScreen(button.convert(button.bounds, to: nil))
        let size = panelSize()
        let frame = NSRect(x: (buttonFrame.midX - size.width / 2).rounded(),
                           y: buttonFrame.minY - size.height - Constants.popoverScreenMargin,
                           width: size.width, height: size.height)
        let origin = clampedPopoverOrigin(for: frame, on: anchor.screen)
        window.setFrame(NSRect(origin: origin, size: size), display: false)
        window.makeKeyAndOrderFront(nil)
        installPopoverDismissEventMonitor()
        NSApp.activate(ignoringOtherApps: true)
        viewModel.setPopoverVisible(true)
        // A selected status item is drawn on the system highlight pill. Use
        // the matching semantic menu-item foreground while that pill is
        // visible instead of inheriting the lower-alpha label color.
        updateStatusItemTitle(force: true)
        clearStatusItemHighlight()
        DispatchQueue.main.async { [weak self] in
            self?.clearStatusItemHighlight()
        }
    }

    private func makePanel() -> ResourcePanel {
        let window = ResourcePanel(contentRect: NSRect(origin: .zero, size: Constants.popoverSizeExpanded),
                                   styleMask: [.borderless], backing: .buffered, defer: true)
        window.delegate = self
        window.title = "MacResourceBar"
        window.isReleasedWhenClosed = false
        // Explicit dismissal on mouse-up lets native drag sessions finish first.
        window.hidesOnDeactivate = false
        window.level = .popUpMenu
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        window.animationBehavior = .none
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        let controller = NSHostingController(
            rootView: MenuBarPopoverView(viewModel: viewModel, updates: popoverUpdates)
        )
        controller.view.wantsLayer = true
        controller.view.layer?.cornerRadius = 16
        controller.view.layer?.masksToBounds = true
        window.contentViewController = controller
        return window
    }

    private func panelSize() -> NSSize {
        let screenFrame = screenForPopover(window: nil)?.visibleFrame ?? NSScreen.main?.visibleFrame
        let maxWidth = (screenFrame?.width ?? Constants.popoverSizeCompact.width) - (Constants.popoverScreenMargin * 2)
        let maxHeight = (screenFrame?.height ?? Constants.popoverSizeCompact.height) - (Constants.popoverScreenMargin * 2)
        return NSSize(
            width: min(
                maxWidth,
                max(Constants.minimumPopoverWidth, min(Constants.popoverSizeCompact.width, maxWidth))
            ),
            height: min(
                maxHeight,
                max(Constants.minimumPopoverHeight, min(Constants.popoverSizeCompact.height, maxHeight))
            )
        )
    }

    private struct StatusItemPresentation {
        let length: CGFloat
        let graphicImage: NSImage
        let hiddenCount: Int
    }

    private func updateStatusItemTitle(force: Bool = false) {
        guard let item = statusItem, let button = item.button else { return }

        let presentation = statusItemPresentation(preferredStyle: viewModel.menuBarLabelStyle)
        if appliedStatusItemLength.map({ abs($0 - presentation.length) > 0.5 }) ?? true {
            item.length = presentation.length
            appliedStatusItemLength = presentation.length
        }

        // Use the native image-only button. A custom status-item subview
        // makes AppKit repeatedly snapshot the entire view for its replicas.
        if button.image !== presentation.graphicImage {
            button.image = presentation.graphicImage
        }
        if button.imagePosition != .imageOnly { button.imagePosition = .imageOnly }

        let accessibilityComponents = viewModel.menuBarAccessibilityComponents
        let accessibilityValue = accessibilityComponents.joined(separator: ", ")
        if renderedStatusItemAccessibilityValue != accessibilityValue {
            button.setAccessibilityValue(accessibilityValue)
            renderedStatusItemAccessibilityValue = accessibilityValue
        }

        var toolTipLines = [
            accessibilityComponents.joined(separator: " · "),
            viewModel.highRefreshEnabled ? "Updates every second" : "Updates every 10 seconds"
        ]
        if presentation.hiddenCount > 0 {
            toolTipLines.append("\(presentation.hiddenCount) more values in the panel")
        }
        let toolTip = toolTipLines.joined(separator: "\n")
        if renderedStatusItemToolTip != toolTip {
            button.toolTip = toolTip
            renderedStatusItemToolTip = toolTip
        }
    }

    private func statusItemPresentation(
        preferredStyle: MenuBarViewModel.MenuBarLabelStyle
    ) -> StatusItemPresentation {
        let entries = viewModel.menuBarGraphicEntries(for: preferredStyle)
        let maximumWidth = maximumStatusItemLength() - 4
        if let cached = cachedGraphicPresentation, cached.style == preferredStyle,
           cached.entries == entries, cached.maximumWidth == maximumWidth {
            return cached.presentation
        }
        let layout = MenuBarGraphicRenderer.layout(entries: entries, style: preferredStyle, maximumWidth: maximumWidth)
        let presentation = StatusItemPresentation(
            length: max(Constants.minimumStatusItemLength, layout.size.width + 4),
            graphicImage: MenuBarGraphicRenderer.image(for: layout),
            hiddenCount: layout.hiddenCount
        )
        cachedGraphicPresentation = (preferredStyle, entries, maximumWidth, presentation)
        return presentation
    }

    private func clearStatusItemHighlight() {
        guard let button = statusItem?.button else { return }
        button.state = .off
        button.highlight(false)
    }

    private func maximumStatusItemLength() -> CGFloat {
        let screenWidth = screenForPopover(window: nil)?.frame.width ?? 1_440
        return max(
            Constants.minimumStatusItemLength,
            min(
                screenWidth - 48,
                min(720, screenWidth * 0.30)
            )
        )
    }

    private func screenForPopover(window: NSWindow?) -> NSScreen? {
        window?.screen ?? statusItem?.button?.window?.screen ?? NSScreen.main
    }

    private func clampedPopoverOrigin(
        for frame: NSRect,
        on screen: NSScreen?
    ) -> NSPoint {
        guard let screen else { return frame.origin }

        let visibleFrame = screen.visibleFrame.insetBy(
            dx: Constants.popoverScreenMargin,
            dy: Constants.popoverScreenMargin
        )
        let minX = visibleFrame.minX
        let maxX = max(minX, visibleFrame.maxX - frame.width)
        let minY = visibleFrame.minY
        let maxY = max(minY, visibleFrame.maxY - frame.height)

        return NSPoint(
            x: min(max(frame.minX, minX), maxX),
            y: min(max(frame.minY, minY), maxY)
        )
    }

}
