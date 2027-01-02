import AppKit
import SwiftUI
import VelaCore

// MARK: - Model

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, look, agents, plugins, alerts, sharing, phone, keys, privacy, about
    var id: Self { self }

    private var info: (title: String, art: IconTile.Art, blurb: String) {
        switch self {
        case .general: ("General", .init("slider.horizontal.3", "#A0A0A8", "#6B6B72"), "How Vela opens and behaves.")
        case .look: ("Notch and look", .init("display", "#6AB0FF", "#1F6AF0"), "Shape, size and what shows in the notch.")
        case .agents: ("Agents", .init("terminal", "#F4A27E", "#D4643C"), "Which coding agents talk to Vela.")
        case .plugins: ("Plugins", .init("plus", "#5BE08A", "#1FA257"), "Turn on only what you use. A plugin that is off does not run.")
        case .alerts: ("Alerts and approvals", .init("bell", "#FF7A7A", "#E0303A"), "How Vela gets your attention.")
        case .sharing: ("Sharing", .init("square.and.arrow.up", "#5CC8F2", "#1F86C4"), "Send and receive files from the notch.")
        case .phone: ("Phone Companion", .init("iphone", "#5FE3B0", "#119A6E"), "See your agents and get alerts on your phone.")
        case .keys: ("Shortcuts", .init("keyboard", "#9AA3B2", "#5A6272"), "Everything you can do from the keyboard.")
        case .privacy: ("Privacy and permissions", .init("shield", "#6AB0FF", "#2F4FF0"), "What macOS lets Vela use on this Mac.")
        case .about: ("Updates and about", .init("info.circle", "#B39BFF", "#7348EC"), "")
        }
    }
    var title: String { info.title }
    var art: IconTile.Art { info.art }
    var blurb: String { info.blurb }

    /// What the live preview shows before anything is changed; nil = no preview.
    var scene: NotchScene? {
        switch self {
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
        /// The same choice as `picker`, drawn as a picture of each notch shape.
        case shapes([String], Binding<Int>, default: Int?)
        /// `prominent` marks the main thing to do on the page.
        case button(String, prominent: Bool = false, () -> Void)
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
    var art: IconTile.Art?
    var badge: (text: String, color: Color)?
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
        case let .shapes(_, value, fallback?) where value.wrappedValue != fallback: { value.wrappedValue = fallback }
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
    var showingTrackpadGestures = false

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
    let trackpadService: TrackpadControlService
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
                    SettingsItem("Do Not Disturb", "Pauses alerts until you turn it off or quit Vela", .toggle(store.isDoNotDisturb, default: false), scene: .dnd),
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
                             .choice(store.hoverAction, default: .default, [(.expand, "Expand"), (.peek, "Peek"), (.off, "Off")])),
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
        let shapes = SettingsItem.Control.choice(store.notchShapeStyle, default: .notch,
                                                 [(.notch, "Notch"), (.square, "Square"), (.pill, "Floating pill")])
        guard case let .picker(names, shape, fallback) = shapes else { return [] }
        var groups: [SettingsGroup] = [
            ("Shape", [
                SettingsItem("Shape", "", .shapes(names, shape, default: fallback), scene: .idle),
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
            var item = SettingsItem(agent.displayName,
                                    agent.isConnected ? "Sends its alerts to the notch" : agent.isInstalled ? "Installed, not connected" : "Not installed yet",
                                    .toggle(Binding(get: { agent.isConnected }, set: { on in Task { await store.setIntegrationConnected(on, id: agent.id) } })),
                                    enabled: agent.isInstalled || agent.isConnected)
            item.art = .init(glyph: Text(agent.displayName.prefix(1)), agent.accentHex, agent.accentHex)
            if agent.isConnected { item.badge = ("Connected", PanelStyle.ok) }
            return item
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
        var groups: [SettingsGroup] = [("", [
            SettingsItem("Show experimental plugins", "Beta plugins may change or break", .toggle(bound.showExperimentalPlugins, default: false))
        ])]
        groups += PluginCategory.grouped(visible).map { group in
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
        if store.isTrackpadPluginInstalled {
            let tp = Bindable(trackpadService)
            options.append(SettingsItem(
                "Trackpad hold key",
                "Hold this key to turn your trackpad into sliders, buttons and drawn shapes",
                .choice(tp.triggerKey, default: .rightOption, TrackpadControlLogic.TriggerKey.allCases.map { ($0, $0.displayName) })
            ))
            options.append(SettingsItem(
                "Show Trackpad HUD",
                "Displays live edge sliders, media tiles and drawn strokes while the key is held",
                .toggle(tp.hudEnabled, default: true)
            ))
            let enabledCount = trackpadService.gestureBindings.filter(\.isEnabled).count
            options.append(SettingsItem(
                "Trackpad gestures",
                "\(enabledCount) active · Rebind defaults or draw custom shapes for apps, URLs & shortcuts",
                .button("Manage…") {
                    state.showingTrackpadGestures = true
                }
            ))
            trackpadService.refreshAccessibility()
            if trackpadService.accessibilityGranted {
                if !trackpadService.isRunning { trackpadService.start() }
                options.append(SettingsItem(
                    "Trackpad Accessibility",
                    "Hold \(trackpadService.triggerKey.displayName) anywhere to use your trackpad",
                    .status("Allowed", ok: true)
                ))
            } else {
                options.append(SettingsItem(
                    "Trackpad Accessibility",
                    "Enable Vela in Privacy & Security → Device Control and Data Access (Accessibility)",
                    .button("Grant…", prominent: true) {
                        trackpadService.requestAccessibilityPermission()
                        state.revision += 1
                    }
                ))
                options.append(SettingsItem(
                    "Already ticked in System Settings?",
                    "Clears any stale permission from an older Vela build and opens Settings again",
                    .button("Reset & ask again") {
                        trackpadService.resetAndRequestAccessibility()
                        state.revision += 1
                    }
                ))
            }
        }
        options.append(SettingsItem("Plugins folder", "", .button("Open folder…") { Task { open(folder: await store.pluginManager.directoryURL) } }))
        groups.append(("Options", options))
        return groups
    }

    private func plugin(_ template: VelaPluginManifest, _ subtitle: String) -> SettingsItem {
        var item = SettingsItem(template.name, subtitle,
                                .toggle(Binding(get: { store.isPluginInstalled(template.id) }, set: { on in
            Task {
                guard on else { return await store.removePlugin(id: template.id) }
                await store.installPlugin(template)
                if template.id == BuiltInPluginTemplates.diarizationPluginId, !store.isMeetingsPluginInstalled {
                    await store.installPlugin(BuiltInPluginTemplates.meetingsManifest)
                }
            }
        })))
        item.art = .init(template.sfSymbol, "#8E8E96", "#55555C")
        if template.isExperimental { item.badge = ("Beta", .yellow) }
        return item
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
                                current.isGranted ? .status("Allowed", ok: true) : .button(stale ? "Reset and ask again" : "Allow…", prominent: true) {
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
                SettingsItem("Accessibility", "Pastes dictated text & powers Trackpad Control (Device Control and Data Access)",
                             UniversalDictationService.hasAccessibilityPermission
                                ? .status("Allowed", ok: true)
                                : .button("Allow…", prominent: true) {
                                    store.requestDictationAccessibility()
                                    open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                                }),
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
                             .button(update.map { "Download v\($0.latestVersion)" } ?? (store.isCheckingUpdates ? "Checking…" : "Check now"),
                                     prominent: update != nil) {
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
        if case let .shapes(names, value, _) = item.control {
            shapes(names, value.onSet(changed))
        } else {
            HStack(spacing: 10) {
                if let art = item.art { IconTile(art: art) }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(item.title).font(.system(size: 13, weight: .medium))
                        if let badge = item.badge, badge.text == "Beta" { pill(badge.text, badge.color) }
                    }
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let badge = item.badge, badge.text != "Beta" { pill(badge.text, badge.color) }
                if let reset = item.reset { ResetButton(title: item.title) { reset(); changed() } }
                control.disabled(!item.enabled)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(minHeight: 46)
        }
    }

    @ViewBuilder private var control: some View {
        switch item.control {
        case let .toggle(value, _):
            Toggle(item.title, isOn: value.onSet(changed)).toggleStyle(BlueSwitchStyle())
        case let .picker(options, value, _):
            HStack(spacing: 0) {
                ForEach(options.indices, id: \.self) { index in
                    let selected = value.wrappedValue == index
                    Button(options[index]) { value.wrappedValue = index; changed() }
                        .buttonStyle(PillButtonStyle(fill: selected ? .white.opacity(0.2) : .clear, height: 24))
                        .foregroundStyle(selected ? PanelStyle.text : PanelStyle.secondary)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(2)
            .background(PanelStyle.raised, in: .capsule)
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(item.title)
        case let .button(title, prominent, action):
            Button(title) { action(); changed() }
                .buttonStyle(PillButtonStyle(fill: prominent ? PanelStyle.accent : PanelStyle.raised))
                .accessibilityHint(item.title)
        case let .keys(keys):
            pill(keys).monospaced()
        case let .status(text, ok):
            pill(text, ok ? PanelStyle.ok : nil)
        case .shapes:
            EmptyView()
        }
    }

    private func pill(_ text: String, _ color: Color? = nil) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(color ?? PanelStyle.secondary)
            .capsuleChip(color?.opacity(0.16) ?? PanelStyle.raised, h: 9, v: 3)
    }

    /// Picture cards in `NotchShapeStyle` order: notch, square, floating pill.
    private func shapes(_ names: [String], _ value: Binding<Int>) -> some View {
        HStack(spacing: 12) {
            ForEach(names.indices, id: \.self) { index in
                let selected = value.wrappedValue == index
                let corner: CGFloat = [8, 3, 9][index]
                Button { value.wrappedValue = index } label: {
                    VStack(spacing: 8) {
                        UnevenRoundedRectangle(topLeadingRadius: index == 2 ? corner : 0, bottomLeadingRadius: corner,
                                               bottomTrailingRadius: corner, topTrailingRadius: index == 2 ? corner : 0, style: .continuous)
                            .fill(.black)
                            .frame(width: 70, height: 18)
                            .padding(.top, index == 2 ? 8 : 0)
                            .frame(maxWidth: .infinity, minHeight: 60, maxHeight: 60, alignment: .top)
                            .background(PanelStyle.wallpaper, in: .rect(cornerRadius: 9))
                        Text(names[index]).font(.system(size: 12.5, weight: .medium))
                    }
                    .padding(12)
                    .background(PanelStyle.raised, in: .rect(cornerRadius: 14))
                    .overlay { if selected { RoundedRectangle(cornerRadius: 14).strokeBorder(PanelStyle.accent, lineWidth: 2) } }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(item.title): \(names[index])")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(14)
    }
}

private struct ResetButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button("Reset \(title)", systemImage: "arrow.uturn.backward", action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Back to default")
    }
}

struct SettingsView: View {
    @Bindable var state: SettingsState
    let catalog: SettingsCatalog

    private var searching: Bool { !state.query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            detail
        }
        .foregroundStyle(PanelStyle.text, PanelStyle.secondary)
        .background(PanelBackground())
        .ignoresSafeArea()
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .sheet(isPresented: $state.showingTrackpadGestures) {
            TrackpadGesturesSheet(service: catalog.trackpadService)
        }
    }

    private var sidebar: some View {
        VStack(spacing: 2) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search", text: $state.query).textFieldStyle(.plain)
            }
            .frame(height: 30)
            .capsuleChip(PanelStyle.raised, h: 10, v: 0)
            .padding(.horizontal, 2)
            .padding(.bottom, 8)
            ForEach(SettingsPage.allCases) { page in
                let selected = !searching && state.page == page
                Button { state.open(page) } label: {
                    HStack(spacing: 10) {
                        IconTile(art: page.art, size: 24)
                        Text(page.title).fontWeight(selected ? .semibold : .regular)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(selected ? PanelStyle.raised : .clear, in: .rect(cornerRadius: 10))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .padding(.top, 44)
        .padding(.horizontal, 8)
        .frame(width: 230)
        .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 19, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(PanelStyle.line, lineWidth: 0.5) }
        .padding([.leading, .vertical], 8)
    }

    private var detail: some View {
        _ = state.revision
        let page = state.page
        let groups = searching ? results : catalog.groups(page)
        let blurb = searching ? "Change a setting right here."
            : page == .about ? "Vela \(catalog.store.lifecycleService.currentAppVersion)" : page.blurb
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 11) {
                    IconTile(art: searching ? .init("magnifyingglass", "#9AA3B2", "#5A6272") : page.art, size: 30)
                    Text(searching ? "Results" : page.title).font(.system(size: 22, weight: .bold))
                }
                Text(blurb).font(.system(size: 13)).foregroundStyle(.secondary)
                if !searching, let scene = page.scene {
                    NotchPreview(store: catalog.store, scene: state.scene ?? scene).padding(.top, 6)
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 20)
            .padding(.bottom, 16)
            if searching && groups.isEmpty {
                ContentUnavailableView.search(text: state.query)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(groups.indices, id: \.self) { card(groups[$0]) }
                    }
                    .padding(.horizontal, 32)
                    .padding(.top, 1)
                    .padding(.bottom, 26)
                }
                .id(searching ? nil : page)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func card(_ group: SettingsGroup) -> some View {
        let changed: @MainActor (SettingsItem) -> Void = { if let scene = $0.scene { state.scene = scene } }
        return VStack(alignment: .leading, spacing: 8) {
            if !group.title.isEmpty {
                HStack {
                    Text(group.title).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    // The picture cards have no row of their own to hold the undo arrow.
                    if let item = group.items.first(where: { if case .shapes = $0.control { true } else { false } }), let reset = item.reset {
                        ResetButton(title: item.title) { reset(); changed(item) }
                    }
                }
                .padding(.horizontal, 6)
            }
            VStack(spacing: 0) {
                ForEach(group.items) { item in
                    if item.id != group.items.first?.id { PanelStyle.line.frame(height: 0.5) }
                    SettingsRow(item: item) { changed(item) }
                }
            }
            .background(PanelStyle.card, in: .rect(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(PanelStyle.line, lineWidth: 0.5) }
        }
    }

    /// Search is the same items filtered, each labelled with the page it lives on.
    private var results: [SettingsGroup] {
        let query = state.query.trimmingCharacters(in: .whitespaces)
        return SettingsPage.allCases.compactMap { page in
            let hits = catalog.groups(page).flatMap(\.items).filter { item in
                var words = [page.title, item.title, item.subtitle]
                switch item.control {
                case let .picker(options, _, _), let .shapes(options, _, _): words += options
                default: break
                }
                return words.joined(separator: " ").localizedStandardContains(query)
            }
            return hits.isEmpty ? nil : (page.title, hits)
        }
    }

    private func refresh() {
        catalog.store.meetingPermissions.refresh()
        catalog.trackpadService.refreshAccessibility()
        state.revision += 1
        Task { await catalog.store.refreshIntegrations() }
    }
}

// MARK: - Window

private final class SettingsWindow: NSWindow {
    var onCancel: () -> Void = {}
    override func cancelOperation(_ sender: Any?) { onCancel() }
}

/// Built when asked for and released on close, so a closed Settings window costs nothing.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let store: VelaStore
    private let catalog: SettingsCatalog
    private let state = SettingsState()
    private var window: NSWindow?
    private var tourOnClose = false

    init(store: VelaStore, displayManager: DisplayManager, shortcutLabel: String, trackpadService: TrackpadControlService, openPhone: @escaping (_ push: Bool) -> Void) {
        self.store = store
        self.catalog = SettingsCatalog(store: store, displays: displayManager, state: state, shortcutLabel: shortcutLabel, trackpadService: trackpadService, openPhone: openPhone)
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
        let host = NSHostingView(rootView: SettingsView(state: state, catalog: catalog))
        host.sizingOptions = []
        let window = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 650),
                                    styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                    backing: .buffered, defer: false)
        window.contentView = host
        window.title = "Vela Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        // An empty unified toolbar insets the traffic lights into the sidebar.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentMinSize = NSSize(width: 820, height: 540)
        window.isReleasedWhenClosed = false
        window.delegate = self
        // Esc clears a search first, then closes.
        window.onCancel = { [weak window, state] in
            if state.query.isEmpty { window?.close() } else { state.query = "" }
        }
        window.center()
        return window
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
        if tourOnClose, !store.hasCompletedOnboardingTour { store.startOnboardingTour() }
        tourOnClose = false
    }
}
