import SwiftUI
import VelaCore

struct NotchRootView: View {
    @Bindable var store: VelaStore
    let displayManager: DisplayManager
    let shortcutLabel: String
    let onOpenDetailedCleaner: () -> Void
    let onPreferredSizeChange: (CGSize) -> Void

    @State private var isHoveringCollapsed = false
    @State private var isHoveringAlert = false

    private var activeDisplay: DisplayOption? {
        displayManager.activeDisplay
    }

    private var hasHardwareNotch: Bool {
        activeDisplay?.hasHardwareNotch ?? true
    }

    private var notchWidth: CGFloat {
        activeDisplay?.notchWidth ?? 196
    }

    private var notchHeight: CGFloat {
        max(activeDisplay?.notchHeight ?? 32, 32)
    }

    private var hasActiveStatus: Bool {
        store.overallStatus != .idle || store.isRecordingMeeting
    }

    /// Always groups live sessions by agent (`1 icon per agent + ×N pill`) so multi-chat & multi-agent states stay consistent.
    private var collapsedAgentSummary: (badges: [LiveBotBadge], overflowAgents: Int) {
        let live = store.activeLiveSessions
        if live.isEmpty {
            let fallbackHex = store.activeAlert.flatMap { store.descriptor(for: $0.adapterId)?.accentHex } ?? "#6EA8FF"
            return ([LiveBotBadge(id: "single", status: store.overallStatus, accentHex: fallbackHex)], 0)
        }

        // Preserve urgency & recency order from `activeLiveSessions` while grouping by adapterId
        var order: [String] = []
        var grouped: [String: [AgentEvent]] = [:]
        for session in live {
            let key = session.adapterId.lowercased()
            if grouped[key] == nil {
                order.append(key)
                grouped[key] = []
            }
            grouped[key]?.append(session)
        }

        let maxVisibleAgents = 3
        let visibleKeys = Array(order.prefix(maxVisibleAgents))
        let overflow = max(0, order.count - maxVisibleAgents)

        let badges: [LiveBotBadge] = visibleKeys.enumerated().compactMap { idx, key in
            guard let items = grouped[key], let primary = items.first else { return nil }
            let status: AgentStatus = items.contains(where: { $0.status == .needsAttention }) ? .needsAttention : .working
            let hex = store.descriptor(for: primary.adapterId)?.accentHex ?? "#6EA8FF"
            return LiveBotBadge(
                id: key,
                adapterId: primary.adapterId,
                status: status,
                accentHex: hex,
                count: items.count,
                phaseDelay: Double(idx) * 0.18
            )
        }
        return (badges, overflow)
    }

    private var collapsedLiveBots: [LiveBotBadge] {
        collapsedAgentSummary.badges
    }

    private var collapsedOverflowAgents: Int {
        collapsedAgentSummary.overflowAgents
    }

    private var isMultiAgentLive: Bool {
        collapsedLiveBots.count > 1 || (collapsedLiveBots.first?.count ?? 1) > 1
    }

    /// Expanded width guarantees generous left & right wings on either side of the physical camera notch
    /// and ensures all installed plugin tabs fit on a single crisp line with zero text wrapping.
    private var expandedWidth: CGFloat {
        let tabCount = store.visibleTabs.count
        let minForTabs: CGFloat = tabCount >= 7 ? 584 : (tabCount == 6 ? 548 : (tabCount == 5 ? 508 : 484))
        return hasHardwareNotch ? max(minForTabs, notchWidth + 286) : max(minForTabs - 20, 448)
    }

    private var expandedHeight: CGFloat {
        let updateExtra: CGFloat = store.shouldShowUpdateBanner ? 38 : 0
        switch store.selectedTab {
        case .activity:
            let count = max(store.orderedSessions.count, store.events.count)
            let gitExtra: CGFloat = store.isGitPluginInstalled ? 44 : 0
            if count == 0 {
                return 208 + gitExtra + updateExtra
            }
            return min(364, max(214, 146 + CGFloat(min(count, 3)) * 62) + gitExtra + updateExtra)
        case .browsers:
            return (store.activeTabPeekEnabled ? 236 : 196) + updateExtra
        case .ask:
            return 192 + updateExtra
        case .clipboard:
            return (store.filteredClipboardItems.isEmpty ? 206 : 302) + updateExtra
        case .meetings:
            return ((store.isRecordingMeeting || !store.meetingSegments.isEmpty) ? 286 : 222) + updateExtra
        case .ports:
            return (store.listeningPorts.isEmpty ? 204 : 292) + updateExtra
        case .notes:
            return (store.scratchpadNotes.isEmpty ? 206 : 292) + updateExtra
        case .clean:
            return (store.cleanerResults.isEmpty ? 214 : 308) + updateExtra
        }
    }

    private var compactAlertWidth: CGFloat {
        if store.activeAlert?.approvalId != nil {
            return max(440, notchWidth + 232)
        }
        return max(396, notchWidth + 190)
    }

    private var compactAlertHeight: CGFloat {
        if let alert = store.activeAlert, alert.approvalId != nil {
            let hasCmd = alert.commandPreview?.isEmpty == false
            return notchHeight + (hasCmd && isHoveringAlert ? 132 : 94)
        }
        return notchHeight + 76
    }

    private var targetWidth: CGFloat {
        switch store.displayMode {
        case .collapsed:
            if hasActiveStatus || isHoveringCollapsed {
                // Compute left-wing requirement for grouped badges (`[AG ×3] [CC]`) so nothing clips near the camera notch
                let badgeCount = collapsedLiveBots.count
                let countPills = collapsedLiveBots.filter { $0.count > 1 }.count
                let recExtra: CGFloat = store.isRecordingMeeting ? 44 : 0
                let extraWing: CGFloat
                if badgeCount >= 3 || collapsedOverflowAgents > 0 {
                    extraWing = 196 + recExtra
                } else if badgeCount == 2 {
                    extraWing = (countPills > 0 ? 168 : 140) + recExtra
                } else if countPills > 0 {
                    extraWing = 128 + recExtra
                } else if store.isRecordingMeeting {
                    extraWing = store.activeLiveSessions.isEmpty ? 128 : 164
                } else {
                    extraWing = 96
                }
                return max(notchWidth + extraWing, 292)
            }
            return max(notchWidth, 188)
        case .compactAlert:
            return compactAlertWidth
        case .expandedHub:
            return expandedWidth
        }
    }

    private var targetHeight: CGFloat {
        switch store.displayMode {
        case .collapsed:
            return notchHeight
        case .compactAlert:
            return compactAlertHeight
        case .expandedHub:
            return expandedHeight
        }
    }

    private var bottomCornerRadius: CGFloat {
        switch store.displayMode {
        case .collapsed: return 14
        case .compactAlert: return 20
        case .expandedHub: return 24
        }
    }

    private var morphSpring: Animation {
        .spring(response: 0.36, dampingFraction: 0.86, blendDuration: 0.08)
    }

    var body: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: bottomCornerRadius,
            bottomTrailingRadius: bottomCornerRadius,
            topTrailingRadius: 0,
            style: .continuous
        )

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                // 1. Collapsed micro-wings (visible only in collapsed mode)
                collapsedOverlay
                    .frame(width: targetWidth, height: notchHeight)
                    .opacity(store.displayMode == .collapsed ? 1 : 0)
                    .allowsHitTesting(store.displayMode == .collapsed)

                // 2. Compact toast alert (fixed inner width prevents text reflow during spring morph)
                compactAlertContent
                    .frame(width: compactAlertWidth, alignment: .top)
                    .opacity(store.displayMode == .compactAlert ? 1 : 0)
                    .scaleEffect(store.displayMode == .compactAlert ? 1 : 0.96, anchor: .top)
                    .allowsHitTesting(store.displayMode == .compactAlert)

                // 3. Expanded hub (fixed inner width prevents text jump/reflow during spring morph)
                expandedHubContent
                    .frame(width: expandedWidth, alignment: .top)
                    .opacity(store.displayMode == .expandedHub ? 1 : 0)
                    .scaleEffect(store.displayMode == .expandedHub ? 1 : 0.97, anchor: .top)
                    .allowsHitTesting(store.displayMode == .expandedHub)
            }
            .frame(width: targetWidth, height: targetHeight, alignment: .top)
            .background(shape.fill(Color.black))
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    Color.white.opacity(store.displayMode == .collapsed ? (isHoveringCollapsed ? 0.14 : 0.04) : 0.11),
                    lineWidth: 0.75
                )
            )
            .overlay(
                ChargingBorderOverlay(
                    bottomCornerRadius: bottomCornerRadius,
                    isThunderActive: store.showsThunderBurst,
                    chargeProgress: store.displayMode == .collapsed ? nil : store.chargingEdgeProgress,
                    surgeTrigger: store.chargingSurgeCount
                )
            )
            .shadow(
                color: store.showsThunderBurst
                    ? Color(hex: "#38BDF8").opacity(store.displayMode == .collapsed ? 0.34 : 0.42)
                    : Color.black.opacity(store.displayMode == .collapsed ? 0.2 : 0.52),
                radius: store.displayMode == .collapsed ? (store.showsThunderBurst ? 10 : 6) : 20,
                y: store.displayMode == .collapsed ? 2 : 10
            )
            .animation(morphSpring, value: store.displayMode)
            .animation(morphSpring, value: store.selectedTab)
            .animation(morphSpring, value: store.events.count)
            .animation(.spring(response: 0.28, dampingFraction: 0.86), value: isHoveringCollapsed)
            .animation(.spring(response: 0.28, dampingFraction: 0.86), value: store.overallStatus)
            .animation(.spring(response: 0.28, dampingFraction: 0.86), value: store.activeWorkingCount)
            .animation(.easeInOut(duration: 0.35), value: store.showsThunderBurst)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            onPreferredSizeChange(CGSize(width: targetWidth, height: targetHeight))
        }
        .onChange(of: targetWidth) { _, newW in
            onPreferredSizeChange(CGSize(width: newW, height: targetHeight))
        }
        .onChange(of: targetHeight) { _, newH in
            onPreferredSizeChange(CGSize(width: targetWidth, height: newH))
        }
    }

    // MARK: - Collapsed State
    private var collapsedOverlay: some View {
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                if store.isRecordingMeeting {
                    MeetingRecWaveView(audioLevel: max(store.meetingAudioLevel, store.meetingRemoteAudioLevel))
                        .contentShape(Capsule())
                        .onTapGesture {
                            store.expand(tab: .meetings)
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }

                if (!store.activeLiveSessions.isEmpty) || (!store.isRecordingMeeting && (hasActiveStatus || isHoveringCollapsed)) {
                    MultiAgentNotchBotsView(
                        bots: collapsedLiveBots,
                        overflowCount: collapsedOverflowAgents,
                        onTapBot: { _ in
                            store.expand(tab: .activity)
                        }
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.75)))
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 10)
            .frame(maxWidth: .infinity, alignment: .leading)

            // Explicit physical camera notch dead-zone so wings never touch the hardware cutout
            if hasHardwareNotch {
                Color.clear
                    .frame(width: notchWidth + 12)
            }

            HStack(spacing: 0) {
                Spacer(minLength: 0)
                if store.isRecordingMeeting, let start = store.meetingStartedAt {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let sec = max(0, Int(ctx.date.timeIntervalSince(start)))
                        let liveCount = store.activeLiveSessions.count
                        let timerStr = String(format: "%02d:%02d", sec / 60, sec % 60)
                        Text(liveCount > 0 ? "\(timerStr) · \(liveCount)" : timerStr)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color(hex: "#FCA5A5"))
                            .lineLimit(1)
                            .padding(.trailing, 11)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                } else if hasActiveStatus || isHoveringCollapsed {
                    Text(collapsedRightLabel)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(1)
                        .padding(.trailing, 11)
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHoveringCollapsed = hovering
        }
        .onTapGesture {
            store.expand(tab: store.isRecordingMeeting ? .meetings : .activity)
        }
    }

    private var collapsedRightLabel: String {
        let liveCount = store.activeLiveSessions.count
        if store.isRecordingMeeting {
            return liveCount > 0 ? "REC · \(liveCount)" : "REC"
        }
        if liveCount > 1 {
            return store.overallStatus == .needsAttention ? "\(liveCount) · Input" : "\(liveCount) Run"
        }
        switch store.overallStatus {
        case .working: return "Run"
        case .needsAttention: return "Input"
        case .done: return "Done"
        case .error: return "Err"
        case .idle: return "Vela"
        }
    }

    // MARK: - Compact Alert Toast
    private var compactAlertContent: some View {
        VStack(spacing: 0) {
            // Exact hardware notch clearance
            Color.clear.frame(height: notchHeight)

            if let alert = store.activeAlert {
                let descriptor = store.descriptor(for: alert.adapterId)
                let accent = Color(hex: descriptor?.accentHex ?? "#6EA8FF")

                HStack(spacing: 10) {
                    StatusGlyphView(status: alert.status, accentHex: descriptor?.accentHex, size: 13)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(alert.sourceName)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(accent)

                            if alert.summarizedByAI {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.white.opacity(0.65))
                            }

                            Spacer()
                        }

                        Text(alert.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(alert.message)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(2)
                    }

                    if alert.approvalId != nil {
                        VStack(alignment: .trailing, spacing: 6) {
                            HStack(spacing: 6) {
                                Button {
                                    store.resolveApproval(for: alert, decision: .deny)
                                } label: {
                                    HStack(spacing: 3) {
                                        Text("Deny")
                                            .font(.system(size: 10.5, weight: .semibold))
                                        Text("⌘⌫")
                                            .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                                            .opacity(0.75)
                                    }
                                    .foregroundStyle(Color(hex: "#FCA5A5"))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(Color(hex: "#EF4444").opacity(0.18), in: Capsule())
                                    .overlay(Capsule().strokeBorder(Color(hex: "#EF4444").opacity(0.4), lineWidth: 0.75))
                                }
                                .buttonStyle(.plain)

                                Button {
                                    store.resolveApproval(for: alert, decision: .allow)
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 9, weight: .bold))
                                        Text("Allow")
                                            .font(.system(size: 10.5, weight: .semibold))
                                        Text("⌘↩")
                                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                                            .opacity(0.65)
                                    }
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color(hex: "#34D399"), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }

                            HStack(spacing: 10) {
                                Button {
                                    store.focusSource(of: alert)
                                } label: {
                                    Text("Terminal")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                                .buttonStyle(.plain)

                                Button {
                                    store.dismissActiveAlert()
                                } label: {
                                    Text("Dismiss")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.45))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else {
                        VStack(spacing: 5) {
                            Button {
                                store.focusSource(of: alert)
                            } label: {
                                Text(alert.actionURL != nil ? "Open" : "Focus")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Color.white, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                store.dismissActiveAlert()
                            } label: {
                                Text("Dismiss")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.48))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, (alert.commandPreview != nil && isHoveringAlert) ? 6 : 12)
                .contentShape(Rectangle())
                .onHover { hovering in
                    withAnimation(.snappy(duration: 0.2)) {
                        isHoveringAlert = hovering
                    }
                }
                .onTapGesture {
                    store.expand(tab: .activity)
                }

                if let cmd = alert.commandPreview, !cmd.isEmpty, isHoveringAlert {
                    Text(cmd)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color(hex: "#E2E8F0"))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    // MARK: - Expanded Hub (True Notch-Wing Header)
    private var expandedHubContent: some View {
        VStack(spacing: 10) {
            // Top bar wraps cleanly AROUND the physical MacBook Pro notch:
            // [Left Wing: Vela]  |  [Physical Camera Notch]  |  [Right Wing: Display + DND + Shortcut]
            HStack(spacing: 0) {
                // Left Wing
                HStack(spacing: 7) {
                    StatusGlyphView(status: store.overallStatus, size: 10)
                    Text("Vela")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.94))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 16)

                // Exact Physical Camera Dead-Zone (keeps everything clear of the hardware notch!)
                if hasHardwareNotch {
                    Color.clear
                        .frame(width: notchWidth + 14)
                }

                // Right Wing
                HStack(spacing: 6) {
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

                    Button {
                        store.isDoNotDisturb.toggle()
                    } label: {
                        Image(systemName: store.isDoNotDisturb ? "bell.slash.fill" : "bell.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(store.isDoNotDisturb ? Color(hex: "#FBBF24") : .white.opacity(0.6))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.08), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(store.isDoNotDisturb ? "Resume Alerts" : "Pause Alerts (Do Not Disturb)")

                    Button {
                        store.hideNotch()
                    } label: {
                        Image(systemName: "eye.slash.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.58))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.08), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Hide Notch (Vela stays running in Menu Bar)")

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
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 14)
            }
            .frame(height: notchHeight)

            // Prominent top update banner whenever a newer GitHub Release is available
            if let update = store.updateInfo, store.shouldShowUpdateBanner {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(hex: "#34D399"))
                    Text("New version available: Vela v\(update.latestVersion)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                    Spacer()
                    Button {
                        store.openEventURL(update.downloadURL)
                    } label: {
                        Text("Update")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color(hex: "#34D399"), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)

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
                        withAnimation(.snappy(duration: 0.2)) {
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

            // Segmented Pill Navigation (Clean / Clip / Ports / Notes tabs appear dynamically when installed)
            let isDenseTabs = store.visibleTabs.count >= 6
            HStack(spacing: isDenseTabs ? 3 : 4) {
                ForEach(store.visibleTabs) { tab in
                    let isSelected = store.selectedTab == tab
                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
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
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .padding(.horizontal, isDenseTabs ? 4 : 6)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(isSelected ? Color.white.opacity(0.14) : Color.white.opacity(0.001))
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.white.opacity(0.05))
            )
            .padding(.horizontal, 14)

            // Active Tab Content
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
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
    }
}
