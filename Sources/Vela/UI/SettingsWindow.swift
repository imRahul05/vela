import AppKit
import SwiftUI
import VelaCore

// MARK: - Model

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, look, agents, plugins, alerts, sharing, phone, keys, privacy, about
    var id: Self { self }

    private var info: (title: String, symbol: String, tint: Color, blurb: String) {
        switch self {
        case .general: ("General", "gearshape.fill", .gray, "How Vela opens and behaves.")
        case .look: ("Notch and look", "macbook", .blue, "Shape, size and what shows in the notch.")
        case .agents: ("Agents", "terminal.fill", .orange, "Which coding agents talk to Vela.")
        case .plugins: ("Plugins", "puzzlepiece.extension.fill", .green, "Turn on only what you use. A plugin that is off does not run.")
        case .alerts: ("Alerts and approvals", "bell.badge.fill", .red, "How Vela gets your attention.")
        case .sharing: ("Sharing", "square.and.arrow.up.fill", .cyan, "Send and receive files from the notch.")
        case .phone: ("Phone Companion", "iphone", .teal, "See your agents and get alerts on your phone.")
        case .keys: ("Shortcuts", "keyboard.fill", .secondary, "Everything you can do from the keyboard.")
        case .privacy: ("Privacy and permissions", "hand.raised.fill", .indigo, "What macOS lets Vela use. Everything stays on this Mac.")
        case .about: ("Updates and about", "info.circle.fill", .purple, "")
        }
    }
    var title: String { info.title }
    var symbol: String { info.symbol }
    var tint: Color { info.tint }
    var blurb: String { info.blurb }

    /// What the live preview shows before anything is changed; nil = no preview.
    var scene: NotchScene? {
        switch self {
        case .general: .hover
        case .look: .hub
        case .alerts: .ask
        case .sharing: .shelf
        default: nil
        }
    }
}

@MainActor
struct SettingsItem: @MainActor Identifiable {
    enum Control {
        case toggle(Binding<Bool>, default: Bool? = nil)
        /// Options are picked by index; -1 means none of them (a dragged notch size).
        case picker([String], Binding<Int>, default: Int?)
        case button(String, () -> Void)
        case keys(String)
        case status(String, ok: Bool = false)

        static func choice<V: Equatable & Sendable>(_ value: Binding<V>, default fallback: V?, _ options: [(V, String)]) -> Control {
            .picker(
                options.map(\.1),
                Binding(get: { options.firstIndex { $0.0 == value.wrappedValue } ?? -1 },
                        set: { value.wrappedValue = options[$0].0 }),
                default: options.firstIndex { $0.0 == fallback }
            )
        }
    }

    let title: String
    let subtitle: String
    let control: Control
    let scene: NotchScene?
    let enabled: Bool
    var id: String { title }

    init(_ title: String, _ subtitle: String = "", _ control: Control, scene: NotchScene? = nil, enabled: Bool = true) {
        self.title = title
        self.subtitle = subtitle
        self.control = control
        self.scene = scene
        self.enabled = enabled
    }

    /// Non-nil when the value differs from its default.
    var reset: (() -> Void)? {
        switch control {
        case let .toggle(value, fallback?) where value.wrappedValue != fallback: { value.wrappedValue = fallback }
        case let .picker(_, value, fallback?) where value.wrappedValue != fallback: { value.wrappedValue = fallback }
        default: nil
        }
    }
}

typealias SettingsGroup = (title: String, items: [SettingsItem])

@MainActor
@Observable
final class SettingsState {
    var page = SettingsPage.general
    var query = ""
    var scene: NotchScene?
    /// Bumped to re-read things that aren't observable (macOS permissions, the speaker model file).
    var revision = 0

    func open(_ page: SettingsPage) {
        self.page = page
        query = ""
        scene = nil
    }
}

// MARK: - Every setting

@MainActor
struct SettingsCatalog {
    let store: VelaStore
    let displays: DisplayManager
    let state: SettingsState
    let shortcutLabel: String
    let openPhone: (_ push: Bool) -> Void

    func groups(_ page: SettingsPage) -> [SettingsGroup] {
        let store = Bindable(store)
        let shelf = Bindable(ShareShelfModel.shared)
        switch page {
        case .general: return general(store)
        case .look: return look(store)
        case .agents: return agents()
        case .plugins: return plugins(store)
        case .alerts:
            return [
                ("", [
                    SettingsItem("Do Not Disturb", "Pauses alerts until you turn it off", .toggle(store.isDoNotDisturb, default: false), scene: .dnd),
                    SettingsItem("When an agent asks permission",
                                 self.store.approvalPromptStyle == .compact ? "Stays in the notch" : "Grows into a card with the details",
                                 .choice(store.approvalPromptStyle, default: .default, [(.compact, "Compact"), (.expanded, "Expanded")]), scene: .ask),
                    SettingsItem("Away detection", "Notices when you step away, so alerts can go to your phone", .toggle(store.awayModeEnabled, default: false))
                ]),
                ("Try it", [
                    SettingsItem("Send a test alert", "See how a finished task looks", .button("Send") { self.store.sendDemoAlert() }, scene: .done),
                    SettingsItem("Send a test approval", "See how a permission request looks", .button("Send") { self.store.sendDemoAlert(approval: true) }, scene: .ask)
                ])
            ]
        case .sharing: return sharing(shelf)
        case .phone:
            guard self.store.isPhonePluginInstalled else {
                return [("", [plugin(BuiltInPluginTemplates.phoneManifest, "Turn it on to connect your phone")])]
            }
            return [("", [
                SettingsItem("Connect your phone", "On the same Wi-Fi", .button("Show QR code…") { openPhone(false) }),
                SettingsItem("Push alerts", "With ntfy, Telegram or your own webhook", .button("Set up…") { openPhone(true) }),
                SettingsItem("Only when I am away", "Turns on Away detection", .toggle(store.onlyForwardPhoneWhenAway, default: false))
            ])]
        case .keys: return keys()
        case .privacy: return privacy()
        case .about: return about()
        }
    }

    private func general(_ store: Bindable<VelaStore>) -> [SettingsGroup] {
        let s = self.store
        let all = displays.displays
        let display: SettingsItem.Control = all.count > 1
            ? .choice(Binding(get: { displays.activeDisplay?.id }, set: { if let id = $0 { displays.selectDisplay(id) } }),
                      default: all.first(where: \.isBuiltIn)?.id,
                      all.map { ($0.id, $0.isBuiltIn ? "Built-in" : $0.name) })
            : .status(all.first?.name ?? "None")
        let hover = switch s.hoverAction {
        case .expand: "Opens Vela"
        case .peek: "Shows one line"
        case .off: "Ignores the pointer"
        }
        return [
            ("", [
                SettingsItem("Start Vela at login", "", .toggle(Binding(get: { s.isLaunchAtLoginEnabled }, set: { s.setLaunchAtLogin($0) }))),
                SettingsItem("When you hover the notch", hover,
                             .choice(store.hoverAction, default: .default, [(.expand, "Expand"), (.peek, "Peek"), (.off, "Off")]), scene: .hover),
                SettingsItem("Open or close Vela", "Works from any app", .keys(shortcutLabel)),
                SettingsItem("Show on display", "Comes back by itself when a display reconnects", display)
            ]),
            ("Feel", [
                SettingsItem("Trackpad haptics", "When it opens, when you switch tabs, and on Allow and Deny",
                             .toggle(Binding(get: { s.hapticsEnabled }, set: {
                                 s.hapticsEnabled = $0
                                 if $0 { VelaHaptics.expandCollapse() }
                             }), default: true)),
                SettingsItem("Motion", "Follows Reduce Motion in System Settings", .status("System"))
            ])
        ]
    }

    private func look(_ store: Bindable<VelaStore>) -> [SettingsGroup] {
        let s = self.store
        var groups: [SettingsGroup] = [
            ("", [
                SettingsItem("Shape", "", .choice(store.notchShapeStyle, default: .notch, NotchShapeStyle.allCases.map { ($0, $0.displayName) }), scene: .idle),
                SettingsItem("Size when open", "You can also drag the bottom right corner",
                             .choice(Binding(get: { s.activeNotchSizePreset }, set: { if let p = $0 { s.applyNotchSizePreset(p) } }),
                                     default: .standard, NotchSizePreset.allCases.map { ($0, $0.displayName) }), scene: .hub)
            ]),
            ("Show in the notch", [
                SettingsItem("Device batteries", "Your Mac, AirPods and other devices in the header", .toggle(store.showHeaderBatteries, default: true), scene: .hub),
                SettingsItem("Charging border", "A glow around the notch when you plug in", .toggle(store.chargingBorderEnabled, default: true), scene: .charge),
                SettingsItem("Active browser tab", "Shows the tab you are on. macOS will ask for permission", .toggle(store.activeTabPeekEnabled, default: false), scene: .tab)
            ])
        ]
        guard s.isNowPlayingPluginInstalled else { return groups }
        var music = [SettingsItem("Position", "", .choice(store.nowPlayingStyle, default: .inNotch, [(.inNotch, "In notch"), (.bubble, "Separate bubble")]), scene: .music)]
        if s.nowPlayingStyle == .inNotch {
            music.append(SettingsItem("Layout", "", .choice(store.nowPlayingWingLayout, default: .artAndBars,
                                                             [(.artAndBars, "Art + bars"), (.leftOnly, "Left only"), (.rightOnly, "Right only")]), scene: .music))
        }
        music.append(SettingsItem("Playing indicator", "", .choice(store.nowPlayingIndicator, default: .stillBars,
                                                                    [(.stillBars, "Still bars"), (.movingBars, "Moving bars"), (.glyph, "Music icon")]), scene: .music))
        groups.append(("Music", music))
        return groups
    }

    private func agents() -> [SettingsGroup] {
        let agents = store.integrationStatuses.map { agent in
            SettingsItem(agent.displayName,
                         agent.isConnected ? "Connected" : agent.isInstalled ? "Installed, not connected" : "Not installed yet",
                         .toggle(Binding(get: { agent.isConnected }, set: { on in Task { await store.setIntegrationConnected(on, id: agent.id) } })),
                         enabled: agent.isInstalled || agent.isConnected)
        }
        return [
            ("", agents),
            ("Your own agents", [
                SettingsItem("Custom adapters", "Add a file here to connect any other agent",
                             .button("Open folder…") { Task { open(folder: await store.registry.adaptersFolderURL) } }),
                SettingsItem("Reload adapters", "After you add or edit one", .button("Reload") { Task { await store.registry.reloadUserAdapters() } })
            ])
        ]
    }

    private func plugins(_ bound: Bindable<VelaStore>) -> [SettingsGroup] {
        let visible = BuiltInPluginTemplates.visibleTemplates(showExperimental: store.showExperimentalPlugins,
                                                              installedIds: Set(store.installedPlugins.map(\.id)))
        var groups: [SettingsGroup] = PluginCategory.grouped(visible).map { group in
            (group.category.displayName, group.templates.map { plugin($0, $0.summary) })
        }
        var options: [SettingsItem] = []
        if store.isDictationPluginInstalled {
            options.append(SettingsItem("Tidy up dictation with Apple Intelligence", "Runs on this Mac",
                                        .toggle(bound.dictationAIPolishEnabled, default: false), enabled: store.aiAvailable))
        }
        if store.isDiarizationPluginInstalled {
            let progress = store.speakerModelProgress
            options.append(SettingsItem(
                "Better speaker separation",
                progress.map { "Downloading speaker model… \(Int($0 * 100))%" }
                    ?? store.speakerModelError
                    ?? "Downloads about \(SpeakerNeuralModelCatalog.approximateMegabytes) MB, then runs on this Mac",
                .toggle(Binding(get: { store.isBetterSpeakerSeparationOn }, set: { _ in
                    Task {
                        await store.toggleBetterSpeakerSeparation()
                        state.revision += 1
                    }
                })),
                enabled: progress == nil))
        }
        options.append(SettingsItem("Show experimental plugins", "Beta plugins may change or break", .toggle(bound.showExperimentalPlugins, default: false)))
        options.append(SettingsItem("Plugins folder", "", .button("Open folder…") { Task { open(folder: await store.pluginManager.directoryURL) } }))
        groups.append(("Options", options))
        return groups
    }

    private func plugin(_ template: VelaPluginManifest, _ subtitle: String) -> SettingsItem {
        SettingsItem(template.isExperimental ? "\(template.name) (Beta)" : template.name, subtitle,
                     .toggle(Binding(get: { store.isPluginInstalled(template.id) }, set: { on in
            Task {
                guard on else { return await store.removePlugin(id: template.id) }
                await store.installPlugin(template)
                if template.id == BuiltInPluginTemplates.diarizationPluginId, !store.isMeetingsPluginInstalled {
                    await store.installPlugin(BuiltInPluginTemplates.meetingsManifest)
                }
            }
        })))
    }

    private func sharing(_ shelf: Bindable<ShareShelfModel>) -> [SettingsGroup] {
        let model = ShareShelfModel.shared
        let receiving = model.receiveUntil.flatMap { $0 > Date() ? $0 : nil }
        return [("", [
            SettingsItem("Share Shelf", "Drag a file to the notch to share it", .toggle(shelf.shelfEnabled, default: true), scene: .shelf),
            SettingsItem("Receive with LocalDrop",
                         receiving.map { "Ready, \(ShareShelfLogic.countdownText(until: $0))" } ?? "Other devices can send to this Mac for 10 minutes",
                         .button(receiving == nil ? "Receive" : "Stop") { model.isReceiving ? model.stopReceiving() : model.startReceiving() }),
            SettingsItem("Always ready to receive", "Uses more memory", .toggle(shelf.alwaysReady, default: false)),
            SettingsItem("Your browser", model.isLinked ? "Linked with your browser" : "Shows Vela and your browser as one device",
                         .button(model.isLinked ? "Unlink…" : "Link…") {
                             // The code and the Approve question show in the notch, so it has to be visible.
                             if store.isNotchHidden { store.showNotch() }
                             model.isLinked ? model.askUnlink() : model.linkBrowser()
                         })
        ])]
    }

    private func keys() -> [SettingsGroup] {
        var global = [
            SettingsItem("Open or close Vela", "", .keys(shortcutLabel)),
            SettingsItem("Open Settings", "", .keys("⌃⌥,"))
        ]
        if store.isDictationPluginInstalled {
            global.append(SettingsItem("Start or stop dictation", "", .keys("⌥D")))
        }
        if store.isLensPluginInstalled {
            global.append(SettingsItem("Search with Lens", "", .keys("⌃S")))
            global.append(SettingsItem("Search with your voice", "", .keys("⌃⇧S")))
        }
        return [
            ("From any app", global),
            ("While Vela is open", [
                SettingsItem("Switch tabs", "Or ⌘[ ⌘], ⌃Tab, or swipe with two fingers", .keys("← →")),
                SettingsItem("Jump to a tab", "", .keys("⌘1 to ⌘7")),
                SettingsItem("Allow or deny a request", "", .keys("⌘↩  ⌘⌫")),
                SettingsItem("Close", "", .keys("Esc"))
            ])
        ]
    }

    private func privacy() -> [SettingsGroup] {
        func permission(_ kind: MeetingPermissionKind, _ subtitle: String) -> SettingsItem {
            let current = store.meetingPermissions.state(kind)
            let stale = kind == .systemAudio && current == .denied
            return SettingsItem(kind.title, stale ? "Blocked. An older Vela build may still hold this permission" : subtitle,
                                current.isGranted ? .status("Allowed", ok: true) : .button(stale ? "Reset and ask again" : "Allow…") {
                Task { stale ? await store.resetSystemAudioPermission() : await store.requestMeetingPermission(kind) }
            })
        }
        func pane(_ title: String, _ subtitle: String, _ button: String, _ url: String) -> SettingsItem {
            SettingsItem(title, subtitle, .button(button) { open("x-apple.systempreferences:\(url)") })
        }
        return [
            ("", [
                permission(.microphone, "Dictation and meetings"),
                permission(.speech, "Turns speech into text"),
                SettingsItem("Accessibility", "Pastes dictated text for you",
                             UniversalDictationService.hasAccessibilityPermission
                                ? .status("Allowed", ok: true)
                                : .button("Allow…") { store.requestDictationAccessibility() }),
                permission(.systemAudio, "Hears the other people in a meeting"),
                permission(.calendar, "Names your meeting notes"),
                pane("Browser automation", "Only for the active browser tab", "Open Settings…", "com.apple.preference.security?Privacy_Automation"),
                pane("Full Disk Access", "Lets the cleaner scan protected folders", "Open Settings…", "com.apple.preference.security?Privacy_AllFiles")
            ]),
            ("", [
                store.aiAvailable
                    ? SettingsItem("Apple Intelligence", "Summaries and tidy up, on this Mac", .status("Available", ok: true))
                    : pane("Apple Intelligence", "Turn it on for summaries on this Mac", "Open Settings…", "com.apple.Siri-Settings.extension")
            ])
        ]
    }

    private func about() -> [SettingsGroup] {
        let update = store.updateInfo.flatMap { $0.isUpdateAvailable ? $0 : nil }
        let repo = "https://github.com/imRahul05/vela"
        return [
            ("", [
                SettingsItem("Software update", store.updateStatusMessage ?? "Vela also checks by itself",
                             .button(update.map { "Download v\($0.latestVersion)" } ?? (store.isCheckingUpdates ? "Checking…" : "Check now")) {
                                 if let update {
                                     NSWorkspace.shared.open(update.downloadURL)
                                 } else {
                                     Task { await store.checkForUpdates(silent: false) }
                                 }
                             }),
                SettingsItem("What is new", "", .button("Release notes…") { open(update?.releaseURL.absoluteString ?? "\(repo)/releases") })
            ]),
            ("", [
                SettingsItem("Quick start guide", "A three-step tour", .button("Start") { store.startOnboardingTour() }),
                SettingsItem("Source code", "Vela is source-available", .button("Open GitHub…") { open(repo) })
            ])
        ]
    }

    private func open(_ url: String) {
        if let url = URL(string: url) { NSWorkspace.shared.open(url) }
    }

    private func open(folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }
}

// MARK: - Views

private extension Binding where Value: Sendable {
    @MainActor func onSet(_ action: @escaping @MainActor () -> Void) -> Binding {
        Binding(get: { wrappedValue }, set: { wrappedValue = $0; action() })
    }
}

private struct SettingsRow: View {
    let item: SettingsItem
    let changed: @MainActor () -> Void

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                if let reset = item.reset {
                    Button("Reset \(item.title)", systemImage: "arrow.uturn.backward") { reset(); changed() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Back to default")
                }
                control.disabled(!item.enabled)
            }
        } label: {
            Text(item.title)
            if !item.subtitle.isEmpty { Text(item.subtitle) }
        }
    }

    @ViewBuilder private var control: some View {
        switch item.control {
        case let .toggle(value, _):
            Toggle(item.title, isOn: value.onSet(changed)).toggleStyle(.switch).labelsHidden()
        case let .picker(options, value, _):
            Picker(item.title, selection: value.onSet(changed)) {
                ForEach(options.indices, id: \.self) { Text(options[$0]).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        case let .button(title, action):
            Button(title) { action(); changed() }
        case let .keys(keys):
            Text(keys).font(.body.monospaced()).roundedFill(Color.primary.opacity(0.1), radius: 7, h: 9, v: 3)
        case let .status(text, ok):
            Text(text).foregroundStyle(ok ? Color.green : Color.secondary)
        }
    }
}

struct SettingsView: View {
    @Bindable var state: SettingsState
    let catalog: SettingsCatalog

    private var searching: Bool { !state.query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationSplitView {
            List(SettingsPage.allCases, selection: Binding(
                get: { searching ? nil : state.page },
                set: { if let page = $0 { state.open(page) } }
            )) { page in
                Label {
                    Text(page.title)
                } icon: {
                    Image(systemName: page.symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(page.tint.gradient, in: .rect(cornerRadius: 6))
                }
            }
            .navigationSplitViewColumnWidth(min: 225, ideal: 230, max: 280)
            .frame(minWidth: 225)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
        }
        .searchable(text: $state.query, placement: .sidebar, prompt: "Search")
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private var detail: some View {
        _ = state.revision
        let page = state.page
        let groups = searching ? results : catalog.groups(page)
        let blurb = searching ? "Change a setting right here."
            : page == .about ? "Vela \(catalog.store.lifecycleService.currentAppVersion)" : page.blurb
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(searching ? "Results" : page.title).font(.title.bold())
                Text(blurb).foregroundStyle(.secondary)
                if !searching, let scene = page.scene {
                    NotchPreview(store: catalog.store, scene: state.scene ?? scene).padding(.top, 9)
                }
            }
            .padding(.horizontal, 20)
            if searching && groups.isEmpty {
                ContentUnavailableView.search(text: state.query)
            } else {
                Form {
                    ForEach(groups.indices, id: \.self) { index in
                        let title = groups[index].title
                        Section {
                            ForEach(groups[index].items) { item in
                                SettingsRow(item: item) { if let scene = item.scene { state.scene = scene } }
                            }
                        } header: {
                            if !title.isEmpty { Text(title) }
                        }
                    }
                }
                .formStyle(.grouped)
                .id(searching ? nil : page)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Search is the same items filtered, each labelled with the page it lives on.
    private var results: [SettingsGroup] {
        let query = state.query.trimmingCharacters(in: .whitespaces)
        return SettingsPage.allCases.compactMap { page in
            let hits = catalog.groups(page).flatMap(\.items).filter { item in
                var words = [page.title, item.title, item.subtitle]
                if case let .picker(options, _, _) = item.control { words += options }
                return words.joined(separator: " ").localizedStandardContains(query)
            }
            return hits.isEmpty ? nil : (page.title, hits)
        }
    }

    private func refresh() {
        catalog.store.meetingPermissions.refresh()
        state.revision += 1
        Task { await catalog.store.refreshIntegrations() }
    }
}

// MARK: - Window

private final class SettingsWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { close() }
}

/// Built when asked for and released on close, so a closed Settings window costs nothing.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let store: VelaStore
    private let catalog: SettingsCatalog
    private let state = SettingsState()
    private var window: NSWindow?
    private var tourOnClose = false

    init(store: VelaStore, displayManager: DisplayManager, shortcutLabel: String, openPhone: @escaping (_ push: Bool) -> Void) {
        self.store = store
        self.catalog = SettingsCatalog(store: store, displays: displayManager, state: state, shortcutLabel: shortcutLabel, openPhone: openPhone)
    }

    /// `firstRun` starts the quick start tour once the window is closed.
    func show(_ page: SettingsPage? = nil, firstRun: Bool = false) {
        if let page { state.open(page) }
        if firstRun { tourOnClose = true }
        let window = window ?? makeWindow()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let host = NSHostingController(rootView: SettingsView(state: state, catalog: catalog))
        host.sceneBridgingOptions = [.toolbars]
        host.sizingOptions = []
        let window = SettingsWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.title = "Vela Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentMinSize = NSSize(width: 820, height: 540)
        window.setContentSize(NSSize(width: 900, height: 640))
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
        if tourOnClose, !store.hasCompletedOnboardingTour { store.startOnboardingTour() }
        tourOnClose = false
    }
}
