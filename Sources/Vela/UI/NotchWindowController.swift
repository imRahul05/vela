import AppKit
import SwiftUI
import VelaCore

/// Borderless, non-activating floating panel that only accepts key focus when the user opens the expanded hub.
final class NotchPanel: NSPanel {
    var allowsKeyFocus: Bool = false

    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }
}

/// Manages the floating notch panel: display targeting and outside-click dismissal.
/// The panel has a constant size (large enough for the biggest state) so SwiftUI can animate the notch
/// shape and card freely inside it; the transparent remainder is made click-through by toggling
/// `ignoresMouseEvents` according to whether the mouse is over a visible region reported by SwiftUI.
@MainActor
public final class NotchWindowController {
    private let store: VelaStore
    private let displayManager: DisplayManager
    private let panel: NotchPanel
    private var hostingView: NSHostingView<NotchRootView>
    private var outsideClickMonitor: Any?
    private var escapeKeyMonitor: Any?
    private var approvalKeyMonitor: Any?
    private var nowPlayingClickMonitor: Any?
    private var nowPlayingEscMonitor: Any?
    private var swipeMonitor: Any?
    private var swipeAccumulatedX: CGFloat = 0
    private var swipeTriggeredInGesture: Bool = false

    private let panelSize = NotchRootView.panelSize
    private var interactiveRegions: [NotchInteractiveRegion] = []
    /// Moves outside this box can't change anything, so they are dropped first thing.
    private var hotZone: NSRect = .zero
    private var wasInHotZone = false
    private var mouseMoveGlobalMonitor: Any?
    private var mouseMoveLocalMonitor: Any?
    /// Hover-opened hub: first click/key inside marks it "interacted" so it stops auto-collapsing.
    private var hoverInteractionMonitor: Any?
    private var hoverCollapseTask: Task<Void, Never>?
    private var hoverCardCloseTask: Task<Void, Never>?
    private var hoverKeyCardCloseTask: Task<Void, Never>?
    /// Drag-a-file-to-the-notch share shelf (opens on a file drag, idle otherwise).
    private var shareShelfController: ShareShelfController?

    public init(
        store: VelaStore,
        displayManager: DisplayManager,
        shortcutLabel: String,
        onOpenDetailedCleaner: @escaping () -> Void
    ) {
        self.store = store
        self.displayManager = displayManager

        var regionsUpdater: (([NotchInteractiveRegion]) -> Void)?
        let rootView = NotchRootView(
            store: store,
            displayManager: displayManager,
            shortcutLabel: shortcutLabel,
            onOpenDetailedCleaner: onOpenDetailedCleaner,
            onInteractiveRegionsChange: { regions in
                regionsUpdater?(regions)
            }
        )
        self.hostingView = NSHostingView(rootView: rootView)
        self.hostingView.sizingOptions = []
        self.hostingView.autoresizingMask = [.width, .height]
        self.hostingView.wantsLayer = true
        self.hostingView.layer?.backgroundColor = NSColor.clear.cgColor

        let initialRect = NSRect(origin: .zero, size: NotchRootView.panelSize)
        let panel = NotchPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true // click-through until the mouse is over a visible region
        // A plain container holds the SwiftUI notch plus, only while LocalDrop runs, its 2×2 pt hidden web view.
        let container = NSView(frame: initialRect)
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.frame = container.bounds
        container.addSubview(hostingView)
        panel.contentView = container

        self.panel = panel

        regionsUpdater = { [weak self] regions in
            self?.setInteractiveRegions(regions)
        }

        displayManager.onDisplayChanged = { [weak self] in
            self?.repositionOnActiveDisplay()
        }

        repositionOnActiveDisplay()
        observeDisplayMode()
        installMouseTransparencyMonitors()
        installShareShelf(container: container)
    }

    private func installShareShelf(container: NSView) {
        let shelf = ShareShelfModel.shared
        shelf.localDrop.hostView = container
        shelf.prepareNotch = { [weak self] in
            guard let self else { return }
            if self.store.displayMode == .expandedHub { self.store.collapse() }
            self.store.isNowPlayingCardOpen = false
        }
        shareShelfController = ShareShelfController(
            panel: panel,
            isPointInteractive: { [weak self] point in self?.isPointInteractive(point) ?? false },
            isNotchHidden: { [weak self] in self?.store.isNotchHidden ?? true },
            refreshTransparency: { [weak self] in self?.updateMouseTransparency() }
        )
        shelf.launch()
    }

    public func show() {
        repositionOnActiveDisplay()
        panel.orderFrontRegardless()
    }

    public func repositionOnActiveDisplay() {
        guard let screen = displayManager.activeScreen else { return }
        let screenFrame = screen.frame
        let width = min(panelSize.width, screenFrame.width)
        let originX = round(screenFrame.midX - width / 2)
        let originY = screenFrame.maxY - panelSize.height
        panel.setFrame(NSRect(x: originX, y: originY, width: width, height: panelSize.height), display: true)
        panel.contentView?.frame = NSRect(origin: .zero, size: CGSize(width: width, height: panelSize.height))
        hostingView.frame = NSRect(origin: .zero, size: CGSize(width: width, height: panelSize.height))
        updateHotZone()
        updateMouseTransparency()
    }

    // MARK: Click-through for the transparent part of the fixed-size panel

    private func setInteractiveRegions(_ regions: [NotchInteractiveRegion]) {
        guard regions != interactiveRegions else { return }
        interactiveRegions = regions
        updateHotZone()
        updateMouseTransparency()
    }

    private func updateHotZone() {
        hotZone = interactiveScreenRects().reduce(NSRect.null) { $0.union($1) }.insetBy(dx: -24, dy: -24)
    }

    /// Visible regions in screen coordinates (AppKit, bottom-left origin).
    private func interactiveScreenRects() -> [NSRect] {
        let f = panel.frame
        return interactiveRegions.map {
            NSRect(x: f.midX + $0.centerOffset - $0.width / 2, y: f.maxY - $0.top - $0.height, width: $0.width, height: $0.height)
        }
    }

    /// `NSMouseInRect`, not `contains`: a pointer pushed against the top of the screen has y == maxY, which `contains`
    /// counts as outside. That is how most people reach the notch.
    private func isPointInteractive(_ point: NSPoint) -> Bool {
        interactiveScreenRects().contains { NSMouseInRect(point, $0, false) }
    }

    /// The panel only receives mouse events while the cursor is over the notch / card; elsewhere clicks fall through.
    /// Never flips while a button is held so an in-progress click or drag (e.g. hub resize) is not interrupted.
    private func updateMouseTransparency() {
        guard NSEvent.pressedMouseButtons == 0 else { return }
        let point = NSEvent.mouseLocation
        let ignore = !isPointInteractive(point)
        if panel.ignoresMouseEvents != ignore { panel.ignoresMouseEvents = ignore }
        // The panel was click-through until now, so SwiftUI hears nothing until the pointer moves again. Tell it directly:
        // a pointer that shoots onto the notch and stops still opens it. The first region is the notch itself.
        store.updateNotchHover(pointerOnNotch: interactiveScreenRects().first.map { NSMouseInRect(point, $0, false) } ?? false)
    }

    private func installMouseTransparencyMonitors() {
        guard mouseMoveGlobalMonitor == nil else { return }
        // Global monitor sees moves over other apps (panel is click-through there); local sees moves over the panel.
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp, .rightMouseUp]
        mouseMoveGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.pointerChanged(event.type)
        }
        mouseMoveLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.pointerChanged(event.type)
            return event
        }
    }

    /// Nothing to click, hover or drop on while the notch is hidden, so the pointer is not watched at all.
    private func removeMouseTransparencyMonitors() {
        if let m = mouseMoveGlobalMonitor { NSEvent.removeMonitor(m); mouseMoveGlobalMonitor = nil }
        if let m = mouseMoveLocalMonitor { NSEvent.removeMonitor(m); mouseMoveLocalMonitor = nil }
        store.updateNotchHover(pointerOnNotch: false)
    }

    /// Called for every pointer move on the Mac: the common case, a pointer that is nowhere near, must cost next to nothing.
    private func pointerChanged(_ type: NSEvent.EventType) {
        if type == .mouseMoved {
            let near = NSMouseInRect(NSEvent.mouseLocation, hotZone, false)
            defer { wasInHotZone = near }
            guard near || wasInHotZone || store.hubOpenedByHover || store.nowPlayingOpenedByHover
                || ShareShelfModel.shared.isDragging || ShareShelfModel.shared.keyCardOpenedByHover else { return }
        }
        updateMouseTransparency()
        evaluateHoverAutoClose()
        shareShelfController?.handle(type)
    }

    // MARK: Hover-opened hub / Now Playing card: close when the pointer leaves

    /// Runs on pointer moves only. A cancelable grace task exists only while a hover-opened surface has the pointer outside.
    private func evaluateHoverAutoClose() {
        let held = NSEvent.pressedMouseButtons != 0
        let inside = isPointInteractive(NSEvent.mouseLocation)

        // A drawer or approval being open counts as engagement, like a click.
        let engaged = store.hubInteracted || store.activeInlineDrawer != .none || store.pendingApprovalCount > 0 || held
        let collapseHub = store.displayMode == .expandedHub && HoverIntent.shouldAutoCollapse(
            openedByHover: store.hubOpenedByHover, interacted: engaged, pointerInside: inside)
        if collapseHub {
            if hoverCollapseTask == nil {
                hoverCollapseTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(HoverIntent.collapseGrace))
                    guard !Task.isCancelled, let self else { return }
                    self.hoverCollapseTask = nil
                    if self.hoverShouldCollapseHubNow() { self.store.collapse() }
                }
            }
        } else {
            hoverCollapseTask?.cancel(); hoverCollapseTask = nil
        }

        let closeCard = store.displayMode == .collapsed && store.isNowPlayingCardOpen && HoverIntent.shouldAutoCloseMusicCard(
            openedByHover: store.nowPlayingOpenedByHover, pointerInside: inside, mouseButtonHeld: held)
        if closeCard {
            if hoverCardCloseTask == nil {
                hoverCardCloseTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(HoverIntent.collapseGrace))
                    guard !Task.isCancelled, let self else { return }
                    self.hoverCardCloseTask = nil
                    if self.store.nowPlayingOpenedByHover, !self.isPointInteractive(NSEvent.mouseLocation),
                       NSEvent.pressedMouseButtons == 0 {
                        self.store.isNowPlayingCardOpen = false
                    }
                }
            }
        } else {
            hoverCardCloseTask?.cancel(); hoverCardCloseTask = nil
        }

        let shelf = ShareShelfModel.shared
        let closeKeyCard = store.displayMode == .collapsed && shelf.isOpen && shelf.keyCardOpenedByHover && !inside && !held
        if closeKeyCard {
            if hoverKeyCardCloseTask == nil {
                hoverKeyCardCloseTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(HoverIntent.collapseGrace))
                    guard !Task.isCancelled, let self else { return }
                    self.hoverKeyCardCloseTask = nil
                    let shelf = ShareShelfModel.shared
                    if shelf.isOpen, shelf.keyCardOpenedByHover,
                       !self.isPointInteractive(NSEvent.mouseLocation),
                       NSEvent.pressedMouseButtons == 0 {
                        shelf.close()
                    }
                }
            }
        } else {
            hoverKeyCardCloseTask?.cancel(); hoverKeyCardCloseTask = nil
        }
    }

    private func hoverShouldCollapseHubNow() -> Bool {
        store.displayMode == .expandedHub && HoverIntent.shouldAutoCollapse(
            openedByHover: store.hubOpenedByHover,
            interacted: store.hubInteracted || store.activeInlineDrawer != .none || store.pendingApprovalCount > 0
                || NSEvent.pressedMouseButtons != 0,
            pointerInside: isPointInteractive(NSEvent.mouseLocation))
    }

    /// Watches for the first click / key inside a hover-opened hub; it then becomes a normal (focused) hub.
    private func syncHoverInteractionMonitor() {
        let wants = store.displayMode == .expandedHub && store.hubOpenedByHover && !store.hubInteracted
        if wants, hoverInteractionMonitor == nil {
            hoverInteractionMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                guard let self, event.window === self.panel else { return event }
                self.store.hubInteracted = true
                self.syncWindowFocusMode() // become key synchronously so this very click can focus a text field
                return event
            }
        } else if !wants, let m = hoverInteractionMonitor {
            NSEvent.removeMonitor(m)
            hoverInteractionMonitor = nil
        }
    }

    private func observeDisplayMode() {
        withObservationTracking {
            _ = store.displayMode
            _ = store.hubOpenedByHover
            _ = store.hubInteracted
            _ = store.isNotchHidden
            _ = store.isNowPlayingCardOpen
            _ = store.activeAlert?.approvalId // an approval can replace a toast without a mode change
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.syncWindowFocusMode()
                self?.observeDisplayMode()
            }
        }
    }

    /// Now Playing card: click anywhere outside the panel or press Esc to close (collapsed mode only).
    private func syncNowPlayingDismissMonitors() {
        let wantsMonitors = store.isNowPlayingCardOpen && store.displayMode == .collapsed && !store.isNotchHidden
        if wantsMonitors {
            if nowPlayingClickMonitor == nil {
                nowPlayingClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.store.isNowPlayingCardOpen else { return }
                        if !self.isPointInteractive(NSEvent.mouseLocation) { self.store.isNowPlayingCardOpen = false }
                    }
                }
            }
            if nowPlayingEscMonitor == nil {
                nowPlayingEscMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard event.keyCode == 53 else { return }
                    Task { @MainActor [weak self] in self?.store.isNowPlayingCardOpen = false }
                }
            }
        } else {
            if let m = nowPlayingClickMonitor { NSEvent.removeMonitor(m); nowPlayingClickMonitor = nil }
            if let m = nowPlayingEscMonitor { NSEvent.removeMonitor(m); nowPlayingEscMonitor = nil }
        }
    }

    private func syncWindowFocusMode() {
        defer { syncNowPlayingDismissMonitors(); syncHoverInteractionMonitor(); updateMouseTransparency() }
        if store.isNotchHidden {
            panel.allowsKeyFocus = false
            panel.orderOut(nil)
            removeOutsideClickMonitor()
            removeApprovalKeyMonitor()
            removeMouseTransparencyMonitors()
            return
        }
        installMouseTransparencyMonitors()

        switch store.displayMode {
        case .expandedHub:
            if store.hubOpenedByHover && !store.hubInteracted {
                // Opened by hover only: don't steal keyboard focus from the frontmost app until the user engages.
                panel.allowsKeyFocus = false
                panel.orderFrontRegardless()
            } else {
                panel.allowsKeyFocus = true
                panel.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
            installOutsideClickMonitor()
            removeApprovalKeyMonitor()
        case .compactAlert:
            panel.allowsKeyFocus = false
            panel.orderFrontRegardless()
            removeOutsideClickMonitor()
            if store.activeAlert?.approvalId != nil {
                installApprovalKeyMonitor()
            } else {
                removeApprovalKeyMonitor()
            }
        case .collapsed:
            panel.allowsKeyFocus = false
            panel.orderFrontRegardless()
            removeOutsideClickMonitor()
            removeApprovalKeyMonitor()
        }
    }

    private func installApprovalKeyMonitor() {
        guard approvalKeyMonitor == nil else { return }
        approvalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags == .command else { return }
            if event.keyCode == 36 { // ⌘↩ Allow
                Task { @MainActor [weak self] in
                    guard let self,
                          self.store.displayMode == .compactAlert,
                          let alert = self.store.activeAlert,
                          alert.approvalId != nil else { return }
                    VelaHaptics.decision()
                    self.store.resolveApproval(for: alert, decision: .allow)
                }
            } else if event.keyCode == 51 { // ⌘⌫ Deny
                Task { @MainActor [weak self] in
                    guard let self,
                          self.store.displayMode == .compactAlert,
                          let alert = self.store.activeAlert,
                          alert.approvalId != nil else { return }
                    VelaHaptics.decision()
                    self.store.resolveApproval(for: alert, decision: .deny)
                }
            }
        }
    }

    private func removeApprovalKeyMonitor() {
        if let monitor = approvalKeyMonitor {
            NSEvent.removeMonitor(monitor)
            approvalKeyMonitor = nil
        }
    }

    private func installOutsideClickMonitor() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.store.displayMode == .expandedHub else { return }
                let mouseLocation = NSEvent.mouseLocation
                if !self.isPointInteractive(mouseLocation) {
                    VelaHaptics.expandCollapse()
                    self.store.collapse()
                }
            }
        }
        escapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Keys typed in Settings, Lens or another Vela window are theirs.
            guard let self, event.window === self.panel else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            // Escape -> collapse hub
            if event.keyCode == 53 {
                Task { @MainActor [weak self] in
                    if self?.store.displayMode == .expandedHub { VelaHaptics.expandCollapse() }
                    self?.store.collapse()
                }
                return nil
            }

            // ⌘1...⌘9 -> jump directly to tab 1...9 (never conflicts with text editing)
            if flags == .command {
                let numberKeyMap: [UInt16: Int] = [
                    18: 0, // 1
                    19: 1, // 2
                    20: 2, // 3
                    21: 3, // 4
                    23: 4, // 5
                    22: 5, // 6
                    26: 6, // 7
                    28: 7, // 8
                    25: 8  // 9
                ]
                if let tabIndex = numberKeyMap[event.keyCode] {
                    Task { @MainActor [weak self] in
                        VelaHaptics.tabSwitch(); self?.store.selectTab(at: tabIndex)
                    }
                    return nil
                }
                // ⌘[ / ⌘] -> previous / next tab
                if event.keyCode == 33 { // [
                    Task { @MainActor [weak self] in
                        VelaHaptics.tabSwitch(); self?.store.selectPreviousTab()
                    }
                    return nil
                }
                if event.keyCode == 30 { // ]
                    Task { @MainActor [weak self] in
                        VelaHaptics.tabSwitch(); self?.store.selectNextTab()
                    }
                    return nil
                }
            }

            // ⌃Tab / ⌃⇧Tab -> next / previous tab
            if event.keyCode == 48 && flags.contains(.control) {
                let isReverse = flags.contains(.shift)
                Task { @MainActor [weak self] in
                    if isReverse {
                        VelaHaptics.tabSwitch(); self?.store.selectPreviousTab()
                    } else {
                        VelaHaptics.tabSwitch(); self?.store.selectNextTab()
                    }
                }
                return nil
            }

            // Bare ← / → arrow keys -> previous / next tab (only when NOT typing in a text field)
            let noPrimaryModifiers = flags.intersection([.command, .option, .control, .shift]).isEmpty
            if noPrimaryModifiers && (event.keyCode == 123 || event.keyCode == 124) {
                let isEditingText = (self.panel.firstResponder is NSTextView)
                if !isEditingText {
                    let goNext = (event.keyCode == 124)
                    Task { @MainActor [weak self] in
                        if goNext {
                            VelaHaptics.tabSwitch(); self?.store.selectNextTab()
                        } else {
                            VelaHaptics.tabSwitch(); self?.store.selectPreviousTab()
                        }
                    }
                    return nil
                }
            }

            return event
        }

        // Two-finger horizontal trackpad swipe inside expanded Notch switches tabs (1 swipe = 1 tab)
        swipeMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            if event.phase == .began {
                self.swipeAccumulatedX = 0
                self.swipeTriggeredInGesture = false
            } else if event.phase == .ended || event.phase == .cancelled {
                self.swipeAccumulatedX = 0
                self.swipeTriggeredInGesture = false
                return event
            }

            // Ignore momentum scroll after finger lift so 1 swipe never skips multiple tabs
            guard event.momentumPhase == [] else { return event }
            guard !self.swipeTriggeredInGesture else { return event }
            // Let horizontally-overflowing strips (open PRs, tab bar, chips) scroll instead of switching tabs
            guard !Self.isOverHorizontalScroller(event) else { return event }

            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            guard abs(dx) > abs(dy) * 1.8 else { return event }

            self.swipeAccumulatedX += dx
            if abs(self.swipeAccumulatedX) >= 34 {
                self.swipeTriggeredInGesture = true
                // Two-finger swipe right -> next tab (right); swipe left -> previous tab (left)
                let goNext = self.swipeAccumulatedX > 0
                self.swipeAccumulatedX = 0
                Task { @MainActor [weak self] in
                    if goNext {
                        VelaHaptics.tabSwitch(); self?.store.selectNextTab()
                    } else {
                        VelaHaptics.tabSwitch(); self?.store.selectPreviousTab()
                    }
                }
                return nil
            }
            return event
        }
    }

    /// True when the pointer is over a scroll view whose content is wider than its visible area.
    private static func isOverHorizontalScroller(_ event: NSEvent) -> Bool {
        guard let contentView = event.window?.contentView else { return false }
        let point = contentView.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var view = contentView.hitTest(point)
        while let current = view {
            if let scrollView = current as? NSScrollView,
               let documentWidth = scrollView.documentView?.frame.width,
               documentWidth > scrollView.contentView.bounds.width + 1 {
                return true
            }
            view = current.superview
        }
        return false
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        if let esc = escapeKeyMonitor {
            NSEvent.removeMonitor(esc)
            escapeKeyMonitor = nil
        }
        if let swipe = swipeMonitor {
            NSEvent.removeMonitor(swipe)
            swipeMonitor = nil
        }
        swipeAccumulatedX = 0
        swipeTriggeredInGesture = false
    }
}
