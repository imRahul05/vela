import AppKit
import SwiftUI
import VelaCore

/// The menu bar icon and the panel it opens. Not an NSMenu: macOS hides its item images and its glass cannot be darkened.
@MainActor
public final class MenuBarController: NSObject, NSWindowDelegate {
    private let statusItem: NSStatusItem
    private let store: VelaStore
    private let settings: SettingsWindowController
    private let hotKey: GlobalHotKey
    private let selection = MenuSelection()
    /// Both exist only while the panel is open.
    private var panel: NSPanel?
    private var monitors: [Any] = []

    init(store: VelaStore, settings: SettingsWindowController, hotKey: GlobalHotKey) {
        self.store = store
        self.settings = settings
        self.hotKey = hotKey
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        statusItem.button?.image = Self.logo
        statusItem.button?.setAccessibilityLabel("Vela")
        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggle)
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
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

    // MARK: - Open and close

    @objc private func toggle() {
        panel == nil ? open() : close()
    }

    private func open() {
        guard let button = statusItem.button, let anchor = button.window?.frame,
              let screen = button.window?.screen ?? NSScreen.main else { return }
        selection.index = nil
        let host = FirstClickHostingView(rootView: menuView())
        let size = host.fittingSize
        let panel = MenuPanel(
            contentRect: NSRect(origin: MenuLayout.origin(anchor: anchor, size: size, screen: screen.visibleFrame), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        panel.delegate = self
        self.panel = panel

        // The panel shows these keys itself; they must not also fire globally. `close` is the only way out.
        hotKey.isPaused = true
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self] in self?.statusItem.button?.highlight(self?.panel != nil) }

        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitors = [
            NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
                self?.handle(event) ?? event
            },
            NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
                // The menu bar may be drawn by another process, so a press on our icon can arrive here too.
                if self?.isOnIcon == false { self?.close() }
            }
        ].compactMap { $0 }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(close), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        workspace.addObserver(self, selector: #selector(close), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    @objc private func close() {
        guard let panel else { return }
        self.panel = nil
        hotKey.isPaused = false
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        panel.delegate = nil
        panel.contentView = nil
        panel.close()
        statusItem.button?.highlight(false)
    }

    public func windowDidResignKey(_ notification: Notification) {
        // A press on our own icon is left to `toggle`, or the panel would close and reopen.
        if NSEvent.pressedMouseButtons != 0, isOnIcon { return }
        close()
    }

    private var isOnIcon: Bool { statusItem.button?.window?.frame.contains(NSEvent.mouseLocation) == true }

    /// While open the panel takes every key, as a menu does.
    private func handle(_ event: NSEvent) -> NSEvent? {
        guard event.type == .keyDown else {
            if event.window !== panel, event.window !== statusItem.button?.window { close() }
            return event
        }
        let entries = entries()
        switch event.keyCode {
        case 53: close() // Esc
        case 125: selection.index = MenuLayout.step(selection.index, by: 1, count: entries.count) // Down
        case 126: selection.index = MenuLayout.step(selection.index, by: -1, count: entries.count) // Up
        case 36, 76: // Return, Enter
            if let index = selection.index, entries.indices.contains(index) { run(entries[index]) }
        default:
            let flags = event.modifierFlags
            let pressed = MenuLayout.shortcut(event.charactersIgnoringModifiers ?? "",
                                              control: flags.contains(.control), option: flags.contains(.option),
                                              shift: flags.contains(.shift), command: flags.contains(.command))
            if let entry = entries.first(where: { $0.keys == pressed }) { run(entry) }
        }
        return nil
    }

    private func run(_ entry: MenuEntry) {
        close()
        entry.action()
    }

    // MARK: - Content

    private func menuView() -> MenuView {
        MenuView(
            selection: selection,
            status: { [weak self] in self?.statusLine() ?? "" },
            entries: { [weak self] in self?.entries() ?? [] },
            run: { [weak self] in self?.run($0) }
        )
    }

    private func statusLine() -> String {
        MenuStatusLine.text(
            doNotDisturb: store.isDoNotDisturb,
            working: store.activeWorkingCount,
            needsYou: store.sessions.values.filter { $0.status == .needsAttention }.count,
            connected: store.integrationStatuses.contains(where: \.isConnected)
        )
    }

    private func entries() -> [MenuEntry] {
        let shelf = ShareShelfModel.shared
        let isOpen = store.displayMode == .expandedHub && !store.isNotchHidden
        var entries = [MenuEntry(isOpen ? "Close Vela" : "Open Vela", isOpen ? "arrow.down" : "arrow.up", keys: "⌃⌥Space") { [store] in store.toggleHub() }]
        if store.isDictationPluginInstalled {
            var listening = false
            if case .listening = store.dictationPhase { listening = true }
            entries.append(MenuEntry(listening ? "Stop dictation" : "Start dictation", "mic", keys: "⌥D") { [store] in store.toggleUniversalDictation() })
        }
        if store.isLensPluginInstalled {
            entries.append(MenuEntry("Search with Lens", "sparkle.magnifyingglass", keys: "⌃S") { [store] in store.toggleLens(autoStartVoice: false) })
        }

        if let until = shelf.receiveUntil, until > Date() {
            entries.append(MenuEntry("Stop receiving", "stop.circle", note: ShareShelfLogic.countdownText(until: until), separated: true) { shelf.stopReceiving() })
        } else {
            entries.append(MenuEntry("Receive with LocalDrop", "arrow.down.to.line", note: "10 min", separated: true) { shelf.startReceiving() })
        }
        entries.append(MenuEntry(store.isDoNotDisturb ? "Turn off Do Not Disturb" : "Turn on Do Not Disturb",
                                 store.isDoNotDisturb ? "bell" : "bell.slash") { [store] in store.isDoNotDisturb.toggle() })
        entries.append(MenuEntry(store.isNotchHidden ? "Show notch" : "Hide notch",
                                 store.isNotchHidden ? "eye" : "eye.slash") { [store] in store.toggleNotchVisibility() })

        entries.append(MenuEntry("Settings…", "slider.horizontal.3", keys: "⌃⌥,", separated: true) { [settings] in settings.show() })
        if let info = store.updateInfo, info.isUpdateAvailable {
            entries.append(MenuEntry("Download Vela v\(info.latestVersion)…", "arrow.down.to.line") { NSWorkspace.shared.open(info.downloadURL) })
        } else {
            entries.append(MenuEntry("Check for updates…", "arrow.down.to.line") { [store, settings] in
                settings.show(.about)
                Task { await store.checkForUpdates(silent: false) }
            })
        }
        entries.append(MenuEntry("Quit Vela", "xmark", keys: "⌘Q") { NSApp.terminate(nil) })
        return entries
    }
}

private struct MenuEntry {
    let title: String
    let symbol: String
    /// Both the shortcut shown and the one matched while the panel is open.
    let keys: String
    let note: String
    let separated: Bool
    let action: @MainActor () -> Void

    init(_ title: String, _ symbol: String, keys: String = "", note: String = "", separated: Bool = false, action: @escaping @MainActor () -> Void) {
        self.title = title
        self.symbol = symbol
        self.keys = keys
        self.note = note
        self.separated = separated
        self.action = action
    }
}

@MainActor
@Observable
private final class MenuSelection {
    var index: Int?
}

private struct MenuView: View {
    let selection: MenuSelection
    let status: () -> String
    let entries: () -> [MenuEntry]
    let run: (MenuEntry) -> Void

    var body: some View {
        // Ticks only while the panel exists, for the receive countdown.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 30, height: 30).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Vela").fontWeight(.semibold)
                        Text(status()).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                separator
                ForEach(Array(entries().enumerated()), id: \.offset) { index, entry in
                    if entry.separated { separator }
                    row(entry, index)
                }
            }
        }
        .padding(6)
        .frame(width: 290)
        .font(.system(size: 13))
        .foregroundStyle(PanelStyle.text, PanelStyle.secondary)
        .background(PanelBackground(radius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(
                LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.16)], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.12)),
                lineWidth: 0.5)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var separator: some View {
        PanelStyle.raised.frame(height: 0.5).padding(.horizontal, 10).padding(.vertical, 5)
    }

    private func row(_ entry: MenuEntry, _ index: Int) -> some View {
        let selected = selection.index == index
        return Button { run(entry) } label: {
            HStack(spacing: 8) {
                Image(systemName: entry.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 18)
                    .opacity(selected ? 1 : 0.75)
                    .accessibilityHidden(true)
                Text(entry.title)
                Spacer()
                Text(entry.keys + entry.note)
                    .font(.system(size: 12))
                    .foregroundStyle(selected ? .white : PanelStyle.secondary)
            }
            .foregroundStyle(selected ? .white : PanelStyle.text)
            .padding(.horizontal, 10)
            .frame(height: 29)
            .background(selected ? PanelStyle.accent : .clear, in: .rect(cornerRadius: 9, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { selection.index = index } else if selection.index == index { selection.index = nil }
        }
    }
}

private final class MenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
