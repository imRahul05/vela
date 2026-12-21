import SwiftUI
import VelaCore

// Extracted from NotchRootView so each part reads only the store properties it needs in its own body.

extension BatteryLevel {
    var color: Color { Color(hex: self == .good ? "#34D399" : (self == .medium ? "#FBBF24" : "#F87171")) }
}

/// MacBook battery pill in the hover-expanded hub header; hover or click opens the native-style Battery popover drawer.
struct HubMacBatteryChip: View {
    let store: VelaStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoverOpenTask: Task<Void, Never>?

    private var morphSpring: Animation { VelaMotion.morph(reduceMotion: reduceMotion) }

    private var percent: Int? {
        store.batteryMenuSnapshot?.percent ?? store.powerState.batteryLevel
    }

    private var isPluggedIn: Bool {
        store.batteryMenuSnapshot?.isPluggedIn ?? store.powerState.isPluggedIn
    }

    private var isCharging: Bool {
        store.batteryMenuSnapshot?.isCharging ?? store.powerState.isCharging
    }

    private var activeMode: MacEnergyMode {
        store.batteryMenuSnapshot?.activeEnergyMode ?? .automatic
    }

    private var pillColor: Color {
        let p = percent ?? 100
        if isCharging || isPluggedIn {
            return p >= 50 ? Color(hex: "#34D399") : Color(hex: "#FBBF24")
        }
        if p >= 50 { return Color(hex: "#34D399") }
        if p > 20 { return Color(hex: "#FBBF24") }
        return Color(hex: "#F87171")
    }

    private var symbolName: String {
        let p = percent ?? 100
        if isCharging || isPluggedIn {
            return "battery.100percent.bolt"
        }
        if p >= 88 { return "battery.100percent" }
        if p >= 62 { return "battery.75percent" }
        if p >= 38 { return "battery.50percent" }
        if p > 15 { return "battery.25percent" }
        return "battery.0percent"
    }

    var body: some View {
        if store.showHeaderBatteries,
           let pct = percent,
           store.batteryMenuSnapshot?.hasInternalBattery != false {
            let isOpen = store.activeInlineDrawer == .battery
            Button {
                hoverOpenTask?.cancel()
                withAnimation(morphSpring) {
                    store.toggleInlineDrawer(.battery)
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: symbolName)
                        .font(.system(size: 10.5))
                    Text("\(pct)%")
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(isOpen ? .white : pillColor)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(
                    (isOpen ? pillColor.opacity(0.28) : pillColor.opacity(0.14)),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(pillColor.opacity(isOpen ? 0.8 : 0.0), lineWidth: 0.75)
                )
                .fixedSize()
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                hoverOpenTask?.cancel()
                guard hovering, store.activeInlineDrawer == .none else { return }
                hoverOpenTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 220_000_000)
                    guard !Task.isCancelled, store.displayMode == .expandedHub, store.activeInlineDrawer == .none else { return }
                    withAnimation(morphSpring) {
                        store.activeInlineDrawer = .battery
                    }
                }
            }
            .help("Battery (\(pct)%) · Energy Mode & Apps Using Significant Energy")
            .velaA11y(label: "Mac Battery menu", value: "\(pct) percent")
        }
    }
}

/// Native macOS Battery menu replacement drawer inside the hover-expanded Notch:
/// Power Source & Time Remaining, Energy Mode (Automatic / Low Power / High Power),
/// Using Significant Energy (Display Brightness + real app icons), and Battery Settings.
struct HubBatteryPopoverDrawer: View {
    let store: VelaStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var morphSpring: Animation { VelaMotion.morph(reduceMotion: reduceMotion) }

    private var snapshot: MacBatteryMenuSnapshot {
        store.batteryMenuSnapshot ?? MacBatteryMenuSnapshot(
            percent: store.powerState.batteryLevel ?? 100,
            isPluggedIn: store.powerState.isPluggedIn,
            isCharging: store.powerState.isCharging,
            isCharged: (store.powerState.batteryLevel ?? 100) >= 100,
            timeToFullMinutes: store.powerState.timeToFullMinutes
        )
    }

    private func appIcon(bundleID: String, pid: pid_t) -> NSImage? {
        if let running = NSRunningApplication(processIdentifier: pid), let icon = running.icon {
            return icon
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return nil
    }

    @ViewBuilder
    private func energyModePill(_ mode: MacEnergyMode, active: Bool) -> some View {
        let activeTint: Color = {
            switch mode {
            case .highPower: return Color(hex: "#0A84FF")
            case .lowPower: return Color(hex: "#F59E0B")
            case .automatic: return Color(hex: "#34D399")
            }
        }()

        Button {
            store.selectMacEnergyMode(mode)
        } label: {
            HStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(active ? activeTint : Color.white.opacity(0.10))
                        .frame(width: 20, height: 20)
                    Image(systemName: mode.sfSymbol)
                        .font(.system(size: mode == .highPower ? 8.5 : 9.5, weight: .bold))
                        .foregroundStyle(active ? .white : .white.opacity(0.68))
                }
                Text(mode.title)
                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? .white : .white.opacity(0.72))
                    .lineLimit(1)
            }
            .padding(.leading, 5)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(active ? activeTint.opacity(0.20) : Color.white.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .strokeBorder(active ? activeTint.opacity(0.68) : Color.white.opacity(0.08), lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(store.isSwitchingEnergyMode)
        .velaA11y(label: "Energy Mode \(mode.title)", selected: active)
    }

    @ViewBuilder
    private func significantItemChip(_ item: SignificantEnergyItem) -> some View {
        switch item.kind {
        case .displayBrightness(let pct, _):
            HStack(spacing: 6) {
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(hex: "#FBBF24"))
                    .frame(width: 16, height: 16)
                Text("Display Brightness")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                Text("\(pct)%")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))
                Spacer(minLength: 4)
                Button {
                    store.dimDisplayFromBatteryMenu()
                } label: {
                    Text("Dim")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color(hex: "#FBBF24"))
                        .capsuleChip(Color(hex: "#FBBF24").opacity(0.15), h: 7, v: 2)
                }
                .buttonStyle(.plain)
                .help("Dim built-in display to 72%")
            }
            .roundedFill(Color.white.opacity(0.045), radius: 7.5, h: 8, v: 4.5)

        case .application(let bundleID, let pid):
            Button {
                store.activateSignificantEnergyApp(bundleIdentifier: bundleID, pid: pid)
            } label: {
                HStack(spacing: 6) {
                    if let nsIcon = appIcon(bundleID: bundleID, pid: pid) {
                        Image(nsImage: nsIcon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 16, height: 16)
                            .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                    } else {
                        Image(systemName: "app.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.65))
                            .frame(width: 16, height: 16)
                    }
                    Text(item.title)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.32))
                }
                .roundedFill(Color.white.opacity(0.045), radius: 7.5, h: 8, v: 4.5)
                .contentShape(RoundedRectangle(cornerRadius: 7.5, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Click to switch to \(item.title)")
        }
    }

    var body: some View {
        let snap = snapshot
        let barColor = BatteryFillTheme.accentColor(for: snap.percent)

        VStack(alignment: .leading, spacing: 8) {
            // 1. Header: Battery + Power Source + Time Remaining + % Bar
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Battery")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white.opacity(0.96))
                        Text("·")
                            .foregroundStyle(.white.opacity(0.3))
                        Text(snap.statusSubtitleLine)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }
                    Text(snap.powerSourceLine)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.48))
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                HStack(spacing: 7) {
                    Text("\(snap.percent)%")
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.95))

                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.12))
                            .frame(width: 34, height: 12)
                        Capsule()
                            .fill(barColor)
                            .frame(width: max(4, 34 * CGFloat(snap.percent) / 100.0), height: 12)
                    }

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

            // 2. Energy Mode (Automatic / Low Power / High Power)
            VStack(alignment: .leading, spacing: 4.5) {
                HStack(spacing: 6) {
                    Text("ENERGY MODE")
                        .font(.system(size: 9, weight: .bold))
                        .tracking(0.5)
                        .foregroundStyle(.white.opacity(0.42))
                    Text(snap.isPluggedIn ? "(Power Adapter)" : "(Battery)")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.32))
                    Spacer()
                    if store.isSwitchingEnergyMode {
                        ProgressView()
                            .controlSize(.mini)
                    } else if snap.oneClickSwitchingEnabled {
                        Text("1-Click Active ✓")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color(hex: "#34D399").opacity(0.85))
                    } else {
                        Button {
                            store.enableOneClickEnergyMode()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "touchid")
                                    .font(.system(size: 9))
                                Text("Enable 1-Click")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundStyle(Color(hex: "#6EA8FF"))
                            .capsuleChip(Color(hex: "#6EA8FF").opacity(0.14), h: 6.5, v: 2)
                        }
                        .buttonStyle(.plain)
                        .help("Authorize once with Touch ID so switching Automatic / Low / High Power never prompts again")
                    }
                }

                HStack(spacing: 6) {
                    ForEach(snap.availableModes) { mode in
                        energyModePill(mode, active: snap.activeEnergyMode == mode)
                    }
                }
            }

            // 3. Using Significant Energy (Display Brightness + Coalitions)
            VStack(alignment: .leading, spacing: 4.5) {
                Text("USING SIGNIFICANT ENERGY")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(.white.opacity(0.42))

                if snap.significantEnergyItems.isEmpty {
                    Text("No Apps Using Significant Energy")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.46))
                        .padding(.vertical, 3)
                } else {
                    let items = Array(snap.significantEnergyItems.prefix(4))
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 6),
                            GridItem(.flexible(), spacing: 6)
                        ],
                        spacing: 5
                    ) {
                        ForEach(items) { item in
                            significantItemChip(item)
                        }
                    }
                }
            }

            // 4. Footer: Error notice (if any) + Battery Settings deep link
            HStack(spacing: 8) {
                Button {
                    store.openSystemBatterySettings()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("Battery Settings…")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.86))
                    .capsuleChip(Color.white.opacity(0.08), h: 8.5, v: 3.5)
                }
                .buttonStyle(.plain)

                if let err = store.batteryMenuErrorMessage {
                    Text(err)
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color(hex: "#F87171"))
                        .lineLimit(1)
                }

                Spacer()

                if store.isStatsPluginInstalled && store.selectedTab != .stats {
                    Button {
                        withAnimation(morphSpring) {
                            store.activeInlineDrawer = .none
                            store.selectedTab = .stats
                        }
                    } label: {
                        Text("Detailed Stats →")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Color(hex: "#6EA8FF"))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(10)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.75)
        )
    }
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
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 9))
                        Text("v\(update.latestVersion)")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .lineLimit(1)
                    }
                    .fixedSize()
                    .foregroundStyle(.black)
                    .capsuleChip(Color(hex: "#34D399"), h: 6.5, v: 2.5)

                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(width: 22, height: 22)
                        .background(Color(hex: "#34D399"), in: Circle())
                        .contentShape(Circle())
                }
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
                .capsuleFill(Color.white.opacity(0.09), h: 7, v: 3)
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

    /// LocalDrop Receive: makes this Mac visible to other devices for 10 minutes (blue while on).
    @ViewBuilder
    private var hubReceiveButton: some View {
        let shelf = ShareShelfModel.shared
        let on = shelf.isReceiving || shelf.alwaysReady
        stateButton("arrow.down.to.line", tint: on ? Color(hex: "#6EA8FF") : nil) {
            store.collapse()
            shelf.showReceiveCard()
        }
        .velaA11y(label: "Receive with LocalDrop", value: on ? "On" : "Off")
        .help(on ? "LocalDrop is ready to receive — click to see it" : "Receive files with LocalDrop for 10 minutes")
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
                .roundedFill(Color.white.opacity(0.05), radius: 5, h: 6, v: 2.5)
                .help("Shortcuts: ⌃⌥Space Toggle • ←/→ or Two-Finger Swipe Tabs • ⌘1–⌘7 Jump • ⌘↩/⌘⌫ Approve/Deny • Esc Close")
        }
    }

    @ViewBuilder
    var body: some View {
        HStack(spacing: 5) {
            hubUpdateChip

            hubDisplayMenu

            hubAppearanceButton

            hubDNDButton

            hubReceiveButton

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
                            .capsuleChip(Color(hex: "#34D399"), h: 8, v: 3)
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
            .roundedFill(Color(hex: "#34D399").opacity(0.12), radius: 9, h: 10, v: 5)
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
            // The hub content no longer animates tab switches (see NotchRootView), so the pill animates its own selection.
            .animation(morphSpring, value: isSelected)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
            case .eyeCare:
                EyeCareTabView(store: store)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
        // Cross-fade between tabs (the enclosing content frame snaps on tab switches, see NotchRootView).
        .animation(VelaMotion.morph(reduceMotion: reduceMotion), value: store.selectedTab)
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
                HStack(spacing: 5) {
                    Text(template.name)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                    if template.isExperimental {
                        Text("BETA")
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color(hex: "#FBBF24"))
                            .capsuleChip(Color(hex: "#FBBF24").opacity(0.14), h: 5, v: 1.5)
                    }
                }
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
        .roundedFill(Color.white.opacity(0.045), radius: 8, h: 9, v: 6)
    }

    private var visibleTemplates: [VelaPluginManifest] {
        BuiltInPluginTemplates.visibleTemplates(
            showExperimental: store.showExperimentalPlugins,
            installedIds: Set(store.installedPlugins.map(\.id))
        )
    }

    private var pluginsTitle: String {
        "Opt-In Plugins (\(store.installedPlugins.count)/\(visibleTemplates.count))"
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
                    ForEach(PluginCategory.grouped(visibleTemplates), id: \.category) { group in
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
            .selectablePill(active, tint: Color(hex: "#6EA8FF"))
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
                .selectablePill(active, tint: Color(hex: "#6EA8FF"))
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
                        .capsuleChip(Color(hex: "#FBBF24").opacity(0.14), h: 8, v: 4)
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
            feelToggle("Experimental", symbol: "testtube.2", isOn: store.showExperimentalPlugins, tint: "#FBBF24") {
                store.showExperimentalPlugins.toggle()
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
                    .capsuleChip(Color.white.opacity(0.09), h: 9, v: 4.5)
            }
            .buttonStyle(.plain)

            Button {
                store.activeInlineDrawer = .none
                store.sendDemoAlert()
            } label: {
                Label("Demo Alert", systemImage: "bell.badge")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(hex: "#6EA8FF"))
                    .capsuleChip(Color(hex: "#6EA8FF").opacity(0.14), h: 9, v: 4.5)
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
            .selectablePill(isOn, tint: Color(hex: tint))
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
