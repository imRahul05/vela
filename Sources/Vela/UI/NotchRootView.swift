import SwiftUI
import VelaCore

struct NotchRootView: View {
    @Bindable var store: VelaStore
    let displayManager: DisplayManager
    let shortcutLabel: String
    let onOpenDetailedCleaner: () -> Void
    /// Reports the visible (clickable) rects, centred horizontally at the top of the fixed-size panel.
    let onInteractiveRegionsChange: ([NotchInteractiveRegion]) -> Void

    /// The panel never resizes: it is sized once for the largest state (hub at max width/height, plus
    /// room for shadows) and SwiftUI animates everything inside it. 880/640 are the clamps in
    /// `expandedWidth`/`expandedHeight`; +12 for the concave ears, +48 / +30 for shadow & spring overshoot.
    static let maxHubWidth: CGFloat = 880
    static let maxHubHeight: CGFloat = 640
    static let panelSize = CGSize(width: maxHubWidth + 12 + 48, height: maxHubHeight + 6 + 30)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHoveringCollapsed = false
    /// Set after the pointer rests on the collapsed notch for ~350 ms (see `.task(id: isHoveringCollapsed)`).
    @State private var peekReady = false
    @State private var isHoveringAlert = false
    /// Compact approval style: the user tapped the pill to read the full request (keeps `.compactAlert` mode so ⌘↩ / ⌘⌫ still work).
    @State private var approvalDetailsOpen = false
    @State private var isHoveringResizeHandle = false
    @State private var liveDragWidthDelta: CGFloat = 0
    @State private var liveDragHeightDelta: CGFloat = 0
    @State private var nowPlayingVisuals = NowPlayingVisuals()
    @State private var musicPausedTooLong = false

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
        store.overallStatus != .idle || store.isRecordingMeeting || store.isFocusTimerRunning || store.showsThunderBurst
    }

    private var isShowingChargingDropDown: Bool {
        store.displayMode == .collapsed && store.showsThunderBurst && !store.dictationPhase.isActive
    }

    private var isShowingDictationDropDown: Bool {
        store.displayMode == .collapsed && store.dictationPhase.isActive
    }

    // MARK: Now Playing (lowest-priority collapsed content)

    /// Anything that already owns the collapsed wings or the drop-downs; music yields to all of it.
    /// Only content that owns the right wing (or the whole notch) displaces music. Working/idle agent sessions
    /// coexist with music: agent badges keep the left wing and music moves to the right wing.
    private var isBubbleStyle: Bool { store.nowPlayingStyle == .bubble }

    private var hasHigherPriorityCollapsedContent: Bool {
        // The bubble lives outside the notch, so badges, timers and recordings never displace it.
        if isBubbleStyle { return store.dictationPhase.isActive || store.showsThunderBurst }
        return store.dictationPhase.isActive || store.showsThunderBurst || store.isRecordingMeeting || store.isFocusTimerRunning
    }

    private var agentsVisibleInWings: Bool {
        hasActiveStatus || !store.activeLiveSessions.isEmpty
    }

    /// While agent badges occupy the left wing, music is forced into the right wing.
    private var effectiveMusicLayout: NowPlayingWingLayout {
        agentsVisibleInWings ? .rightOnly : store.nowPlayingWingLayout
    }

    private var isMusicAvailable: Bool {
        store.displayMode == .collapsed && NowPlayingPresentation.isAvailable(
            installed: store.isNowPlayingPluginInstalled,
            hasInfo: store.nowPlaying != nil,
            higherPriorityActive: hasHigherPriorityCollapsedContent
        )
    }

    private var showsMusicWings: Bool {
        !isBubbleStyle && NowPlayingPresentation.showsWings(available: isMusicAvailable, pausedLongerThanGrace: musicPausedTooLong)
    }

    // MARK: Separate music bubble

    private var bubbleOnRight: Bool { store.nowPlayingWingLayout != .leftOnly }

    private var showsMusicBubble: Bool {
        isBubbleStyle && NowPlayingBubbleRules.isVisible(
            installed: store.isNowPlayingPluginInstalled,
            hasInfo: store.nowPlaying != nil,
            dictationActive: store.dictationPhase.isActive,
            chargingDropDown: store.showsThunderBurst,
            pausedLongerThanGrace: musicPausedTooLong,
            isCollapsed: store.displayMode == .collapsed,
            isCompactAlert: store.displayMode == .compactAlert,
            fitsBesideNotch: NowPlayingBubbleRules.fits(notchWidth: Double(totalPanelWidth), panelWidth: Double(Self.panelSize.width))
        )
    }

    /// Bubble centre relative to the panel centre line; follows the notch's current width (animated by `morphSpring`).
    private var bubbleCenterOffset: CGFloat {
        CGFloat(NowPlayingBubbleRules.centerOffset(notchWidth: Double(totalPanelWidth), onRight: bubbleOnRight))
    }

    private var bubbleTop: CGFloat { floatingTopOffset + 1 }

    @ViewBuilder
    private var nowPlayingBubbleOverlay: some View {
        if store.nowPlayingStyle == .bubble, let info = store.nowPlaying {
            // Mounted only in bubble style (no ring timer otherwise); always mounted while a track exists so the offset animates from the notch's old edge; hidden = scaled to the notch edge.
            NowPlayingBubbleView(info: info, visuals: nowPlayingVisuals, isShown: showsMusicBubble, edgeShift: bubbleOnRight ? -23 : 23) {
                if store.displayMode == .collapsed && isMusicAvailable { store.isNowPlayingCardOpen.toggle() }
            }
            .offset(x: bubbleCenterOffset, y: bubbleTop)
            .animation(morphSpring, value: bubbleCenterOffset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var showsNowPlayingCard: Bool {
        store.isNowPlayingCardOpen && isMusicAvailable
    }

    /// Identity of the current pause; nil while playing / nothing playing so the 30 s timer is cancelled.
    private var musicPauseTaskID: String? {
        guard store.isNowPlayingPluginInstalled, let info = store.nowPlaying, !info.isPlaying else { return nil }
        return info.title
    }

    private var nowPlayingCardGap: CGFloat { 8 }
    private var nowPlayingCardMargin: CGFloat { 16 }

    private var nowPlayingCardHeight: CGFloat {
        NowPlayingCardView.height(for: store)
    }

    // MARK: Hover peek

    private var pendingApprovalSource: String? {
        guard store.pendingApprovalCount > 0 else { return nil }
        return store.activeAlert?.sourceName ?? store.events.first(where: { $0.approvalId != nil })?.sourceName ?? "Agent"
    }

    private var peekLine: String? {
        let working = store.activeLiveSessions.first(where: { $0.status == .working })
        let music: String? = isMusicAvailable ? store.nowPlaying.map { info in
            info.artist.map { "\(info.title) · \($0)" } ?? info.title
        } : nil
        return HoverPeek.line(
            pendingApprovalSource: pendingApprovalSource,
            workingAgent: working.map { ($0.sourceName, $0.startedAt) },
            nowPlaying: music
        )
    }

    /// Pointer rested on the collapsed notch and there is something worth saying; nothing urgent owns the notch.
    private var isPeeking: Bool {
        peekReady && store.hoverPeekEnabled && store.displayMode == .collapsed
            && !isShowingChargingDropDown && !isShowingDictationDropDown && !store.isRecordingMeeting
            && peekLine != nil
    }

    private var peekWing: CGFloat {
        min(240, max(130, CGFloat(peekLine?.count ?? 0) * 6.4 + 30))
    }

    private var peekContent: some View {
        HStack(spacing: 0) {
            Text(peekLine ?? "")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 14)
                .frame(width: peekWing, alignment: .leading)
            if hasHardwareNotch { Color.clear.frame(width: notchWidth + 12) }
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
    }

    /// One-line spoken summary of the collapsed notch for VoiceOver.
    private var collapsedAccessibilitySummary: String {
        if let src = pendingApprovalSource { return "\(src) needs approval" }
        let working = store.activeWorkingCount
        if working > 0 { return working == 1 ? "1 agent working" : "\(working) agents working" }
        if store.overallStatus == .needsAttention { return "Agent needs input" }
        if store.isRecordingMeeting { return "Recording meeting" }
        if isMusicAvailable, let info = store.nowPlaying {
            return "Now playing \(info.title)" + (info.artist.map { " by \($0)" } ?? "")
        }
        return "Vela notch"
    }

    /// Hover reveal is suppressed while music owns the wings so the notch width stays stable.
    private var revealsHover: Bool { isHoveringCollapsed && !showsMusicWings }

    /// The card stays mounted while a track exists and grows out of the notch's bottom edge when opened
    /// (see `NowPlayingCardView`); it is closed (zero height, invisible, non-interactive) otherwise.
    @ViewBuilder
    private var nowPlayingCardOverlay: some View {
        if store.isNowPlayingPluginInstalled, let info = store.nowPlaying {
            NowPlayingCardView(
                store: store,
                info: info,
                visuals: nowPlayingVisuals,
                isOpen: showsNowPlayingCard,
                startWidth: totalPanelWidth,
                topGap: nowPlayingCardGap,
                reduceMotion: reduceMotion
            )
        }
    }

    /// Visible, clickable areas (everything else in the fixed panel is click-through).
    private var interactiveRegions: [NotchInteractiveRegion] {
        let pad: CGFloat = 6
        var regions = [
            NotchInteractiveRegion(top: 0, width: totalPanelWidth + pad * 2, height: totalPanelHeight + pad)
        ]
        if showsMusicBubble {
            let d = CGFloat(NowPlayingBubbleRules.diameter)
            regions.append(NotchInteractiveRegion(top: bubbleTop, width: d, height: d, centerOffset: bubbleCenterOffset))
        }
        if showsNowPlayingCard {
            regions.append(NotchInteractiveRegion(
                top: totalPanelHeight,
                width: NowPlayingCardView.width + pad * 2,
                height: nowPlayingCardGap + nowPlayingCardHeight + pad
            ))
        }
        return regions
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
    /// and ensures all installed plugin tabs + the `+` plugins button fit on a single crisp line.
    private var baseExpandedWidth: CGFloat {
        let tabCount = store.visibleTabs.count
        let minForTabs: CGFloat = tabCount >= 7 ? 612 : (tabCount == 6 ? 574 : (tabCount == 5 ? 532 : 504))
        return hasHardwareNotch ? max(minForTabs, notchWidth + 306) : max(minForTabs - 16, 468)
    }

    private var expandedWidth: CGFloat {
        let minAllowed = max(440, baseExpandedWidth - 48)
        let maxAllowed: CGFloat = Self.maxHubWidth
        let proposed = baseExpandedWidth + CGFloat(store.notchWidthOffset) + liveDragWidthDelta
        return min(max(proposed, minAllowed), maxAllowed)
    }

    private var baseExpandedHeight: CGFloat {
        let updateExtra: CGFloat = store.shouldShowUpdateBanner ? 38 : 0
        let tourExtra: CGFloat = store.isShowingOnboardingTour ? 88 : 0
        let drawerExtra: CGFloat
        switch store.activeInlineDrawer {
        case .none: drawerExtra = 0
        case .plugins: drawerExtra = 216
        case .appearance: drawerExtra = 214
        }
        let extra = updateExtra + tourExtra + drawerExtra
        switch store.selectedTab {
        case .activity:
            let count = max(store.orderedSessions.count, store.events.count)
            let gitExtra: CGFloat = store.isGitPluginInstalled ? 44 : 0
            let focusExtra: CGFloat = store.isFocusPluginInstalled ? 42 : 0
            if count == 0 {
                return 224 + gitExtra + focusExtra + extra
            }
            return min(388, max(214, 146 + CGFloat(min(count, 3)) * 62) + gitExtra + focusExtra) + extra
        case .browsers:
            return (store.activeTabPeekEnabled ? 236 : 196) + extra
        case .ask:
            return 192 + extra
        case .clipboard:
            return (store.filteredClipboardItems.isEmpty ? 206 : 302) + extra
        case .meetings:
            return ((store.isRecordingMeeting || !store.meetingSegments.isEmpty) ? 286 : 222) + extra
        case .ports:
            return (store.listeningPorts.isEmpty ? 204 : 292) + extra
        case .notes:
            return (store.scratchpadNotes.isEmpty ? 206 : 292) + extra
        case .clean:
            return (store.cleanerResults.isEmpty ? 214 : 308) + extra
        }
    }

    private var expandedHeight: CGFloat {
        let proposed = baseExpandedHeight + CGFloat(store.notchHeightOffset) + liveDragHeightDelta
        return min(max(proposed, 184), Self.maxHubHeight)
    }

    private var isFloatingPill: Bool {
        store.notchShapeStyle == .pill
    }

    private var floatingTopOffset: CGFloat {
        isFloatingPill ? 6 : 0
    }

    /// Slim approval pill: collapsed height, widened symmetrically around the camera.
    private var isCompactApproval: Bool {
        store.displayMode == .compactAlert
            && store.approvalPromptStyle == .compact
            && store.activeAlert?.approvalId != nil
            && !approvalDetailsOpen
    }

    /// Width of each wing beside the camera in the compact approval pill.
    private let compactApprovalWing: CGFloat = 136

    private var compactAlertWidth: CGFloat {
        if isCompactApproval {
            return notchWidth + compactApprovalWing * 2
        }
        if store.activeAlert?.approvalId != nil {
            return max(440, notchWidth + 232)
        }
        return max(396, notchWidth + 190)
    }

    private var compactAlertHeight: CGFloat {
        if isCompactApproval { return notchHeight }
        if let alert = store.activeAlert, alert.approvalId != nil {
            let hasCmd = alert.commandPreview?.isEmpty == false
            return notchHeight + (hasCmd && isHoveringAlert ? 132 : 94)
        }
        return notchHeight + 76
    }

    private var dictationWordCount: Int {
        store.dictationLiveText
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .count
    }

    private var dictationTranscriptHeight: CGFloat {
        switch store.dictationPhase {
        case .listening:
            let count = store.dictationLiveText.count
            if count > 112 { return 72 }
            if count > 52 { return 52 }
            return 34
        case .inserted(let preview, _):
            return preview.count > 52 ? 52 : 34
        default:
            return 34
        }
    }

    private var targetWidth: CGFloat {
        switch store.displayMode {
        case .collapsed:
            if isShowingDictationDropDown {
                return max(notchWidth + 276, 472)
            }
            if isPeeking { return notchWidth + peekWing * 2 }
            if showsMusicWings && !agentsVisibleInWings {
                // Symmetric around the camera: one wing's worth of art + indicator on each side.
                return max(notchWidth + (effectiveMusicLayout == .artAndBars ? 100 : 120), 240)
            }
            if hasActiveStatus || revealsHover || showsMusicWings {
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
                    extraWing = 116
                }
                // Music sharing the right wing with agent badges needs at least art + indicator room.
                return max(notchWidth + max(extraWing, showsMusicWings ? 120 : 0), 312)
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
            if isShowingDictationDropDown {
                return notchHeight + dictationTranscriptHeight + 36
            }
            return isShowingChargingDropDown ? notchHeight + 16 : notchHeight
        case .compactAlert:
            return compactAlertHeight
        case .expandedHub:
            return expandedHeight
        }
    }

    private var bottomCornerRadius: CGFloat {
        switch store.notchShapeStyle {
        case .square:
            switch store.displayMode {
            case .collapsed: return 4
            case .compactAlert: return 6
            case .expandedHub: return 8
            }
        case .pill:
            switch store.displayMode {
            case .collapsed: return 14
            case .compactAlert: return 18
            case .expandedHub: return 20
            }
        case .notch:
            switch store.displayMode {
            case .collapsed: return isShowingDictationDropDown ? 18 : (isShowingChargingDropDown ? 16 : 14)
            case .compactAlert: return 20
            case .expandedHub: return 24
            }
        }
    }

    private var topCornerRadius: CGFloat {
        isFloatingPill ? bottomCornerRadius : 0
    }

    private var notchEarRadius: CGFloat {
        store.notchShapeStyle == .notch ? 6 : 0
    }

    private var ambientRimColor: Color {
        if store.isRecordingMeeting {
            return Color(hex: "#F87171")
        }
        if store.isFocusTimerRunning {
            return store.isFocusBreakMode ? Color(hex: "#34D399") : Color(hex: "#FBBF24")
        }
        if !store.activeLiveSessions.isEmpty, let hex = collapsedLiveBots.first?.accentHex {
            return Color(hex: hex)
        }
        if store.shouldShowUpdateBanner {
            return Color(hex: "#34D399")
        }
        return .white
    }

    private var totalPanelWidth: CGFloat {
        targetWidth + notchEarRadius * 2
    }

    private var totalPanelHeight: CGFloat {
        targetHeight + floatingTopOffset
    }

    private var morphSpring: Animation {
        VelaMotion.morph(reduceMotion: reduceMotion)
    }

    /// Content appears after the shape has started growing and disappears before it shrinks.
    private var contentTransition: AnyTransition {
        if reduceMotion { return .opacity.animation(.easeOut(duration: 0.15)) }
        return .asymmetric(
            insertion: .modifier(active: NotchContentFade(amount: 1), identity: NotchContentFade(amount: 0))
                .animation(.easeOut(duration: 0.24).delay(0.09)),
            removal: .modifier(active: NotchContentFade(amount: 1), identity: NotchContentFade(amount: 0))
                .animation(.easeIn(duration: 0.10))
        )
    }

    private var effectiveBatteryLevel: Int? {
        store.previewBatteryOverride?.level ?? store.powerState.batteryLevel
    }

    private var effectiveIsPluggedIn: Bool {
        store.previewBatteryOverride?.isPluggedIn ?? store.powerState.isPluggedIn
    }

    private var panelShadowColor: Color {
        if store.showsThunderBurst {
            let pct = effectiveBatteryLevel ?? 100
            return BatteryFillTheme.accentColor(for: (!effectiveIsPluggedIn && pct <= 20) ? 14 : pct).opacity(0.28)
        }
        return Color.black.opacity(store.displayMode == .collapsed ? 0.14 : 0.26)
    }

    @ViewBuilder
    private var batteryFillOverlay: some View {
        if isShowingChargingDropDown {
            FullNotchBatteryFillView(
                batteryLevel: effectiveBatteryLevel,
                isPluggedIn: effectiveIsPluggedIn,
                timeToFullMinutes: store.previewBatteryOverride == nil ? store.powerState.timeToFullMinutes : nil,
                notchHeight: notchHeight,
                earInset: notchEarRadius,
                surgeTrigger: store.chargingSurgeCount
            )
            .contentShape(Rectangle())
            .onTapGesture {
                userExpand(tab: store.isRecordingMeeting ? .meetings : .activity)
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private var dictationDropDownOverlay: some View {
        if isShowingDictationDropDown {
            VStack(spacing: 0) {
                // 1. Camera-safe Top Wings (explicit dead-zone keeps buttons 100% clear of physical camera)
                HStack(spacing: 0) {
                    HStack(spacing: 6) {
                        switch store.dictationPhase {
                        case .listening(let engine):
                            MeetingRecWaveView(audioLevel: store.dictationAudioLevel)
                            Text(engine == .neuralSpeech ? "Neural" : "Dictation")
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color(hex: "#6EE7B7"))
                                .lineLimit(1)
                        case .polishing:
                            Image(systemName: "sparkles")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Color(hex: "#A78BFA"))
                            Text("Polishing")
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color(hex: "#C4B5FD"))
                        case .inserted(_, let autoPasted):
                            Image(systemName: autoPasted ? "checkmark.circle.fill" : "doc.on.clipboard.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(autoPasted ? Color(hex: "#34D399") : Color(hex: "#FBBF24"))
                            Text(autoPasted ? "Typed" : "Copied · ⌘V")
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(autoPasted ? Color(hex: "#6EE7B7") : Color(hex: "#FDE68A"))
                        case .error:
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Color(hex: "#F87171"))
                            Text("Dictation")
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color(hex: "#FCA5A5"))
                        case .idle:
                            EmptyView()
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if hasHardwareNotch {
                        Color.clear
                            .frame(width: notchWidth + 14)
                    }

                    HStack(spacing: 6) {
                        Spacer(minLength: 0)
                        if case .listening = store.dictationPhase {
                            Button {
                                store.toggleUniversalDictation()
                            } label: {
                                Text("Done · ⌥D")
                                    .font(.system(size: 10, weight: .bold, design: .rounded))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 8.5)
                                    .padding(.vertical, 3)
                                    .background(Color.white, in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .help("Finish & insert text (⌥D)")

                            Button {
                                store.cancelUniversalDictation()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.65))
                                    .frame(width: 18, height: 18)
                                    .background(Color.white.opacity(0.10), in: Circle())
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help("Cancel dictation")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.horizontal, 14 + notchEarRadius)
                .frame(height: notchHeight)

                // 2. Auto-Growing Multi-Line Live Transcript Area
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 0) {
                            dictationTranscriptText
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id("dictation-tail")
                        }
                        .padding(.horizontal, 16 + notchEarRadius)
                        .padding(.vertical, 6)
                    }
                    .frame(height: dictationTranscriptHeight)
                    .onChange(of: store.dictationLiveText) { _, _ in
                        proxy.scrollTo("dictation-tail", anchor: .bottom)
                    }
                }

                // 3. Dedicated Bottom Action Bar (100% clear of physical camera)
                HStack(spacing: 8) {
                    if store.aiAvailable {
                        Button {
                            store.dictationAIPolishEnabled.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 9.5, weight: .bold))
                                Text(store.dictationAIPolishEnabled ? "AI Polish: On" : "AI Polish: Off")
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            }
                            .foregroundStyle(store.dictationAIPolishEnabled ? Color.black : Color.white.opacity(0.75))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(
                                store.dictationAIPolishEnabled ? Color(hex: "#34D399") : Color.white.opacity(0.10),
                                in: Capsule()
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Toggle on-device Apple Intelligence polish before inserting")
                    } else {
                        Text("On-Device Speech")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.5))
                    }

                    Spacer(minLength: 6)

                    Text(dictationBottomMetaLabel)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.48))
                        .lineLimit(1)
                }
                .padding(.horizontal, 14 + notchEarRadius)
                .frame(height: 36)
                .background(Color.white.opacity(0.035))
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Color.white.opacity(0.09))
                        .frame(height: 0.75)
                }
            }
            .frame(width: totalPanelWidth, height: targetHeight, alignment: .top)
            .background(Color.black)
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private var dictationTranscriptText: some View {
        switch store.dictationPhase {
        case .listening:
            Text(store.dictationLiveText.isEmpty ? "Listening… speak naturally, press ⌥D when done" : store.dictationLiveText)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .lineSpacing(2.5)
                .foregroundStyle(store.dictationLiveText.isEmpty ? .white.opacity(0.45) : .white.opacity(0.95))
                .multilineTextAlignment(.leading)
        case .polishing:
            Text("✦ Refining punctuation & formatting with on-device Apple Intelligence…")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(Color(hex: "#C4B5FD"))
        case .inserted(let preview, let autoPasted):
            Text(autoPasted ? "✓ Typed: “\(preview)”" : "Copied — press ⌘V to paste")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .lineSpacing(2)
                .foregroundStyle(autoPasted ? Color(hex: "#6EE7B7") : Color(hex: "#FDE68A"))
        case .error(let msg):
            Text(msg)
                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                .foregroundStyle(Color(hex: "#FCA5A5"))
        case .idle:
            EmptyView()
        }
    }

    private var dictationBottomMetaLabel: String {
        switch store.dictationPhase {
        case .listening:
            let w = dictationWordCount
            return "\(w) \(w == 1 ? "word" : "words") · On-device"
        case .polishing:
            return "Apple Intelligence"
        case .inserted(_, let autoPasted):
            let mode = store.dictationAIPolishEnabled ? "Polished" : "Raw"
            return autoPasted ? "\(mode) · Auto-pasted" : "\(mode) · Copied"
        case .error:
            return "Check permissions"
        case .idle:
            return ""
        }
    }

    var body: some View {
        let shape = NotchEarShape(
            topEarRadius: notchEarRadius,
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomCornerRadius
        )
        let rimTopOpacity: Double = store.displayMode == .collapsed
            ? (hasActiveStatus ? 0.36 : (isHoveringCollapsed ? 0.18 : 0.06))
            : (hasActiveStatus ? 0.28 : 0.16)

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                switch store.displayMode {
                case .collapsed:
                    // 1. Collapsed micro-wings (ONLY mounted in collapsed mode so 612pt expanded hub never fights panel width)
                    if !isShowingChargingDropDown && !isShowingDictationDropDown {
                        collapsedOverlay
                            .frame(width: targetWidth, height: notchHeight)
                            .transition(contentTransition)
                    }
                case .compactAlert:
                    // 2. Compact toast alert
                    Group {
                        if isCompactApproval {
                            compactApprovalContent
                        } else {
                            compactAlertContent
                        }
                    }
                    .frame(width: compactAlertWidth, alignment: .top)
                    .transition(contentTransition)
                case .expandedHub:
                    // 3. Expanded hub
                    expandedHubContent
                        .frame(width: expandedWidth, height: expandedHeight, alignment: .top)
                        .transition(contentTransition)
                }
            }
            .padding(.horizontal, notchEarRadius)
            .frame(width: totalPanelWidth, height: targetHeight, alignment: .top)
            .background {
                if isFloatingPill {
                    // Detached floating pill: not attached to the hardware notch, so native Liquid Glass (dark-tinted to keep white content legible).
                    Color.clear.glassEffect(.regular.tint(Color.black.opacity(0.55)), in: shape)
                } else {
                    shape.fill(Color.black)
                }
            }
            .overlay(batteryFillOverlay)
            .overlay(dictationDropDownOverlay)
            .clipShape(shape)
            .overlay(
                NotchChargeTrackShape(
                    topEarRadius: notchEarRadius,
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius
                )
                .stroke(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(store.displayMode == .collapsed ? 0.04 : 0.08),
                            ambientRimColor.opacity(rimTopOpacity * 0.72)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    style: StrokeStyle(lineWidth: 0.85, lineCap: .round, lineJoin: .round)
                )
            )
            .overlay(
                ChargingBorderOverlay(
                    topEarRadius: notchEarRadius,
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius,
                    isThunderActive: store.showsThunderBurst,
                    chargeProgress: store.chargingEdgeProgress,
                    batteryLevel: effectiveBatteryLevel
                )
            )
            .overlay(alignment: .bottomTrailing) {
                if store.displayMode == .expandedHub {
                    resizeCornerHandle
                        .padding(.trailing, notchEarRadius)
                }
            }
            .shadow(
                color: panelShadowColor,
                radius: store.displayMode == .collapsed ? (store.showsThunderBurst ? 5 : 3) : 6,
                y: store.displayMode == .collapsed ? 1 : 3
            )
            .padding(.top, floatingTopOffset)
            .animation(liveDragWidthDelta == 0 && liveDragHeightDelta == 0 ? morphSpring : nil, value: store.displayMode)
            .animation(liveDragWidthDelta == 0 && liveDragHeightDelta == 0 ? morphSpring : nil, value: store.selectedTab)
            .animation(morphSpring, value: store.events.count)
            .animation(morphSpring, value: store.notchShapeStyle)
            .animation(morphSpring, value: store.activeInlineDrawer)
            .animation(morphSpring, value: store.isShowingOnboardingTour)
            .animation(morphSpring, value: isShowingChargingDropDown)
            .animation(morphSpring, value: isCompactApproval)
            .animation(morphSpring, value: isShowingDictationDropDown)
            .animation(.easeOut(duration: 0.20), value: dictationTranscriptHeight)
            .animation(.easeOut(duration: 0.20), value: isHoveringCollapsed)
            .animation(.easeOut(duration: 0.20), value: store.overallStatus)
            .animation(.easeOut(duration: 0.20), value: store.activeWorkingCount)
            .animation(.easeInOut(duration: 0.25), value: store.showsThunderBurst)

            nowPlayingCardOverlay

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .top) { nowPlayingBubbleOverlay }
        .task(id: musicPauseTaskID) {
            musicPausedTooLong = false
            guard musicPauseTaskID != nil else { return }
            try? await Task.sleep(for: .seconds(NowPlayingPresentation.pausedHideDelay))
            if !Task.isCancelled { musicPausedTooLong = true }
        }
        .onChange(of: store.nowPlaying?.title, initial: true) { _, _ in nowPlayingVisuals.update(with: store.nowPlaying) }
        .onChange(of: store.nowPlaying?.artworkData?.count) { _, _ in nowPlayingVisuals.update(with: store.nowPlaying) }
        .onChange(of: store.nowPlaying?.sourceBundleID) { _, _ in nowPlayingVisuals.update(with: store.nowPlaying) }
        .onChange(of: isMusicAvailable) { _, available in
            if !available && store.isNowPlayingCardOpen { store.isNowPlayingCardOpen = false }
        }
        .onChange(of: store.activeAlert?.approvalId) { _, _ in approvalDetailsOpen = false }
        .onChange(of: store.displayMode) { _, mode in
            if mode != .compactAlert { approvalDetailsOpen = false }
            peekReady = false
        }
        .onAppear { onInteractiveRegionsChange(interactiveRegions) }
        .onChange(of: interactiveRegions) { _, regions in onInteractiveRegionsChange(regions) }
    }

    // MARK: - Collapsed State
    private var collapsedOverlay: some View {
        Group {
            if isPeeking {
                peekContent
                    .contentShape(Rectangle())
                    .onHover { isHoveringCollapsed = $0 }
                    .onTapGesture { userExpand(tab: store.isRecordingMeeting ? .meetings : .activity) }
                    .velaA11y(label: collapsedAccessibilitySummary, button: true, children: .ignore)
                    .transition(.opacity)
            } else {
                collapsedWings
            }
        }
        .task(id: isHoveringCollapsed) {
            // Armed only while hovering: no timer exists when the pointer is away.
            guard isHoveringCollapsed, store.hoverPeekEnabled else {
                if peekReady { withAnimation(morphSpring) { peekReady = false } }
                return
            }
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { withAnimation(morphSpring) { peekReady = true } }
        }
    }

    private var collapsedWings: some View {
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                if store.isRecordingMeeting {
                    MeetingRecWaveView(audioLevel: max(store.meetingAudioLevel, store.meetingRemoteAudioLevel))
                        .contentShape(Capsule())
                        .onTapGesture {
                            userExpand(tab: .meetings)
                        }
                        .transition(VelaMotion.pop(reduceMotion, scale: 0.8))
                }

                if showsMusicWings && effectiveMusicLayout != .rightOnly, let info = store.nowPlaying {
                    HStack(spacing: 6) {
                        NowPlayingArtView(visuals: nowPlayingVisuals, size: 20, radius: 5)
                        if effectiveMusicLayout == .leftOnly {
                            NowPlayingIndicatorView(indicator: store.nowPlayingIndicator, isPlaying: info.isPlaying, accent: nowPlayingVisuals.accent)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { store.isNowPlayingCardOpen.toggle() }
                    .velaA11y(label: "Now playing \(info.title)\(info.artist.map { " by \($0)" } ?? "")", button: true, children: .ignore)
                    .transition(.opacity)
                }

                if (!store.activeLiveSessions.isEmpty) || (!store.isRecordingMeeting && (hasActiveStatus || revealsHover)) {
                    MultiAgentNotchBotsView(
                        bots: collapsedLiveBots,
                        overflowCount: collapsedOverflowAgents,
                        onTapBot: { _ in
                            userExpand(tab: .activity)
                        }
                    )
                    .transition(.opacity)
                }
                if !(showsMusicWings && effectiveMusicLayout != .rightOnly) { Spacer(minLength: 0) }
            }
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, alignment: .leading)

            // Explicit physical camera notch dead-zone so wings never touch the hardware cutout
            if hasHardwareNotch {
                Color.clear
                    .frame(width: notchWidth + 12)
            }

            HStack(spacing: 0) {
                if !(showsMusicWings && effectiveMusicLayout != .leftOnly) { Spacer(minLength: 0) }
                if store.isRecordingMeeting, let start = store.meetingStartedAt {
                    TimelineView(.periodic(from: .now, by: DisplayActivity.shared.isLive ? 1 : 3600)) { ctx in
                        let sec = max(0, Int(ctx.date.timeIntervalSince(start)))
                        let liveCount = store.activeLiveSessions.count
                        let timerStr = String(format: "%02d:%02d", sec / 60, sec % 60)
                        Text(liveCount > 0 ? "\(timerStr) · \(liveCount)" : timerStr)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color(hex: "#FCA5A5"))
                            .lineLimit(1)
                            .padding(.trailing, 12)
                    }
                } else if store.isFocusTimerRunning {
                    HStack(spacing: 4) {
                        Image(systemName: store.isFocusBreakMode ? "cup.and.saucer.fill" : "timer")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(store.isFocusBreakMode ? Color(hex: "#34D399") : Color(hex: "#FBBF24"))
                        Text(store.formattedFocusRemaining)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(store.isFocusBreakMode ? Color(hex: "#34D399") : Color(hex: "#FBBF24"))
                            .lineLimit(1)
                    }
                    .padding(.trailing, 12)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        userExpand(tab: .activity)
                    }
                } else if isShowingChargingDropDown {
                    let pct = store.powerState.batteryLevel ?? 100
                    Text("\(pct)%")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(pct >= 50 ? Color(hex: "#6EE7B7") : (pct > 20 ? Color(hex: "#FBBF24") : Color(hex: "#F87171")))
                        .fixedSize()
                        .padding(.trailing, 12)
                        .transition(.opacity)
                } else if showsMusicWings, effectiveMusicLayout != .leftOnly, let info = store.nowPlaying {
                    HStack(spacing: 6) {
                        Spacer(minLength: 0)
                        NowPlayingIndicatorView(indicator: store.nowPlayingIndicator, isPlaying: info.isPlaying, accent: nowPlayingVisuals.accent)
                        if effectiveMusicLayout == .rightOnly {
                            NowPlayingArtView(visuals: nowPlayingVisuals, size: 20, radius: 5)
                        }
                    }
                    .padding(.trailing, 12)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .contentShape(Rectangle())
                    .onTapGesture { store.isNowPlayingCardOpen.toggle() }
                    .velaA11y(label: "Now playing \(info.title)\(info.artist.map { " by \($0)" } ?? "")", button: true, children: .ignore)
                    .transition(.opacity)
                } else if hasActiveStatus || revealsHover {
                    Text(collapsedRightLabel)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(1)
                        .padding(.trailing, 12)
                        .transition(VelaMotion.pop(reduceMotion))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHoveringCollapsed = hovering
        }
        .onTapGesture {
            userExpand(tab: store.isRecordingMeeting ? .meetings : .activity)
        }
        .velaA11y(label: collapsedAccessibilitySummary, hint: "Expands the notch", button: true, children: .contain)
    }

    /// User-initiated expand (tap on the notch): haptic + expand. Never used for incoming events.
    private func userExpand(tab: HubTab) {
        VelaHaptics.expandCollapse()
        store.expand(tab: tab)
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

    // MARK: - Compact Approval Pill
    /// `[● Claude Code · 2]  (camera)  [Allow ⌘↩] [Deny]` at hardware-notch height. Shortcuts are handled by `NotchWindowController`.
    private var compactApprovalContent: some View {
        HStack(spacing: 0) {
            if let alert = store.activeAlert {
                let descriptor = store.descriptor(for: alert.adapterId)
                let pending = store.pendingApprovalCount

                // Left wing: tap to read the full request.
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color(hex: descriptor?.accentHex ?? "#F59E0B"))
                        .frame(width: 7, height: 7)
                    Text(pending > 1 ? "\(alert.sourceName) · \(pending)" : alert.sourceName)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.leading, 14)
                .frame(width: compactApprovalWing, alignment: .leading)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { openApprovalDetails() }
                .velaA11y(label: pending > 1 ? "\(alert.sourceName) needs approval, \(pending) pending" : "\(alert.sourceName) needs approval", hint: "Shows the full request", button: true, children: .ignore)

                // Camera dead-zone (also opens details).
                Color.clear
                    .frame(width: notchWidth)
                    .contentShape(Rectangle())
                    .onTapGesture { openApprovalDetails() }

                // Right wing: Allow / Deny pills (or a terminal shortcut once the approval window has closed).
                HStack(spacing: 5) {
                    if ApprovalAlertGuard.isStaleApproval(alert) {
                        Button {
                            store.focusSource(of: alert)
                        } label: {
                            Text("Expired · Open terminal")
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.14), in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .velaA11y(label: "Approval expired", hint: "Opens the terminal to answer there")
                    } else {
                    Button {
                        VelaHaptics.decision(); store.resolveApproval(for: alert, decision: .allow)
                    } label: {
                        HStack(spacing: 3) {
                            Text("Allow")
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            Text("⌘↩")
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .opacity(0.6)
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(hex: "#34D399"), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .velaA11y(label: "Allow", hint: "Command Return")

                    Button {
                        VelaHaptics.decision(); store.resolveApproval(for: alert, decision: .deny)
                    } label: {
                        Text("Deny")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.78))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .velaA11y(label: "Deny", hint: "Command Delete")
                    .help("Deny (⌘⌫)")
                    }
                }
                .padding(.trailing, 10)
                .frame(width: compactApprovalWing, alignment: .trailing)
            }
        }
        .frame(height: notchHeight)
    }

    private func openApprovalDetails() {
        withAnimation(morphSpring) { approvalDetailsOpen = true }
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

                    if alert.approvalId != nil && !ApprovalAlertGuard.isStaleApproval(alert) {
                        VStack(alignment: .trailing, spacing: 6) {
                            HStack(spacing: 6) {
                                Button {
                                    VelaHaptics.decision(); store.resolveApproval(for: alert, decision: .deny)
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
                                .velaA11y(label: "Deny", hint: "Command Delete")

                                Button {
                                    VelaHaptics.decision(); store.resolveApproval(for: alert, decision: .allow)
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
                                .velaA11y(label: "Allow", hint: "Command Return")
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
                                Text(ApprovalAlertGuard.isExpiredNotice(alert) || alert.approvalId != nil ? "Open terminal" : (alert.actionURL != nil ? "Open" : "Focus"))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Color.white, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            HStack(spacing: 10) {
                                Button {
                                    store.snoozeAlerts(for: alert)
                                } label: {
                                    Text("Snooze 10m")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.48))
                                }
                                .buttonStyle(.plain)
                                .velaA11y(label: "Snooze alerts from this session for 10 minutes")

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
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, (alert.commandPreview != nil && isHoveringAlert) ? 6 : 12)
                .contentShape(Rectangle())
                .onHover { hovering in
                    withAnimation(VelaMotion.snap(reduceMotion, 0.2)) {
                        isHoveringAlert = hovering
                    }
                }
                .onTapGesture {
                    userExpand(tab: .activity)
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
                        .transition(VelaMotion.slide(reduceMotion))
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
                        withAnimation(morphSpring) {
                            store.toggleInlineDrawer(.appearance)
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(store.activeInlineDrawer == .appearance ? Color(hex: "#6EA8FF") : .white.opacity(0.62))
                            .frame(width: 24, height: 24)
                            .background(
                                (store.activeInlineDrawer == .appearance ? Color(hex: "#6EA8FF").opacity(0.18) : Color.white.opacity(0.08)),
                                in: Circle()
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .velaA11y(label: "Appearance and settings", value: store.activeInlineDrawer == .appearance ? "Open" : "Closed")
                    .help("Notch Size, Shape & Quick Guide")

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
                    .velaA11y(label: "Do Not Disturb", value: store.isDoNotDisturb ? "On" : "Off")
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
                    .velaA11y(label: "Hide notch")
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

            // First-run interactive 3-step guided tour (replayable anytime from Customize & Guide)
            if store.isShowingOnboardingTour {
                onboardingTourBanner
                    .padding(.horizontal, 14)
            }

            // Prominent top update banner whenever a newer GitHub Release is available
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

            // Segmented Pill Navigation (scrollable when dense/compact) + subtle overflow arrow + pinned `+` Plugins button
            let isDenseTabs = store.visibleTabs.count >= 6
            let hasOverflowTabs = store.visibleTabs.count > 7
            let isAtLastTab = store.selectedTab == store.visibleTabs.last
            HStack(spacing: isDenseTabs ? 3 : 4) {
                ScrollViewReader { tabScrollProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: isDenseTabs ? 3 : 4) {
                            ForEach(store.visibleTabs) { tab in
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

            // Inline Drawers (Plugins or Appearance & Guide) — stay 100% inside the Notch panel
            if store.activeInlineDrawer == .plugins {
                pluginsInlineDrawer
                    .padding(.horizontal, 14)
                    .transition(VelaMotion.slide(reduceMotion))
            } else if store.activeInlineDrawer == .appearance {
                appearanceInlineDrawer
                    .padding(.horizontal, 14)
                    .transition(VelaMotion.slide(reduceMotion))
            }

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
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
    }

    // MARK: - First-Run 3-Step Guided Tour Banner
    private var onboardingTourBanner: some View {
        let step = min(max(store.onboardingStep, 0), 2)
        let titles = [
            "1/3 · Welcome to Your Notch Hub",
            "2/3 · Live AI Agents & Ask Bar",
            "3/3 · Plugins & Custom Notch"
        ]
        let details = [
            "Click the notch or press \(shortcutLabel) anytime. Swipe with 2 fingers or press ⌘1–⌘7 to switch tabs.",
            "Claude Code, Antigravity & Codex appear live with 1-click Allow/Deny. Use Ask for on-device Apple Intelligence.",
            "Click + in the tab bar to toggle Meeting Transcriber, Clipboard & more — or click the sliders / drag the bottom-right corner to resize."
        ]

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(hex: "#6EA8FF"))
                Text(titles[step])
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    withAnimation(morphSpring) {
                        store.completeOnboardingTour()
                    }
                } label: {
                    Text("Skip")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Text(details[step])
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.74))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                if step == 1 {
                    Button {
                        store.sendDemoAlert()
                    } label: {
                        Label("Try Demo Alert", systemImage: "bell.badge")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(hex: "#6EA8FF"))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color(hex: "#6EA8FF").opacity(0.16), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                } else if step == 2 {
                    Button {
                        withAnimation(morphSpring) {
                            store.activeInlineDrawer = .plugins
                        }
                    } label: {
                        Label("Open Plugins", systemImage: "plus.circle")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(hex: "#34D399"))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color(hex: "#34D399").opacity(0.16), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { idx in
                        Circle()
                            .fill(idx == step ? Color(hex: "#6EA8FF") : Color.white.opacity(0.22))
                            .frame(width: 5, height: 5)
                    }
                }

                Button {
                    withAnimation(morphSpring) {
                        store.advanceOnboardingTour()
                    }
                } label: {
                    Text(step < 2 ? "Next →" : "Done")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3.5)
                        .background(Color(hex: "#6EA8FF"), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(Color(hex: "#6EA8FF").opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color(hex: "#6EA8FF").opacity(0.32), lineWidth: 0.75)
        )
    }

    // MARK: - Inline Plugins Manager Drawer (`+` Button)
    private var pluginsInlineDrawer: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label("Opt-In Plugins (\(store.installedPlugins.count)/\(BuiltInPluginTemplates.allTemplates.count))", systemImage: "puzzlepiece.extension.fill")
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

    // MARK: - Inline Appearance & Quick Guide Drawer (`slider.horizontal.3` Button)
    private var appearanceInlineDrawer: some View {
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
            HStack(spacing: 6) {
                Text("Shape")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(width: 42, alignment: .leading)
                ForEach(NotchShapeStyle.allCases) { style in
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
                Spacer(minLength: 0)
            }

            // Size Row
            HStack(spacing: 6) {
                Text("Size")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(width: 42, alignment: .leading)
                ForEach(NotchSizePreset.allCases) { preset in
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

            // Feedback toggles
            HStack(spacing: 6) {
                Text("Feel")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(width: 42, alignment: .leading)
                feelToggle("Haptic Feedback", symbol: "hand.tap", isOn: store.hapticsEnabled) {
                    store.hapticsEnabled.toggle()
                    if store.hapticsEnabled { VelaHaptics.tabSwitch() }
                }
                feelToggle("Hover Peek", symbol: "eye", isOn: store.hoverPeekEnabled) {
                    store.hoverPeekEnabled.toggle()
                }
                Spacer(minLength: 0)
            }

            Text("Tip: Drag the bottom-right corner of the notch to resize freely • Double-click grip to reset.")
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(0.45))

            // Quick Guide Actions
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
        .padding(10)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 0.75)
        )
    }

    private func feelToggle(_ title: String, symbol: String, isOn: Bool, action: @escaping () -> Void) -> some View {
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
            .background(isOn ? Color(hex: "#6EA8FF").opacity(0.24) : Color.white.opacity(0.06), in: Capsule())
            .overlay(Capsule().strokeBorder(isOn ? Color(hex: "#6EA8FF").opacity(0.55) : Color.clear, lineWidth: 0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .velaA11y(label: title, value: isOn ? "On" : "Off")
    }

    // MARK: - Live Bottom-Right Drag-to-Resize Handle
    private var resizeCornerHandle: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.white.opacity(0.001)
                .frame(width: 24, height: 24)
            Path { path in
                path.move(to: CGPoint(x: 10, y: 17))
                path.addLine(to: CGPoint(x: 17, y: 10))
                path.move(to: CGPoint(x: 14, y: 17))
                path.addLine(to: CGPoint(x: 17, y: 14))
            }
            .stroke(
                Color.white.opacity(isHoveringResizeHandle || liveDragWidthDelta != 0 || liveDragHeightDelta != 0 ? 0.72 : 0.24),
                style: StrokeStyle(lineWidth: 1.4, lineCap: .round)
            )
            .frame(width: 20, height: 20)
            .padding(4)
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHoveringResizeHandle = hovering
        }
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    liveDragWidthDelta = value.translation.width * 2
                    liveDragHeightDelta = value.translation.height
                }
                .onEnded { value in
                    store.adjustNotchSize(
                        widthDelta: Double(value.translation.width * 2),
                        heightDelta: Double(value.translation.height)
                    )
                    liveDragWidthDelta = 0
                    liveDragHeightDelta = 0
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(morphSpring) {
                store.resetNotchSize()
            }
        }
        .help("Drag to resize Notch • Double-click to reset")
    }
}

/// Custom hardware-inspired Notch shape with smooth outward-flaring concave top ears
/// for `.notch` style, cleanly falling back to `UnevenRoundedRectangle` for `.square` and `.pill`.
private struct NotchEarShape: InsettableShape {
    let topEarRadius: CGFloat
    let topCornerRadius: CGFloat
    let bottomCornerRadius: CGFloat
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> some InsettableShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        guard topEarRadius > 0, r.width > topEarRadius * 2 + 12, r.height > topEarRadius + 8 else {
            return UnevenRoundedRectangle(
                topLeadingRadius: max(0, topCornerRadius - insetAmount),
                bottomLeadingRadius: max(0, bottomCornerRadius - insetAmount),
                bottomTrailingRadius: max(0, bottomCornerRadius - insetAmount),
                topTrailingRadius: max(0, topCornerRadius - insetAmount),
                style: .continuous
            ).path(in: r)
        }

        let ear = min(topEarRadius, r.height * 0.35)
        let br = min(bottomCornerRadius, min((r.width - ear * 2) * 0.45, r.height - ear))

        var p = Path()
        // Top-left outward flare
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(
            to: CGPoint(x: r.minX + ear, y: r.minY + ear),
            control: CGPoint(x: r.minX + ear, y: r.minY)
        )
        // Left vertical edge -> bottom-left rounded corner
        p.addLine(to: CGPoint(x: r.minX + ear, y: r.maxY - br))
        p.addQuadCurve(
            to: CGPoint(x: r.minX + ear + br, y: r.maxY),
            control: CGPoint(x: r.minX + ear, y: r.maxY)
        )
        // Bottom edge -> bottom-right rounded corner
        p.addLine(to: CGPoint(x: r.maxX - ear - br, y: r.maxY))
        p.addQuadCurve(
            to: CGPoint(x: r.maxX - ear, y: r.maxY - br),
            control: CGPoint(x: r.maxX - ear, y: r.maxY)
        )
        // Right vertical edge -> top-right outward flare
        p.addLine(to: CGPoint(x: r.maxX - ear, y: r.minY + ear))
        p.addQuadCurve(
            to: CGPoint(x: r.maxX, y: r.minY),
            control: CGPoint(x: r.maxX - ear, y: r.minY)
        )
        p.closeSubpath()
        return p
    }
}


/// A clickable rect centred horizontally at the top of the fixed panel (`top` measured downward from the panel's top edge).
struct NotchInteractiveRegion: Equatable {
    var top: CGFloat
    var width: CGFloat
    var height: CGFloat
    /// Horizontal shift of the rect's centre from the panel's centre line (used by the music bubble).
    var centerOffset: CGFloat = 0
}

/// Cross-fade used for notch content: opacity plus a slight blur/scale so content never pops.
struct NotchContentFade: ViewModifier {
    /// 0 = fully shown, 1 = fully hidden.
    var amount: Double

    func body(content: Content) -> some View {
        content
            .opacity(1 - amount)
            .scaleEffect(1 - 0.04 * amount, anchor: .top)
            .blur(radius: 4 * amount)
    }
}
