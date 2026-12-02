import SwiftUI
import VelaCore

// Extracted from NotchRootView so each part reads only the store properties it needs in its own body.

extension BatteryLevel {
    var color: Color { Color(hex: self == .good ? "#34D399" : (self == .medium ? "#FBBF24" : "#F87171")) }
}

/// Bluetooth device battery chips for the hub header (lowest first); hides entirely when none report.
struct HubBatteryChips: View {
    let devices: [StatsBluetoothDevice]

    private func chips(_ n: Int) -> some View {
        HStack(spacing: 5) {
            ForEach(StatsBluetoothDevice.headerSelection(devices, limit: n)) { d in
                HStack(spacing: 2.5) {
                    Image(systemName: d.symbol).font(.system(size: 9))
                    Text("\(d.percent)%").font(.system(size: 9.5, weight: .semibold, design: .rounded)).monospacedDigit()
                }
                .foregroundStyle(d.level.color)
                .padding(.horizontal, 6).padding(.vertical, 2.5)
                .background(d.level.color.opacity(0.14), in: Capsule())
                .help("\(d.name): \(d.percent)%")
                .velaA11y(label: d.name, value: "\(d.percent) percent")
            }
        }
    }

    var body: some View {
        if !devices.isEmpty {
            ViewThatFits(in: .horizontal) {
                chips(3).fixedSize()
                chips(2).fixedSize()
                chips(1).fixedSize()
                Color.clear.frame(width: 0, height: 0)
            }
        }
    }
}

struct HubHeaderRightWing: View {
    let store: VelaStore
    let displayManager: DisplayManager
    let shortcutLabel: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var morphSpring: Animation { VelaMotion.morph(reduceMotion: reduceMotion) }

    @ViewBuilder
    private var hubUpdateChip: some View {
        if let update = store.updateInfo, update.isUpdateAvailable {
            Button {
                store.openEventURL(update.downloadURL)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 9))
                    Text("v\(update.latestVersion)")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(Color(hex: "#34D399"), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("New update available: Vela v\(update.latestVersion) — click to download")
        }
    }

    @ViewBuilder
    private var hubDisplayMenu: some View {
        if displayManager.displays.count > 1 {
            Menu {
                ForEach(displayManager.displays) { display in
                    Button {
                        displayManager.selectDisplay(display.id)
                    } label: {
                        HStack {
                            Text(display.isBuiltIn ? "\(display.name) (Built-in)" : display.name)
                            if displayManager.activeDisplay?.id == display.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "display.2")
                        .font(.system(size: 10))
                    Text(displayManager.activeDisplay?.isBuiltIn == true ? "Built-in" : "Ext")
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.09), in: Capsule())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    @ViewBuilder
    private var hubAppearanceButton: some View {
        stateButton("slider.horizontal.3", tint: store.activeInlineDrawer == .appearance ? Color(hex: "#6EA8FF") : nil) {
            withAnimation(morphSpring) { store.toggleInlineDrawer(.appearance) }
        }
        .velaA11y(label: "Appearance and settings", value: store.activeInlineDrawer == .appearance ? "Open" : "Closed")
        .help("Notch Size, Shape & Quick Guide")
    }

    /// Round icon button whose tint + filled glass background make its on/off state obvious.
    private func stateButton(_ symbol: String, tint: Color?, size: CGFloat = 10, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(tint ?? .white.opacity(0.6))
                .frame(width: 24, height: 24)
                .background(tint.map { $0.opacity(0.2) } ?? Color.white.opacity(0.08), in: Circle())
                .overlay(Circle().strokeBorder((tint ?? .clear).opacity(0.45), lineWidth: 0.75))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var hubDNDButton: some View {
        // Alerts on = green bell; muted (Do Not Disturb) = red slashed bell.
        stateButton(store.isDoNotDisturb ? "bell.slash.fill" : "bell.fill",
                    tint: Color(hex: store.isDoNotDisturb ? "#F87171" : "#34D399")) {
            store.isDoNotDisturb.toggle()
        }
        .velaA11y(label: "Do Not Disturb", value: store.isDoNotDisturb ? "On" : "Off")
        .help(store.isDoNotDisturb ? "Alerts paused — click to resume" : "Alerts on — click to pause (Do Not Disturb)")
    }

    @ViewBuilder
    private var hubHideButton: some View {
        // The hub is only reachable while the notch is visible, so show "visible" (eye); clicking ghosts it.
        stateButton("eye.fill", tint: Color(hex: "#FB923C"), size: 9.5) { store.hideNotch() }
            .velaA11y(label: "Hide notch", value: "Visible")
            .help("Notch visible — click to hide (Vela stays running in Menu Bar)")
    }

    @ViewBuilder
    private var hubShortcutHint: some View {
        if displayManager.displays.count <= 1 && store.updateInfo?.isUpdateAvailable != true {
            Text(shortcutLabel)
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.38))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .help("Shortcuts: ⌃⌥Space Toggle • ←/→ or Two-Finger Swipe Tabs • ⌘1–⌘7 Jump • ⌘↩/⌘⌫ Approve/Deny • Esc Close")
        }
    }

    @ViewBuilder
    var body: some View {
        HStack(spacing: 6) {
            hubUpdateChip

            hubDisplayMenu

            hubAppearanceButton

            hubDNDButton

            hubHideButton

            hubShortcutHint
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.trailing, 14)
    }

}

struct HubUpdateBanner: View {
    let store: VelaStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var morphSpring: Animation { VelaMotion.morph(reduceMotion: reduceMotion) }

    @ViewBuilder
    var body: some View {
        if let update = store.updateInfo, store.shouldShowUpdateBanner {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(hex: "#34D399"))
                Text(store.updateInstallProgressMessage ?? "New version available: Vela v\(update.latestVersion)")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                Spacer()
                if store.isInstallingUpdate {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Color(hex: "#34D399"))
                } else {
                    Button {
                        store.installAvailableUpdate()
                    } label: {
                        Text("Install Now")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color(hex: "#34D399"), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Downloads Vela.dmg, verifies SHA-256, updates & relaunches automatically")
                }

                Button {
                    store.openEventURL(update.releaseURL)
                } label: {
                    Text("Notes")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    withAnimation(VelaMotion.snap(reduceMotion, 0.2)) {
                        store.dismissUpdateBanner()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.45))
                        .frame(width: 18, height: 18)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .velaA11y(label: "Dismiss update banner")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(hex: "#34D399").opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color(hex: "#34D399").opacity(0.32), lineWidth: 0.75)
            )
            .padding(.horizontal, 14)
        }
    }

}

struct HubTabBar: View {
    let store: VelaStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var morphSpring: Animation { VelaMotion.morph(reduceMotion: reduceMotion) }

    @ViewBuilder
    private func hubTabPill(_ tab: HubTab, isDenseTabs: Bool) -> some View {
        let isSelected = store.selectedTab == tab
        Button {
            if store.selectedTab != tab { VelaHaptics.tabSwitch() }
            withAnimation(VelaMotion.snap(reduceMotion, 0.22)) {
                store.selectedTab = tab
                if tab == .browsers && store.activeTabPeekEnabled {
                    store.refreshActiveTabsOnDemand()
                } else if tab == .ports {
                    Task { await store.refreshListeningPorts() }
                }
            }
        } label: {
            HStack(spacing: isDenseTabs ? 3.5 : 5) {
                Image(systemName: tab.sfSymbol)
                    .font(.system(size: isDenseTabs ? 10 : 10.5, weight: .semibold))
                Text(tab.rawValue)
                    .font(.system(size: isDenseTabs ? 10.5 : 11, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(isSelected ? .white : .white.opacity(0.62))
            .frame(minWidth: isDenseTabs ? 56 : 74, minHeight: 28)
            .padding(.horizontal, isDenseTabs ? 7 : 10)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.14) : Color.white.opacity(0.001))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .velaA11y(label: tab.rawValue, selected: isSelected)
        .id(tab)
    }

    @ViewBuilder
    var body: some View {
        let isDenseTabs = store.visibleTabs.count >= 6
        let hasOverflowTabs = store.visibleTabs.count > 7
        let isAtLastTab = store.selectedTab == store.visibleTabs.last
        HStack(spacing: isDenseTabs ? 3 : 4) {
            ScrollViewReader { tabScrollProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: isDenseTabs ? 3 : 4) {
                        ForEach(store.visibleTabs) { tab in
                            hubTabPill(tab, isDenseTabs: isDenseTabs)
                        }
                    }
                }
                .onChange(of: store.selectedTab) { _, newTab in
                    withAnimation(.easeOut(duration: 0.2)) {
                        tabScrollProxy.scrollTo(newTab, anchor: .center)
                    }
                }
            }

            if hasOverflowTabs {
                Button {
                    withAnimation(VelaMotion.snap(reduceMotion, 0.22)) {
                        if isAtLastTab {
                            store.selectPreviousTab()
                        } else {
                            store.selectNextTab()
                        }
                    }
                } label: {
                    Image(systemName: isAtLastTab ? "chevron.left" : "chevron.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(width: 22, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.white.opacity(0.055))
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .velaA11y(label: isAtLastTab ? "Previous tab" : "Next tab")
                .help(isAtLastTab ? "Previous tab" : "More tabs →")
            }

            Button {
                withAnimation(morphSpring) {
                    store.toggleInlineDrawer(.plugins)
                }
            } label: {
                Image(systemName: store.activeInlineDrawer == .plugins ? "xmark" : "plus")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(store.activeInlineDrawer == .plugins ? Color(hex: "#34D399") : .white.opacity(0.72))
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(store.activeInlineDrawer == .plugins ? Color(hex: "#34D399").opacity(0.18) : Color.white.opacity(0.06))
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .velaA11y(label: store.activeInlineDrawer == .plugins ? "Close plugins" : "Plugins", hint: "\(store.installedPlugins.count) installed")
            .help("Install or Remove Plugins (\(store.installedPlugins.count) installed)")
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.white.opacity(0.05))
        )
        .padding(.horizontal, 14)
    }

}

struct HubTabContent: View {
    let store: VelaStore
    let onOpenDetailedCleaner: () -> Void

    @ViewBuilder
    var body: some View {
        Group {
            switch store.selectedTab {
            case .activity:
                ActivityTabView(store: store)
            case .browsers:
                BrowsersTabView(store: store)
            case .ask:
                AskTabView(store: store)
            case .clipboard:
                ClipboardTabView(store: store)
            case .meetings:
                MeetingsTabView(store: store)
            case .ports:
                PortsTabView(store: store)
            case .notes:
                ScratchpadTabView(store: store)
            case .clean:
                CleanTabView(store: store, onOpenDetailedInspector: onOpenDetailedCleaner)
            case .stats:
                SystemStatsTabView(store: store)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
    }

}

struct HubPluginsDrawer: View {
    let store: VelaStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var morphSpring: Animation { VelaMotion.morph(reduceMotion: reduceMotion) }

    @ViewBuilder
    private func pluginRow(_ template: VelaPluginManifest) -> some View {
        let installed = store.isPluginInstalled(template.id)
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(template.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Text(template.description)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button {
                Task {
                    if installed {
                        await store.removePlugin(id: template.id)
                    } else {
                        if template.id == BuiltInPluginTemplates.diarizationPluginId && !store.isMeetingsPluginInstalled {
                            await store.installPlugin(BuiltInPluginTemplates.meetingsManifest)
                        }
                        await store.installPlugin(template)
                    }
                }
            } label: {
                Text(installed ? "Installed" : "Install")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(installed ? Color(hex: "#34D399") : .black)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(
                        installed ? Color(hex: "#34D399").opacity(0.16) : Color.white.opacity(0.9),
                        in: Capsule()
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .velaA11y(label: installed ? "Remove \(template.name)" : "Install \(template.name)")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var pluginsTitle: String {
        "Opt-In Plugins (\(store.installedPlugins.count)/\(BuiltInPluginTemplates.allTemplates.count))"
    }

    @ViewBuilder
    private var pluginsHeader: some View {
        HStack {
            Label(pluginsTitle, systemImage: "puzzlepiece.extension.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
            Spacer()
            Text("0% CPU until enabled")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.42))
            Button {
                withAnimation(morphSpring) {
                    store.activeInlineDrawer = .none
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.45))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Inline Plugins Manager Drawer (`+` Button)
    @ViewBuilder
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            pluginsHeader

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 5) {
                    ForEach(PluginCategory.grouped(BuiltInPluginTemplates.allTemplates), id: \.category) { group in
                    Text(group.category.displayName.uppercased())
                        .font(.system(size: 9, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(.white.opacity(0.4))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 3)
                    ForEach(group.templates, id: \.id) { template in
                        pluginRow(template)
                    }
                    }
                }
            }
            .frame(height: 162)
        }
        .padding(10)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 0.75)
        )
    }

}

struct HubAppearanceDrawer: View {
    let store: VelaStore
    let shortcutLabel: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var morphSpring: Animation { VelaMotion.morph(reduceMotion: reduceMotion) }

    @ViewBuilder
    private func shapeChip(_ style: NotchShapeStyle) -> some View {
        let active = store.notchShapeStyle == style
        Button {
            withAnimation(morphSpring) {
                store.notchShapeStyle = style
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: style.sfSymbol)
                    .font(.system(size: 9.5))
                Text(style.displayName)
                    .font(.system(size: 10, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(active ? .white : .white.opacity(0.65))
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                active ? Color(hex: "#6EA8FF").opacity(0.24) : Color.white.opacity(0.06),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(active ? Color(hex: "#6EA8FF").opacity(0.55) : Color.clear, lineWidth: 0.75)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func sizeChip(_ preset: NotchSizePreset) -> some View {
        let active = store.activeNotchSizePreset == preset
        Button {
            withAnimation(morphSpring) {
                store.applyNotchSizePreset(preset)
            }
        } label: {
            Text(preset.displayName)
                .font(.system(size: 10, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? .white : .white.opacity(0.65))
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(
                    active ? Color(hex: "#6EA8FF").opacity(0.24) : Color.white.opacity(0.06),
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(active ? Color(hex: "#6EA8FF").opacity(0.55) : Color.clear, lineWidth: 0.75)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var appearanceShapeRow: some View {
        HStack(spacing: 6) {
            Text("Shape")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: 42, alignment: .leading)
            ForEach(NotchShapeStyle.allCases) { style in
                shapeChip(style)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var appearanceSizeRow: some View {
        HStack(spacing: 6) {
            Text("Size")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: 42, alignment: .leading)
            ForEach(NotchSizePreset.allCases) { preset in
                sizeChip(preset)
            }
            if store.activeNotchSizePreset == nil {
                Button {
                    withAnimation(morphSpring) {
                        store.resetNotchSize()
                    }
                } label: {
                    Text("Reset Custom")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Color(hex: "#FBBF24"))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(hex: "#FBBF24").opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var appearanceFeelRow: some View {
        HStack(spacing: 6) {
            Text("Feel")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: 42, alignment: .leading)
            feelToggle("Haptic Feedback", symbol: "hand.tap", isOn: store.hapticsEnabled, tint: "#34D399") {
                store.hapticsEnabled.toggle()
                if store.hapticsEnabled { VelaHaptics.expandCollapse() }
            }
            feelToggle("Device batteries in header", symbol: "battery.75percent", isOn: store.showHeaderBatteries, tint: "#34D399") {
                store.showHeaderBatteries.toggle()
            }
            Spacer(minLength: 0)
        }
        HStack(spacing: 6) {
            Text("On Hover")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: 42, alignment: .leading)
            ForEach(NotchHoverAction.allCases) { action in
                feelToggle(action.title, symbol: Self.hoverSymbol(action), isOn: store.hoverAction == action) {
                    store.hoverAction = action
                }
            }
            Spacer(minLength: 0)
        }
    }

    private static func hoverSymbol(_ action: NotchHoverAction) -> String {
        switch action {
        case .expand: "arrow.up.left.and.arrow.down.right"
        case .peek: "eye"
        case .off: "nosign"
        }
    }

    @ViewBuilder
    private var appearanceGuideActions: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(morphSpring) {
                    store.startOnboardingTour()
                }
            } label: {
                Label("3-Step Guide", systemImage: "book.pages")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(Color.white.opacity(0.09), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            Button {
                store.activeInlineDrawer = .none
                store.sendDemoAlert()
            } label: {
                Label("Demo Alert", systemImage: "bell.badge")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(hex: "#6EA8FF"))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(Color(hex: "#6EA8FF").opacity(0.14), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            Spacer()

            Text("\(shortcutLabel) · Swipe · ⌘1–7 · Esc")
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(.white.opacity(0.38))
        }
    }

    private func feelToggle(_ title: String, symbol: String, isOn: Bool, tint: String = "#6EA8FF", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 9.5))
                Text(title)
                    .font(.system(size: 10, weight: isOn ? .semibold : .medium))
            }
            .foregroundStyle(isOn ? .white : .white.opacity(0.65))
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(isOn ? Color(hex: tint).opacity(0.24) : Color.white.opacity(0.06), in: Capsule())
            .overlay(Capsule().strokeBorder(isOn ? Color(hex: tint).opacity(0.55) : Color.clear, lineWidth: 0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .velaA11y(label: title, value: isOn ? "On" : "Off")
    }

    // MARK: - Inline Appearance & Quick Guide Drawer (`slider.horizontal.3` Button)
    @ViewBuilder
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Notch Shape, Size & Guide", systemImage: "slider.horizontal.3")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer()
                Button {
                    withAnimation(morphSpring) {
                        store.activeInlineDrawer = .none
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.45))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
            }

            // Shape Row
            appearanceShapeRow

            // Size Row
            appearanceSizeRow

            // Feedback toggles
            appearanceFeelRow

            Text("Tip: Drag the bottom-right corner of the notch to resize freely • Double-click grip to reset.")
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(0.45))

            // Quick Guide Actions
            appearanceGuideActions
        }
        .padding(10)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 0.75)
        )
    }

}
