import SwiftUI
import VelaCore

struct ActivityTabView: View {
    let store: VelaStore

    private var displayedItems: [AgentEvent] {
        // Show each active/recent chat session cleanly without duplicate spam
        if !store.orderedSessions.isEmpty {
            return Array(store.orderedSessions.prefix(12))
        }
        return Array(store.events.prefix(12))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.isGitPluginInstalled {
                gitPRStrip
            }

            if displayedItems.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 6) {
                        ForEach(displayedItems) { event in
                            EventRowCard(
                                event: event,
                                descriptor: store.descriptor(for: event.adapterId),
                                onFocus: { store.focusSource(of: event) },
                                onOpenURL: { url in store.openEventURL(url) },
                                onApprove: event.approvalId != nil ? { store.resolveApproval(for: event, decision: .allow) } : nil,
                                onDeny: event.approvalId != nil ? { store.resolveApproval(for: event, decision: .deny) } : nil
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
                        withAnimation(.snappy(duration: 0.22)) {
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

    private var gitPRStrip: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.pull")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(hex: "#A78BFA"))

            if store.openPullRequests.isEmpty {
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
    let event: AgentEvent
    let descriptor: AdapterDescriptor?
    let onFocus: () -> Void
    let onOpenURL: (URL) -> Void
    let onApprove: (() -> Void)?
    let onDeny: (() -> Void)?

    @State private var isHovered = false

    private var accentColor: Color {
        Color(hex: descriptor?.accentHex ?? "#6EA8FF")
    }

    var body: some View {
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

                    if event.status == .working, let start = event.startedAt {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            let elapsed = max(0, Int(ctx.date.timeIntervalSince(start)))
                            Text(String(format: "%02d:%02d", elapsed / 60, elapsed % 60))
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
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

            if let onApprove, let onDeny {
                HStack(spacing: 5) {
                    Button {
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
            } else if let url = event.actionURL {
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
        .onTapGesture(perform: onFocus)
    }
}
