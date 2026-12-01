import AppKit
import SwiftUI
import VelaCore

struct ActivityTabView: View {
    let store: VelaStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var displayedItems: [GroupedEvent] {
        // Show each active/recent chat session cleanly without duplicate spam
        if !store.orderedSessions.isEmpty {
            return store.orderedSessions.prefix(12).map { GroupedEvent(event: $0, count: 1) }
        }
        // History feed: consecutive repeats from the same session collapse into one "×N" row.
        return Array(EventGrouping.group(Array(store.events.prefix(30))).prefix(12))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.isFocusPluginInstalled {
                focusTimerStrip
            }

            if store.isGitPluginInstalled {
                gitPRStrip
            }

            if displayedItems.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 6) {
                        ForEach(displayedItems) { group in
                            let event = group.event
                            EventRowCard(
                                event: event,
                                repeatCount: group.count,
                                onSnooze: { store.snoozeAlerts(for: event) },
                                descriptor: store.descriptor(for: event.adapterId),
                                isHandoffEnabled: store.isHandoffPluginInstalled,
                                availableTargets: store.availableHandoffTargets,
                                defaultWorkspacePath: event.workspacePath ?? store.lastWorkspacePath,
                                isRateLimited: store.isRateLimitEvent(event),
                                isActiveHandoff: store.activeHandoffSessionId == event.sessionId,
                                hasPeerWorkingInWorkspace: store.hasActivePeerWorkingInWorkspace(
                                    event.workspacePath ?? store.lastWorkspacePath,
                                    excludingSessionId: event.sessionId
                                ),
                                handoffResult: store.handoffResultsBySessionId[event.sessionId],
                                liveHandoffOutput: store.liveHandoffOutputBySessionId[event.sessionId],
                                onFocus: { store.focusSource(of: event) },
                                onOpenURL: { url in store.openEventURL(url) },
                                onApprove: (event.approvalId != nil && !ApprovalAlertGuard.isStaleApproval(event)) ? { store.resolveApproval(for: event, decision: .allow) } : nil,
                                onDeny: (event.approvalId != nil && !ApprovalAlertGuard.isStaleApproval(event)) ? { store.resolveApproval(for: event, decision: .deny) } : nil,
                                onHandoff: { mode, target, workspaceOverride, customNote in
                                    store.triggerHandoff(
                                        from: event,
                                        mode: mode,
                                        target: target,
                                        workspaceOverride: workspaceOverride,
                                        customInstruction: customNote
                                    )
                                },
                                onCancelHandoff: {
                                    store.cancelActiveHandoff()
                                },
                                onCopyHandoffResult: {
                                    store.copyHandoffResult(for: event.sessionId)
                                },
                                onResumeHandoffInTerminal: {
                                    store.resumeHandoffInTerminal(for: event.sessionId)
                                },
                                onDismiss: {
                                    withAnimation(VelaMotion.snap(reduceMotion, 0.2)) {
                                        store.dismissActivityEvent(event)
                                    }
                                }
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: .infinity)

                HStack {
                    Text(store.activeWorkingCount > 0
                         ? "\(store.activeWorkingCount) active • \(store.orderedSessions.count) chats"
                         : "\(store.adapterDescriptors.count) adapters ready")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                    Spacer()
                    Button("Clear") {
                        withAnimation(VelaMotion.snap(reduceMotion, 0.22)) {
                            store.clearHistory()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                }
                .padding(.top, 2)
            }
        }
    }

    private var focusTimerStrip: some View {
        HStack(spacing: 7) {
            Image(systemName: store.isFocusBreakMode ? "cup.and.saucer.fill" : "timer")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(store.isFocusBreakMode ? Color(hex: "#34D399") : Color(hex: "#FBBF24"))

            Text(store.formattedFocusRemaining)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)

            Text(store.isFocusBreakMode ? "Break" : "Focus")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))

            Spacer(minLength: 4)

            Button {
                store.toggleFocusTimer()
            } label: {
                Text(store.isFocusTimerRunning ? "Pause" : "Start")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(store.isFocusTimerRunning ? Color(hex: "#FBBF24") : Color(hex: "#34D399"), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            Button("25m") {
                store.startFocusTimer(minutes: 25, isBreak: false)
            }
            .buttonStyle(.plain)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white.opacity(0.72))
            .padding(.horizontal, 6.5)
            .padding(.vertical, 3)
            .background(Color.white.opacity(0.08), in: Capsule())

            Button("5m") {
                store.startFocusTimer(minutes: 5, isBreak: true)
            }
            .buttonStyle(.plain)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white.opacity(0.72))
            .padding(.horizontal, 6.5)
            .padding(.vertical, 3)
            .background(Color.white.opacity(0.08), in: Capsule())

            Button {
                store.resetFocusTimer()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .velaA11y(label: "Reset focus timer")
            .help("Reset Focus Timer")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var gitPRStrip: some View {
        HStack(spacing: 6) {
            if store.openPullRequests.isEmpty {
                Image(systemName: "arrow.triangle.pull")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(hex: "#A78BFA"))
                Text(store.isLoadingPullRequests ? "Checking open PRs…" : "No open PRs")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(store.openPullRequests.prefix(5)) { pr in
                            Button {
                                store.openEventURL(pr.url)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: pr.state == .merged ? "arrow.triangle.merge" : "arrow.triangle.pull")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(prColor(for: pr.state))
                                    Text("#\(String(pr.number))")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    Text(pr.title)
                                        .font(.system(size: 10, weight: .medium))
                                        .lineLimit(1)
                                        .frame(maxWidth: 104, alignment: .leading)
                                    if pr.ciState != .none {
                                        Image(systemName: ciSymbol(for: pr.ciState))
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(ciColor(for: pr.ciState))
                                    }
                                }
                                .foregroundStyle(.white.opacity(0.88))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                                .background(Color.white.opacity(0.08), in: Capsule())
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .velaA11y(label: "Pull request \(pr.number): \(pr.title)", value: "\(pr.state.rawValue)\(pr.ciState == .none ? "" : ", CI \(pr.ciState.rawValue)")")
                            .help("\(pr.repoName) #\(pr.number) · \(pr.state.rawValue.capitalized)\(pr.ciState == .none ? "" : " · CI \(pr.ciState.rawValue)")")
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            Button {
                Task { await store.refreshOpenPullRequests() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.5))
            }
            .buttonStyle(.plain)
            .velaA11y(label: "Refresh pull requests")
            .help("Refresh GitHub PRs")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func prColor(for state: GitPRState) -> Color {
        switch state {
        case .open: return Color(hex: "#34D399")
        case .merged: return Color(hex: "#A78BFA")
        case .draft: return Color.white.opacity(0.45)
        case .closed: return Color(hex: "#F87171")
        }
    }

    private func ciSymbol(for state: GitCICheckState) -> String {
        switch state {
        case .passing: return "checkmark.circle.fill"
        case .failing: return "xmark.circle.fill"
        case .pending: return "clock.fill"
        case .none: return ""
        }
    }

    private func ciColor(for state: GitCICheckState) -> Color {
        switch state {
        case .passing: return Color(hex: "#34D399")
        case .failing: return Color(hex: "#F87171")
        case .pending: return Color(hex: "#FBBF24")
        case .none: return .clear
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(store.adapterDescriptors.prefix(4)) { adapter in
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Color(hex: adapter.accentHex))
                            .frame(width: 5, height: 5)
                        Text(adapter.displayName)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.06), in: Capsule())
                }
            }

            Text("Listening on localhost:7878")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))

            Text("Alerts from Claude Code, Antigravity, Codex, or any adapter appear here.")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.45))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)

            HStack(spacing: 8) {
                Button {
                    store.sendDemoAlert()
                } label: {
                    Label("Try Demo Alert", systemImage: "bell.badge")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(hex: "#6EA8FF"))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(hex: "#6EA8FF").opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    store.startOnboardingTour()
                } label: {
                    Label("Quick Guide", systemImage: "book.pages")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }
}

private struct EventRowCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let event: AgentEvent
    var repeatCount: Int = 1
    var onSnooze: (() -> Void)? = nil
    let descriptor: AdapterDescriptor?
    let isHandoffEnabled: Bool
    let availableTargets: [HandoffTarget]
    let defaultWorkspacePath: String?
    let isRateLimited: Bool
    let isActiveHandoff: Bool
    let hasPeerWorkingInWorkspace: Bool
    let handoffResult: HandoffDispatchResult?
    let liveHandoffOutput: String?
    let onFocus: () -> Void
    let onOpenURL: (URL) -> Void
    let onApprove: (() -> Void)?
    let onDeny: (() -> Void)?
    let onHandoff: (HandoffMode, HandoffTarget, String?, String?) -> Void
    let onCancelHandoff: () -> Void
    let onCopyHandoffResult: () -> Void
    let onResumeHandoffInTerminal: () -> Void
    let onDismiss: () -> Void

    @State private var isHovered = false
    @State private var isShowingHandoffPicker = false
    @State private var selectedHandoffMode: HandoffMode = .verify
    @State private var selectedWorkspaceOverride: String? = nil
    @State private var customHandoffNote: String = ""
    @State private var isShowingFullResult = false
    @State private var didCopyResult = false

    private var accentColor: Color {
        Color(hex: descriptor?.accentHex ?? "#6EA8FF")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            headerRow
            if isActiveHandoff, let live = liveHandoffOutput, !live.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    Text(live)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color(hex: "#93C5FD").opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 84)
                .padding(6)
                .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            if let result = handoffResult, !result.isInteractiveLaunch {
                handoffOutputSection(result)
            }
            if isHandoffEnabled && isShowingHandoffPicker {
                handoffPickerSection
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.white.opacity(isHovered ? 0.09 : 0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.white.opacity(isHovered ? 0.14 : 0.06), lineWidth: 0.75)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .velaA11y(label: "\(event.sourceName), \(event.status.displayLabel): \(event.title)", hint: "Opens \(event.sourceName)", value: event.message, button: true, children: .contain)
        .onTapGesture {
            if !isShowingHandoffPicker && !isShowingFullResult {
                if let result = handoffResult, !result.isInteractiveLaunch, result.target.isCLI {
                    onResumeHandoffInTerminal()
                } else {
                    onFocus()
                }
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 10) {
            StatusGlyphView(status: event.status, accentHex: descriptor?.accentHex, size: 12)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(event.sourceName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(accentColor)

                    if event.summarizedByAI {
                        Image(systemName: "sparkles")
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.6))
                    }

                    if let tokenBadge = event.tokenUsage?.formattedBadge {
                        Text(tokenBadge)
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.62))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.white.opacity(0.07), in: Capsule())
                    }

                    Spacer()

                    if repeatCount > 1 {
                        Text("×\(repeatCount)")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.7))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.white.opacity(0.1), in: Capsule())
                    }

                    if event.status == .working, let start = event.startedAt {
                        // Minute granularity: a 30 s tick is plenty, and the row only exists while the Activity tab is visible.
                        TimelineView(.periodic(from: .now, by: DisplayActivity.shared.isLive ? 30 : 3600)) { ctx in
                            Text("working · \(ElapsedFormat.compact(ctx.date.timeIntervalSince(start)))")
                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color(hex: "#6EA8FF"))
                        }
                    } else {
                        Text(event.timestamp, style: .relative)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.38))
                    }
                }

                Text(event.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(1)

                Text(event.message)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(1)
            }

            trailingActionControls
        }
    }

    @ViewBuilder
    private var trailingActionControls: some View {
        if let onApprove, let onDeny {
            HStack(spacing: 5) {
                Button {
                    VelaHaptics.decision()
                    onDeny()
                } label: {
                    Text("Deny")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(hex: "#FCA5A5"))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(hex: "#EF4444").opacity(0.18), in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    VelaHaptics.decision()
                    onApprove()
                } label: {
                    Text("Allow")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color(hex: "#34D399"), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        } else if isActiveHandoff {
            Button {
                onCancelHandoff()
            } label: {
                Text("Cancel")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(hex: "#FCA5A5"))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(hex: "#EF4444").opacity(0.18), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        } else {
            HStack(spacing: 5) {
                if isHandoffEnabled && event.status != .working {
                    let pillFG: Color = isRateLimited
                        ? Color(hex: "#FBBF24")
                        : (isShowingHandoffPicker ? Color(hex: "#6EA8FF") : .white.opacity(0.76))
                    let pillBG: Color = isRateLimited
                        ? Color(hex: "#FBBF24").opacity(0.16)
                        : (isShowingHandoffPicker ? Color(hex: "#6EA8FF").opacity(0.18) : Color.white.opacity(0.08))
                    Button {
                        withAnimation(VelaMotion.snap(reduceMotion, 0.2)) {
                            if isRateLimited {
                                selectedHandoffMode = .continueWork
                            }
                            isShowingHandoffPicker.toggle()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.triangle.swap")
                                .font(.system(size: 9, weight: .semibold))
                            Text(isRateLimited ? "Continue ↗" : "Hand Off")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(pillFG)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(pillBG, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Hand off context (Verify, Explain, or Continue) to another AI agent")
                }

                if let url = event.actionURL {
                    Button {
                        onOpenURL(url)
                    } label: {
                        Image(systemName: "arrow.up.right.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                    .help("Open \(url.absoluteString)")
                }

                if isHovered && event.status != .working {
                    if event.approvalId == nil {
                        if let onSnooze {
                            Button { onSnooze() } label: {
                                Image(systemName: "moon.zzz.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.white.opacity(0.6))
                                    .frame(width: 18, height: 18)
                                    .background(Color.white.opacity(0.08), in: Circle())
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help("Snooze alerts from this session for 10 min")
                            .velaA11y(label: "Snooze alerts for 10 minutes")
                        }
                    }
                    Button {
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.48))
                            .frame(width: 18, height: 18)
                            .background(Color.white.opacity(0.08), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .velaA11y(label: "Dismiss")
                    .help("Dismiss card")
                    .transition(.opacity)
                }
            }
        }
    }

    private func handoffOutputSection(_ result: HandoffDispatchResult) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(VelaMotion.snap(reduceMotion, 0.2)) {
                        isShowingFullResult.toggle()
                    }
                } label: {
                    Label(
                        isShowingFullResult ? "Hide Output" : "View Full Output",
                        systemImage: isShowingFullResult ? "chevron.up" : "chevron.down"
                    )
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color(hex: "#6EA8FF"))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                if result.target.isCLI {
                    Button {
                        onResumeHandoffInTerminal()
                    } label: {
                        Label(
                            (result.targetSessionId != nil || result.target == .codex) ? "Resume in \(result.target.displayName) ↗" : "Open \(result.target.displayName) ↗",
                            systemImage: "terminal"
                        )
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color(hex: "#34D399"))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color(hex: "#34D399").opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Resume this exact conversation interactively in Terminal")
                }

                Button {
                    onCopyHandoffResult()
                    didCopyResult = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        didCopyResult = false
                    }
                } label: {
                    Label(didCopyResult ? "Copied" : "Copy", systemImage: didCopyResult ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(didCopyResult ? Color(hex: "#34D399") : .white.opacity(0.65))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if isShowingFullResult {
                ScrollView(.vertical, showsIndicators: true) {
                    Text(result.output)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.86))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 130)
                .padding(7)
                .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        }
        .padding(.top, 2)
    }

    private var handoffPickerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                ForEach(HandoffMode.allCases) { mode in
                    let active = selectedHandoffMode == mode
                    Button {
                        selectedHandoffMode = mode
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: mode.sfSymbol)
                                .font(.system(size: 9))
                            Text(mode.displayName)
                                .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                        }
                        .foregroundStyle(active ? .white : .white.opacity(0.62))
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 3.5)
                        .background(
                            active ? Color(hex: "#6EA8FF").opacity(0.24) : Color.white.opacity(0.06),
                            in: Capsule()
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
                Text(selectedHandoffMode.isReadOnly ? "Read-only" : "Interactive")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.4))
            }

            if selectedHandoffMode == .continueWork && hasPeerWorkingInWorkspace {
                Text("⚠ Another agent is still working in this repo — finish or pause it before editing.")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Color(hex: "#FBBF24"))
            }

            // Repo / Workspace selector + optional steering note
            HStack(spacing: 6) {
                let activePath = selectedWorkspaceOverride ?? defaultWorkspacePath
                let folderLabel = activePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Auto / Pick Repo…"
                Button {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = false
                    panel.prompt = "Select Repo"
                    if let activePath {
                        panel.directoryURL = URL(fileURLWithPath: activePath)
                    }
                    if panel.runModal() == .OK, let url = panel.url {
                        selectedWorkspaceOverride = url.path
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(activePath != nil ? Color(hex: "#6EA8FF") : Color(hex: "#FBBF24"))
                        Text(folderLabel)
                            .font(.system(size: 9.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white.opacity(0.82))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(Color.white.opacity(0.08), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(activePath ?? "Auto-detects repo from transcript, or click to pick a folder")

                TextField("Optional focus (e.g. check edge cases)…", text: $customHandoffNote)
                    .textFieldStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            if availableTargets.isEmpty {
                Text("No target CLIs (claude, codex, opencode) or apps (Antigravity, Cursor) detected.")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.5))
            } else {
                HStack(spacing: 5) {
                    Text("Send to:")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                    ForEach(availableTargets) { target in
                        Button {
                            let note = customHandoffNote.trimmingCharacters(in: .whitespacesAndNewlines)
                            isShowingHandoffPicker = false
                            customHandoffNote = ""
                            onHandoff(selectedHandoffMode, target, selectedWorkspaceOverride, note.isEmpty ? nil : note)
                        } label: {
                            HStack(spacing: 3.5) {
                                Circle()
                                    .fill(Color(hex: target.accentHex))
                                    .frame(width: 5, height: 5)
                                Text(target.displayName)
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 3.5)
                            .background(Color.white.opacity(0.09), in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(8)
        .background(Color.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
        )
    }
}
