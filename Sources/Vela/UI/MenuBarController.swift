import AppKit
import Foundation
import VelaCore

@MainActor
public final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let store: VelaStore
    private let settings: SettingsWindowController
    private let hotKey: GlobalHotKey

    init(store: VelaStore, settings: SettingsWindowController, hotKey: GlobalHotKey) {
        self.store = store
        self.settings = settings
        self.hotKey = hotKey
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        statusItem.button?.image = Self.logo
        statusItem.button?.setAccessibilityLabel("Vela")

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    /// The Vela mark as a template image, drawn from the logo's vector path (1024 space, viewBox 205 250 614 520).
    static let logo: NSImage = {
        let image = NSImage(size: NSSize(width: 20, height: 17), flipped: true) { rect in
            let path = NSBezierPath()
            func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }
            path.move(to: point(223, 289))
            path.curve(to: point(468, 500), controlPoint1: point(330, 296), controlPoint2: point(418, 372))
            path.line(to: point(494, 560))
            path.curve(to: point(530, 560), controlPoint: point(512, 588))
            path.line(to: point(556, 500))
            path.curve(to: point(801, 289), controlPoint1: point(606, 372), controlPoint2: point(694, 296))
            path.line(to: point(566, 692))
            path.curve(to: point(458, 692), controlPoint: point(512, 778))
            path.close()
            path.move(to: point(512, 262))
            path.curve(to: point(598, 348), controlPoint: point(523, 337))
            path.curve(to: point(512, 434), controlPoint: point(523, 359))
            path.curve(to: point(426, 348), controlPoint: point(501, 359))
            path.curve(to: point(512, 262), controlPoint: point(501, 337))
            path.close()

            let scale = min(rect.width / 614, rect.height / 520)
            var fit = AffineTransform(translationByX: rect.midX, byY: rect.midY)
            fit.scale(scale)
            fit.translate(x: -512, y: -510)
            path.transform(using: fit)
            path.fill()
            return true
        }
        image.isTemplate = true
        return image
    }()

    public func menuWillOpen(_ menu: NSMenu) { hotKey.isPaused = true }
    public func menuDidClose(_ menu: NSMenu) { hotKey.isPaused = false }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let shelf = ShareShelfModel.shared

        let header = ActionItem("Vela") { [settings] in settings.show(.general) }
        header.subtitle = MenuStatusLine.text(
            doNotDisturb: store.isDoNotDisturb,
            working: store.activeWorkingCount,
            needsYou: store.sessions.values.filter { $0.status == .needsAttention }.count,
            connected: store.integrationStatuses.contains(where: \.isConnected)
        )
        let icon = NSApp.applicationIconImage.copy() as? NSImage
        icon?.size = NSSize(width: 32, height: 32)
        header.image = icon
        menu.addItem(header)
        menu.addItem(.separator())

        func add(_ title: String, _ symbol: String, key: String = "", _ modifiers: NSEvent.ModifierFlags = [], action: @escaping () -> Void) {
            let item = ActionItem(title, key: key, action)
            item.keyEquivalentModifierMask = modifiers
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }

        let isOpen = store.displayMode == .expandedHub && !store.isNotchHidden
        add(isOpen ? "Close Vela" : "Open Vela", isOpen ? "arrow.down" : "arrow.up", key: " ", [.control, .option]) { [store] in store.toggleHub() }
        if store.isDictationPluginInstalled {
            var listening = false
            if case .listening = store.dictationPhase { listening = true }
            add(listening ? "Stop dictation" : "Start dictation", "mic", key: "d", .option) { [store] in store.toggleUniversalDictation() }
        }
        if store.isLensPluginInstalled {
            add("Search with Lens", "sparkle.magnifyingglass", key: "s", .control) { [store] in store.toggleLens(autoStartVoice: false) }
        }
        menu.addItem(.separator())

        if let until = shelf.receiveUntil, until > Date() {
            add("Stop receiving (\(ShareShelfLogic.countdownText(until: until)))", "stop.circle") { shelf.stopReceiving() }
        } else {
            add("Receive with LocalDrop", "square.and.arrow.down") { shelf.startReceiving() }
        }
        add(store.isDoNotDisturb ? "Turn off Do Not Disturb" : "Turn on Do Not Disturb", store.isDoNotDisturb ? "bell" : "bell.slash") { [store] in
            store.isDoNotDisturb.toggle()
        }
        add(store.isNotchHidden ? "Show notch" : "Hide notch", store.isNotchHidden ? "eye" : "eye.slash") { [store] in
            store.toggleNotchVisibility()
        }
        menu.addItem(.separator())

        add("Settings…", "gearshape", key: ",", [.control, .option]) { [settings] in settings.show() }
        if let info = store.updateInfo, info.isUpdateAvailable {
            add("Download Vela v\(info.latestVersion)…", "arrow.down.circle") { NSWorkspace.shared.open(info.downloadURL) }
        } else {
            add("Check for updates…", "arrow.clockwise") { [store, settings] in
                settings.show(.about)
                Task { await store.checkForUpdates(silent: false) }
            }
        }
        add("Quit Vela", "xmark", key: "q", .command) { NSApp.terminate(nil) }
    }
}

/// A menu item that runs a closure.
private final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, key: String = "", _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
    }

    required init(coder: NSCoder) { fatalError("Menu items are only built in code") }

    @objc private func fire() { run() }
}
