import AppKit
import SwiftUI
import VelaCore

/// Borderless, non-activating floating panel that only accepts key focus when the user opens the expanded hub.
final class NotchPanel: NSPanel {
    var allowsKeyFocus: Bool = false

    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }
}

/// Manages the floating notch panel's exact visible bounds, display targeting, and outside-click dismissal.
/// Dynamically matches the panel frame to the exact visible notch dimensions so zero transparent pixels
/// ever swallow clicks or block copying in apps underneath.
@MainActor
public final class NotchWindowController {
    private let store: VelaStore
    private let displayManager: DisplayManager
    private let panel: NotchPanel
    private var hostingView: NSHostingView<NotchRootView>
    private var outsideClickMonitor: Any?
    private var escapeKeyMonitor: Any?
    private var approvalKeyMonitor: Any?
    private var swipeMonitor: Any?
    private var swipeAccumulatedX: CGFloat = 0
    private var swipeTriggeredInGesture: Bool = false

    private var currentSize: CGSize = CGSize(width: 268, height: 34)

    public init(
        store: VelaStore,
        displayManager: DisplayManager,
        shortcutLabel: String,
        onOpenDetailedCleaner: @escaping () -> Void
    ) {
        self.store = store
        self.displayManager = displayManager

        var sizeUpdater: ((CGSize) -> Void)?
        let rootView = NotchRootView(
            store: store,
            displayManager: displayManager,
            shortcutLabel: shortcutLabel,
            onOpenDetailedCleaner: onOpenDetailedCleaner,
            onPreferredSizeChange: { newSize in
                sizeUpdater?(newSize)
            }
        )
        self.hostingView = NSHostingView(rootView: rootView)
        self.hostingView.sizingOptions = []
        self.hostingView.autoresizingMask = [.width, .height]
        self.hostingView.wantsLayer = true
        self.hostingView.layer?.backgroundColor = NSColor.clear.cgColor

        let initialRect = NSRect(x: 0, y: 0, width: currentSize.width, height: currentSize.height)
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
        panel.ignoresMouseEvents = false
        panel.contentView = hostingView

        self.panel = panel

        sizeUpdater = { [weak self] newSize in
            self?.updatePanelSize(newSize)
        }

        displayManager.onDisplayChanged = { [weak self] in
            self?.repositionOnActiveDisplay()
        }

        repositionOnActiveDisplay()
        observeDisplayMode()
    }

    public func show() {
        repositionOnActiveDisplay()
        panel.orderFrontRegardless()
    }

    public func updatePanelSize(_ size: CGSize) {
        let clamped = CGSize(width: max(180, ceil(size.width)), height: max(28, ceil(size.height)))
        guard abs(clamped.width - currentSize.width) > 0.5 || abs(clamped.height - currentSize.height) > 0.5 else {
            return
        }
        currentSize = clamped
        repositionOnActiveDisplay()
    }

    public func repositionOnActiveDisplay() {
        guard let screen = displayManager.activeScreen else { return }
        let screenFrame = screen.frame
        let originX = round(screenFrame.midX - currentSize.width / 2)
        let originY = screenFrame.maxY - currentSize.height
        panel.setFrame(
            NSRect(x: originX, y: originY, width: currentSize.width, height: currentSize.height),
            display: true
        )
        hostingView.frame = NSRect(origin: .zero, size: currentSize)
    }

    private func observeDisplayMode() {
        withObservationTracking {
            _ = store.displayMode
            _ = store.isNotchHidden
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.syncWindowFocusMode()
                self?.observeDisplayMode()
            }
        }
    }

    private func syncWindowFocusMode() {
        if store.isNotchHidden {
            panel.allowsKeyFocus = false
            panel.orderOut(nil)
            removeOutsideClickMonitor()
            removeApprovalKeyMonitor()
            return
        }

        switch store.displayMode {
        case .expandedHub:
            panel.allowsKeyFocus = true
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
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
                    self.store.resolveApproval(for: alert, decision: .allow)
                }
            } else if event.keyCode == 51 { // ⌘⌫ Deny
                Task { @MainActor [weak self] in
                    guard let self,
                          self.store.displayMode == .compactAlert,
                          let alert = self.store.activeAlert,
                          alert.approvalId != nil else { return }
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
                if !self.panel.frame.contains(mouseLocation) {
                    self.store.collapse()
                }
            }
        }
        escapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            // Escape -> collapse hub
            if event.keyCode == 53 {
                Task { @MainActor [weak self] in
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
                        self?.store.selectTab(at: tabIndex)
                    }
                    return nil
                }
                // ⌘[ / ⌘] -> previous / next tab
                if event.keyCode == 33 { // [
                    Task { @MainActor [weak self] in
                        self?.store.selectPreviousTab()
                    }
                    return nil
                }
                if event.keyCode == 30 { // ]
                    Task { @MainActor [weak self] in
                        self?.store.selectNextTab()
                    }
                    return nil
                }
            }

            // ⌃Tab / ⌃⇧Tab -> next / previous tab
            if event.keyCode == 48 && flags.contains(.control) {
                let isReverse = flags.contains(.shift)
                Task { @MainActor [weak self] in
                    if isReverse {
                        self?.store.selectPreviousTab()
                    } else {
                        self?.store.selectNextTab()
                    }
                }
                return nil
            }

            // Bare ← / → arrow keys -> previous / next tab (only when NOT typing in a text field)
            let noPrimaryModifiers = flags.intersection([.command, .option, .control, .shift]).isEmpty
            if noPrimaryModifiers && (event.keyCode == 123 || event.keyCode == 124) {
                let isEditingText = (self?.panel.firstResponder is NSTextView)
                if !isEditingText {
                    let goNext = (event.keyCode == 124)
                    Task { @MainActor [weak self] in
                        if goNext {
                            self?.store.selectNextTab()
                        } else {
                            self?.store.selectPreviousTab()
                        }
                    }
                    return nil
                }
            }

            return event
        }

        // Two-finger horizontal trackpad swipe inside expanded Notch switches tabs (1 swipe = 1 tab)
        swipeMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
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
                        self?.store.selectNextTab()
                    } else {
                        self?.store.selectPreviousTab()
                    }
                }
                return nil
            }
            return event
        }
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
