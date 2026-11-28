import AppKit
import SwiftUI
import VelaCore

@MainActor
enum SnapshotRenderer {
    static func renderAll(to directoryURL: URL) {
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let displayManager = DisplayManager()

        // 1. Approval Banner (with Allow ⌘↩ / Deny ⌘⌫ + command preview)
        let approvalStore = VelaStore(
            integrationManager: IntegrationManager(integrations: []),
            pluginManager: PluginManager(pluginsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        )
        approvalStore.isDoNotDisturb = true
        let approvalEvent = AgentEvent(
            sessionId: "claude:demo",
            adapterId: "claude-code",
            sourceName: "Claude Code",
            status: .needsAttention,
            title: "Approve Bash?",
            message: "Push branch feat/v1-1-power-suite to origin",
            commandPreview: "git push origin feat/v1-1-power-suite",
            priority: .urgent,
            tokenUsage: TokenUsage(inputTokens: 9200, outputTokens: 3200, costUSD: 0.04),
            approvalId: UUID()
        )
        approvalStore.displayMode = .compactAlert
        approvalStore.seedPreviewState(activeAlert: approvalEvent, sessions: [approvalEvent])

        renderView(
            NotchRootView(
                store: approvalStore,
                displayManager: displayManager,
                shortcutLabel: "⌃⌥Space",
                onOpenDetailedCleaner: {},
                onPreferredSizeChange: { _ in }
            )
            .frame(width: 480, height: 150)
            .padding(20)
            .background(Color(hex: "#0D1117")),
            to: directoryURL.appendingPathComponent("approval-banner.png")
        )

        // 2. Expanded Activity Hub (live timer, token badge, multi-agent sessions, Git PR strip)
        let hubStore = VelaStore(
            integrationManager: IntegrationManager(integrations: []),
            pluginManager: PluginManager(pluginsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        )
        hubStore.isDoNotDisturb = true
        let now = Date()
        let s1 = AgentEvent(
            sessionId: "claude:1",
            adapterId: "claude-code",
            sourceName: "Claude Code",
            status: .working,
            title: "Refactoring API handlers",
            message: "Running Swift 6 concurrency checks",
            timestamp: now,
            startedAt: now.addingTimeInterval(-104),
            tokenUsage: TokenUsage(inputTokens: 9200, outputTokens: 3200, costUSD: 0.04)
        )
        let s2 = AgentEvent(
            sessionId: "antigravity:2",
            adapterId: "antigravity",
            sourceName: "Antigravity",
            status: .working,
            title: "Building Notch UI",
            message: "Updating SwiftUI views in Vela",
            timestamp: now.addingTimeInterval(-4),
            startedAt: now.addingTimeInterval(-47)
        )
        let s3 = AgentEvent(
            sessionId: "codex:3",
            adapterId: "codex",
            sourceName: "Codex",
            status: .done,
            title: "Codex finished in Vela",
            message: "All 23 self-tests passed cleanly.",
            timestamp: now.addingTimeInterval(-18)
        )
        hubStore.displayMode = .expandedHub
        hubStore.selectedTab = .activity
        hubStore.seedPreviewState(
            activeAlert: nil,
            sessions: [s1, s2, s3],
            pullRequests: [
                GitPRSummary(number: 21, title: "feat: add Vela product page", repoName: "imRahul05/rhl-ai", url: URL(string: "https://github.com/imRahul05/rhl-ai/pull/21")!, isDraft: false)
            ],
            plugins: [BuiltInPluginTemplates.gitManifest, BuiltInPluginTemplates.portsManifest, BuiltInPluginTemplates.scratchpadManifest]
        )

        renderView(
            NotchRootView(
                store: hubStore,
                displayManager: displayManager,
                shortcutLabel: "⌃⌥Space",
                onOpenDetailedCleaner: {},
                onPreferredSizeChange: { _ in }
            )
            .frame(width: 520, height: 330)
            .padding(20)
            .background(Color(hex: "#0D1117")),
            to: directoryURL.appendingPathComponent("expanded-activity.png")
        )

        // 3. Local Dev Ports Tab
        hubStore.selectedTab = .ports
        hubStore.seedPreviewPorts([
            ListeningPort(port: 3000, pid: 4821, processName: "node", address: "127.0.0.1"),
            ListeningPort(port: 5173, pid: 5102, processName: "bun", address: "localhost"),
            ListeningPort(port: 8000, pid: 6390, processName: "python3", address: "127.0.0.1")
        ])

        renderView(
            NotchRootView(
                store: hubStore,
                displayManager: displayManager,
                shortcutLabel: "⌃⌥Space",
                onOpenDetailedCleaner: {},
                onPreferredSizeChange: { _ in }
            )
            .frame(width: 520, height: 330)
            .padding(20)
            .background(Color(hex: "#0D1117")),
            to: directoryURL.appendingPathComponent("local-dev-ports.png")
        )
    }

    private static func renderView<V: View>(_ view: V, to url: URL) {
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        let bounds = NSRect(origin: .zero, size: size)
        hosting.frame = bounds

        let window = NSWindow(
            contentRect: bounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        hosting.cacheDisplay(in: bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url, options: .atomic)
    }
}
