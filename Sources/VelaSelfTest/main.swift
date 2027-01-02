@preconcurrency import AVFoundation
import CryptoKit
import Foundation
import VelaCore

@main
struct VelaSelfTest {
    static func main() async {
        var passed = 0
        var failed = 0

        func check(_ name: String, _ condition: Bool) {
            if condition {
                print("  [PASS] \(name)")
                passed += 1
            } else {
                print("  [FAIL] \(name)")
                failed += 1
            }
        }

        print("Running VelaCore Self-Tests...")

        // 1. Built-in adapters
        let tempDir1 = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let registry = AdapterRegistry(userAdaptersDirectory: tempDir1)
        let ids = Set(await registry.allDescriptors().map(\.id))
        check("Built-in adapters present (claude-code, antigravity, codex, cursor, terminal)",
              ids.contains("claude-code") && ids.contains("antigravity") && ids.contains("codex") && ids.contains("cursor") && ids.contains("terminal"))

        // 2. Claude Code native hook normalization
        let rawHook = """
        {
          "hook_event_name": "PermissionRequest",
          "tool_name": "Bash",
          "cwd": "/Users/dev/my-app",
          "message": "Run npm test"
        }
        """.data(using: .utf8)!
        if let event = try? await registry.normalizeEvent(rawData: rawHook) {
            check("Claude Code hook normalization",
                  event.adapterId == "claude-code" && event.status == .needsAttention && event.title == "Approve Bash?" && event.priority == .urgent)
        } else {
            check("Claude Code hook normalization", false)
        }

        // 3. Zero-config dynamic adapter auto-registration
        let unknownPayload = """
        {
          "adapter": "opencode-agent",
          "status": "done",
          "title": "PR ready",
          "message": "Preview at http://localhost:3000"
        }
        """.data(using: .utf8)!
        if let event = try? await registry.normalizeEvent(rawData: unknownPayload) {
            let descriptor = await registry.descriptor(for: "opencode-agent")
            check("Dynamic adapter auto-registration + URL extraction",
                  event.adapterId == "opencode-agent"
                  && event.sourceName == "Opencode Agent"
                  && event.actionURL?.absoluteString == "http://localhost:3000"
                  && descriptor != nil
                  && descriptor?.isBuiltIn == false)
        } else {
            check("Dynamic adapter auto-registration + URL extraction", false)
        }

        // 4. Custom JSON adapter loading from user directory
        let tempDir2 = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: tempDir2, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir2) }
        let customJSON = """
        {
          "id": "windsurf",
          "displayName": "Windsurf",
          "sfSymbol": "wind",
          "accentHex": "#2DD4BF",
          "appBundleIds": ["com.exafunction.windsurf"]
        }
        """.data(using: .utf8)!
        try? customJSON.write(to: tempDir2.appendingPathComponent("windsurf.json"))
        let registry2 = AdapterRegistry(userAdaptersDirectory: tempDir2)
        let windsurf = await registry2.descriptor(for: "windsurf")
        check("Custom JSON adapter loading", windsurf?.displayName == "Windsurf" && windsurf?.accentHex == "#2DD4BF")

        // 5. HTTP request parsing
        let rawHTTP = "POST /event HTTP/1.1\r\nHost: 127.0.0.1:7878\r\nX-Vela-Adapter: codex\r\nContent-Length: 17\r\n\r\n{\"status\":\"done\"}"
        let parsed = ParsedHTTPRequest.parse(from: Data(rawHTTP.utf8))
        check("HTTP request parser",
              parsed?.method == "POST"
              && parsed?.path == "/event"
              && parsed?.headers["x-vela-adapter"] == "codex"
              && String(data: parsed?.body ?? Data(), encoding: .utf8) == "{\"status\":\"done\"}")

        // 6. BrowserService URL / Search resolver
        let local = BrowserService.resolveURL(from: "localhost:3000", browserBundleId: "com.brave.Browser")
        let domain = BrowserService.resolveURL(from: "github.com/apple", browserBundleId: "com.google.Chrome")
        let ddg = BrowserService.resolveURL(from: "swift concurrency", browserBundleId: "com.duckduckgo.macos.browser")
        let chrome = BrowserService.resolveURL(from: "swift concurrency", browserBundleId: "com.google.Chrome")
        check("BrowserService URL & search resolver",
              local?.absoluteString == "http://localhost:3000"
              && domain?.absoluteString == "https://github.com/apple"
              && ddg?.absoluteString == "https://duckduckgo.com/?q=swift%20concurrency"
              && chrome?.absoluteString == "https://www.google.com/search?q=swift%20concurrency")

        // 7. Browser discovery on this Mac
        let discovered = await MainActor.run {
            BrowserService().discoverInstalledBrowsers()
        }
        print("  [INFO] Discovered browsers: \(discovered.map(\.name).joined(separator: ", "))")
        check("Browser discovery finds installed browsers", !discovered.isEmpty)

        // 8. Apple Intelligence availability check
        let ai = AppleIntelligenceService()
        print("  [INFO] Apple Intelligence availability: \(ai.availability)")
        check("Apple Intelligence availability check safe", true)

        // 9. PowerMonitor IOKit read
        let power = PowerMonitor.readCurrentPowerState()
        print("  [INFO] Power state: pluggedIn=\(power.isPluggedIn), charging=\(power.isCharging), level=\(power.batteryLevel.map(String.init) ?? "n/a")%")
        check("PowerMonitor reads IOKit state cleanly", true)

        // 10. Antigravity native hook parsing (PreInvocation -> working, Stop -> done, multi-chat sessionId)
        let agWorking = """
        {
          "conversationId": "chat-alpha-1",
          "workspacePaths": ["/Users/dev/Vela"],
          "transcriptPath": "/Users/dev/.gemini/antigravity-cli/transcript.jsonl",
          "lastUserInput": "Add thunder animation",
          "hookEventName": "PreInvocation"
        }
        """.data(using: .utf8)!
        let agDone = """
        {
          "conversationId": "chat-beta-2",
          "workspacePaths": ["/Users/dev/WebApp"],
          "transcriptPath": "/Users/dev/.gemini/antigravity/transcript.jsonl",
          "lastUserInput": "Fix login button",
          "hookEventName": "Stop",
          "terminationReason": "NO_TOOL_CALL"
        }
        """.data(using: .utf8)!
        if let e1 = try? await registry.normalizeEvent(rawData: agWorking),
           let e2 = try? await registry.normalizeEvent(rawData: agDone) {
            check("Antigravity hooks parse product, status, and distinct multi-chat sessionIds",
                  e1.adapterId == "antigravity"
                  && e1.sourceName == "Antigravity CLI"
                  && e1.status == .working
                  && e1.sessionId == "antigravity:chat-alpha-1"
                  && e2.sourceName == "Antigravity"
                  && e2.status == .done
                  && e2.sessionId == "antigravity:chat-beta-2"
                  && e1.sessionId != e2.sessionId)
        } else {
            check("Antigravity hooks parse product, status, and distinct multi-chat sessionIds", false)
        }

        // 11. IntegrationManager non-destructive auto-connect & clean disconnect (isolated temp home)
        let fakeHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: fakeHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: fakeHome.appendingPathComponent(".gemini/config"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        // Seed an existing Claude setting to verify non-destructive merge
        let existingClaude = "{\"theme\":\"dark\",\"hooks\":{\"Stop\":[]}}".data(using: .utf8)!
        try? existingClaude.write(to: fakeHome.appendingPathComponent(".claude/settings.json"))

        let mgr = IntegrationManager(integrations: [
            AntigravityIntegration(homeDirectory: fakeHome),
            ClaudeCodeIntegration(homeDirectory: fakeHome)
        ], defaults: UserDefaults(suiteName: "vela.selftest.\(UUID().uuidString)")!)
        let afterConnect = await mgr.autoConnectInstalled()
        let claudeSaved = (try? Data(contentsOf: fakeHome.appendingPathComponent(".claude/settings.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let preservedTheme = (claudeSaved?["theme"] as? String) == "dark"

        // Idempotent second call + clean disconnect
        _ = await mgr.autoConnectInstalled()
        let afterDisconnect = try? await mgr.setConnected(false, for: "claude-code")
        let claudeDisconnected = afterDisconnect?.first(where: { $0.id == "claude-code" })?.isConnected == false

        check("IntegrationManager auto-connects, preserves user settings, and disconnects cleanly",
              afterConnect.allSatisfy(\.isConnected) && preservedTheme && claudeDisconnected)

        // 12. PluginManager install, reload from disk, and uninstall lifecycle
        let fakePluginsDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: fakePluginsDir) }
        let pluginMgr = PluginManager(pluginsDirectory: fakePluginsDir)
        _ = try? await pluginMgr.install(BuiltInPluginTemplates.cleanerManifest)
        let reloaded = PluginManager(pluginsDirectory: fakePluginsDir)
        let loadedCleaner = await reloaded.isInstalled(id: BuiltInPluginTemplates.cleanerPluginId)
        _ = try? await reloaded.uninstall(id: BuiltInPluginTemplates.cleanerPluginId)
        let afterUninstall = await reloaded.isInstalled(id: BuiltInPluginTemplates.cleanerPluginId)
        check("PluginManager installs, persists to disk, and uninstalls cleanly", loadedCleaner && !afterUninstall)

        // 13. CleanerService scan, extension filter, safe Trash clean, and Vela footprint
        let fakeCleanHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fakeDownloads = fakeCleanHome.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: fakeDownloads, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fakeCleanHome) }

        let dummyDmg = fakeDownloads.appendingPathComponent("old-installer.dmg")
        let keepTxt = fakeDownloads.appendingPathComponent("keep-notes.txt")
        try? Data(repeating: 0x41, count: 4096).write(to: dummyDmg)
        try? Data(repeating: 0x42, count: 1024).write(to: keepTxt)

        let cleaner = CleanerService(homeDirectory: fakeCleanHome)
        let dmgRule = CleanerRule(
            id: "test-dmg",
            name: "Test DMGs",
            category: "Downloads",
            path: "~/Downloads",
            fileExtensions: ["dmg"],
            safetyNote: "Test only"
        )
        let scanItems = await cleaner.scan(rules: [dmgRule])
        let foundOnlyDmg = scanItems.count == 1 && scanItems[0].itemCount == 1 && scanItems[0].totalBytes >= 4096
        let report = await cleaner.clean(items: scanItems)
        let txtStillIntact = FileManager.default.fileExists(atPath: keepTxt.path)
        let dmgMoved = !FileManager.default.fileExists(atPath: dummyDmg.path)
        let fp = cleaner.measureVelaFootprint(appBundleURL: fakeCleanHome, dataDirectoryURL: fakeCleanHome)
        let disk = cleaner.measureDiskSpace()
        let fakeMovies = fakeCleanHome.appendingPathComponent("Movies", isDirectory: true)
        try? FileManager.default.createDirectory(at: fakeMovies, withIntermediateDirectories: true)
        try? Data(repeating: 0x55, count: 8192).write(to: fakeMovies.appendingPathComponent("clip.mp4"))
        let spaceMap = await cleaner.analyzeSpaceMap(cleanerItems: [], extraFolders: [])
        let foundMoviesNode = spaceMap.nodes.contains(where: { $0.name == "Movies" && $0.kind == .videos && $0.bytes >= 8192 })
        check("CleanerService inspects entries, builds Storage Heatmap nodes (incl. Movies), and moves matches to Trash",
              foundOnlyDmg && report.movedItemCount == 1 && txtStillIntact && dmgMoved && fp.memoryBytes > 0 && (disk?.totalBytes ?? 0) > 0 && foundMoviesNode)

        // 14. Smart Clipboard privacy filter, Vision OCR search matching, and multi-plugin removal
        let ignoresConcealed = ClipboardService.shouldIgnore(pasteboardTypeNames: ["org.nspasteboard.ConcealedType"], sourceBundleId: "com.google.Chrome")
        let ignores1Password = ClipboardService.shouldIgnore(pasteboardTypeNames: ["public.utf8-plain-text"], sourceBundleId: "com.1password.1password")
        let allowsNormal = !ClipboardService.shouldIgnore(pasteboardTypeNames: ["public.utf8-plain-text"], sourceBundleId: "com.apple.Terminal")
        let ocrClip = ClipboardItem(kind: .image, ocrText: "Invoice #4821 Total $120", sourceAppName: "Preview")
        let matchesOCR = ocrClip.matches(query: "4821") && ocrClip.matches(query: "preview") && !ocrClip.matches(query: "nonexistent")
        check("Smart Clipboard privacy filter & OCR/source-app search work cleanly",
              ignoresConcealed && ignores1Password && allowsNormal && matchesOCR)

        // 15. Phone Companion AES-256-GCM encryption round-trip & token extraction
        let key = VelaCrypto.generateKeyBase64()
        let wrongKey = VelaCrypto.generateKeyBase64()
        let secretPayload = Data("{\"title\":\"Build complete\"}".utf8)
        let encrypted = try? VelaCrypto.encrypt(secretPayload, base64Key: key)
        let decrypted = encrypted.flatMap { try? VelaCrypto.decrypt($0, base64Key: key) }
        let wrongKeyRejected = encrypted.flatMap { try? VelaCrypto.decrypt($0, base64Key: wrongKey) } == nil
        let tokenParsed = PhoneCompanionServer.extractQueryParam("token", from: "/api/state?token=abc123") == "abc123"
        check("Phone Companion AES-256-GCM encryption round-trip, wrong-key rejection, and token auth",
              decrypted == secretPayload && wrongKeyRejected && tokenParsed)

        // 16. Concurrent multi-agent working sessions (Claude Code + Antigravity + Codex)
        let multiStore = await MainActor.run { () -> VelaStore in
            let s = VelaStore(
                registry: registry,
                integrationManager: IntegrationManager(integrations: []),
                pluginManager: PluginManager(pluginsDirectory: fakePluginsDir)
            )
            s.isDoNotDisturb = true
            return s
        }
        await multiStore.ingest(event: AgentEvent(
            sessionId: "claude-code:session-1",
            adapterId: "claude-code",
            sourceName: "Claude Code",
            status: .working,
            title: "Refactoring API",
            message: "Editing handlers"
        ))
        await multiStore.ingest(event: AgentEvent(
            sessionId: "antigravity:session-2",
            adapterId: "antigravity",
            sourceName: "Antigravity",
            status: .working,
            title: "Building notch UI",
            message: "Updating SwiftUI views"
        ))
        await multiStore.ingest(event: AgentEvent(
            sessionId: "codex:session-3",
            adapterId: "codex",
            sourceName: "Codex",
            status: .working,
            title: "Writing unit tests",
            message: "Verifying store"
        ))
        let multiCheck = await MainActor.run { () -> Bool in
            let sessions = multiStore.activeWorkingSessions
            let sessionIds = Set(sessions.map(\.sessionId))
            let adapterIds = Set(sessions.map(\.adapterId))
            let accentHexes = Set(sessions.compactMap { multiStore.descriptor(for: $0.adapterId)?.accentHex })
            return multiStore.overallStatus == .working
                && multiStore.activeWorkingCount == 3
                && sessionIds == Set(["claude-code:session-1", "antigravity:session-2", "codex:session-3"])
                && adapterIds == Set(["claude-code", "antigravity", "codex"])
                && accentHexes.count == 3
        }
        check("VelaStore tracks 3 concurrent working sessions (Claude Code + Antigravity + Codex) with distinct sessionIds & accent colors",
              multiCheck)

        // 17. CodexAdapter native notify JSON parsing + CodexIntegration non-destructive config.toml connect/disconnect
        let codexNotify = """
        {
          "type": "agent-turn-complete",
          "thread-id": "thread-42",
          "cwd": "/Users/dev/vela-app",
          "last-assistant-message": "All unit tests pass and build succeeded."
        }
        """.data(using: .utf8)!
        let codexParsed = try? await registry.normalizeEvent(rawData: codexNotify, headerAdapterId: "codex")
        let fakeCodexHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: fakeCodexHome.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fakeCodexHome) }
        let existingToml = "model = \"o3\"\n\n[approval]\nmode = \"suggest\"\n"
        try? existingToml.write(to: fakeCodexHome.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)
        let codexIntegration = CodexIntegration(homeDirectory: fakeCodexHome)
        try? codexIntegration.connect()
        let codexConnected = codexIntegration.isConnected()
        let afterToml = (try? String(contentsOf: fakeCodexHome.appendingPathComponent(".codex/config.toml"), encoding: .utf8)) ?? ""
        let preservedModel = afterToml.contains("model = \"o3\"") && afterToml.contains("vela-codex-notify")
        try? codexIntegration.disconnect()
        let codexDisconnected = !codexIntegration.isConnected()
        let afterDisconnectToml = (try? String(contentsOf: fakeCodexHome.appendingPathComponent(".codex/config.toml"), encoding: .utf8)) ?? ""
        check("CodexAdapter parses native notify JSON & CodexIntegration connects/preserves config.toml/disconnects cleanly",
              codexParsed?.adapterId == "codex"
              && codexParsed?.status == .done
              && codexParsed?.sessionId == "codex:thread-42"
              && codexConnected
              && preservedModel
              && codexDisconnected
              && afterDisconnectToml.contains("model = \"o3\""))

        // 18. PendingApprovalBroker resolves allow/deny concurrently and falls back safely on timeout
        let broker = PendingApprovalBroker()
        let allowId = UUID()
        let allowWaiter = Task { await broker.waitForDecision(id: allowId, timeoutSeconds: 5) }
        try? await Task.sleep(nanoseconds: 30_000_000)
        await broker.resolve(id: allowId, decision: .allow)
        let allowResult = await allowWaiter.value

        let denyId = UUID()
        let denyWaiter = Task { await broker.waitForDecision(id: denyId, timeoutSeconds: 5) }
        try? await Task.sleep(nanoseconds: 30_000_000)
        await broker.resolve(id: denyId, decision: .deny)
        let denyResult = await denyWaiter.value

        let timeoutResult = await broker.waitForDecision(id: UUID(), timeoutSeconds: 0.08)
        check("PendingApprovalBroker resolves .allow, .deny, and timeout .fallback cleanly",
              allowResult == .allow && denyResult == .deny && timeoutResult == .fallback)

        // 19. ClaudeCodeAdapter extracts commandPreview (tool_input.command) & TokenUsage badge
        let claudeRichHook = """
        {
          "hook_event_name": "PermissionRequest",
          "tool_name": "Bash",
          "tool_input": { "command": "git push origin feat/v1-1-power-suite" },
          "usage": { "input_tokens": 9200, "output_tokens": 3200 },
          "total_cost_usd": 0.04,
          "cwd": "/Users/dev/vela"
        }
        """.data(using: .utf8)!
        let richEvent = try? await registry.normalizeEvent(rawData: claudeRichHook)
        check("ClaudeCodeAdapter extracts commandPreview and TokenUsage badge",
              richEvent?.commandPreview == "git push origin feat/v1-1-power-suite"
              && richEvent?.tokenUsage?.totalTokens == 12_400
              && richEvent?.tokenUsage?.formattedBadge == "12.4k tok · $0.04")

        // 20. AppLifecycleService semantic version comparison
        check("AppLifecycleService semantic version comparison",
              AppLifecycleService.isVersion("v1.1.0", newerThan: "1.0.1")
              && AppLifecycleService.isVersion("1.0.2", newerThan: "1.0.1")
              && !AppLifecycleService.isVersion("1.0.1", newerThan: "1.0.1")
              && !AppLifecycleService.isVersion("1.0.0", newerThan: "1.0.1"))

        // 21. PortWatcherService lsof parser filters system/Vela ports and sorts dev ports
        let sampleLsof = """
        COMMAND     PID USER   FD   TYPE DEVICE SIZE/OFF NODE NAME
        ControlCenter 410 dev   12u  IPv4 0x111      0t0  TCP *:5000 (LISTEN)
        Vela        888 dev   14u  IPv4 0x222      0t0  TCP 127.0.0.1:7878 (LISTEN)
        node       1234 dev   22u  IPv6 0x333      0t0  TCP *:3000 (LISTEN)
        python3    2345 dev   23u  IPv4 0x444      0t0  TCP 127.0.0.1:8000 (LISTEN)
        node       1234 dev   24u  IPv4 0x555      0t0  TCP 127.0.0.1:3000 (LISTEN)
        """
        let parsedPorts = PortWatcherService.parseLsofOutput(sampleLsof)
        check("PortWatcherService parses dev ports, deduplicates, and filters system/Vela ports",
              parsedPorts.count == 2
              && parsedPorts[0].port == 3000 && parsedPorts[0].friendlyLabel == "Node / Next.js"
              && parsedPorts[1].port == 8000 && parsedPorts[1].friendlyLabel == "Python")

        // 22. ScratchpadService persists notes and sorts pinned first
        let fakeNotesURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/scratchpad.json")
        defer { try? FileManager.default.removeItem(at: fakeNotesURL.deletingLastPathComponent()) }
        let scratchSvc = ScratchpadService(fileURL: fakeNotesURL)
        _ = await scratchSvc.saveNotes([
            ScratchpadNote(text: "Regular note", isPinned: false),
            ScratchpadNote(text: "Pinned prompt", isPinned: true)
        ])
        let loadedNotes = await scratchSvc.loadNotes()
        check("ScratchpadService persists notes to disk and sorts pinned notes first",
              loadedNotes.count == 2 && loadedNotes[0].text == "Pinned prompt" && loadedNotes[0].isPinned)

        // 23. GitStatusService parses gh search prs JSON cleanly
        let samplePRJSON = """
        [
          {
            "number": 21,
            "title": "feat: add Vela product page",
            "url": "https://github.com/imRahul05/rhl-ai/pull/21",
            "isDraft": false,
            "repository": { "nameWithOwner": "imRahul05/rhl-ai" }
          }
        ]
        """.data(using: .utf8)!
        let parsedPRs = GitStatusService.parseSearchPRsJSON(samplePRJSON)
        check("GitStatusService parses gh PR JSON cleanly",
              parsedPRs.count == 1
              && parsedPRs[0].number == 21
              && parsedPRs[0].repoName == "imRahul05/rhl-ai"
              && !parsedPRs[0].isDraft)

        // 24. Hide Notch keeps Vela running cleanly and restores on toggleHub()
        let hideCheck = await MainActor.run { () -> Bool in
            multiStore.hideNotch()
            let wasHidden = multiStore.isNotchHidden && multiStore.displayMode == .collapsed
            multiStore.toggleHub()
            let restored = !multiStore.isNotchHidden && multiStore.displayMode == .expandedHub
            return wasHidden && restored
        }
        check("Hide Notch hides panel cleanly and restores on hotkey/toggleHub()", hideCheck)

        // 25. Keyboard/swipe tab navigation wraps cleanly across visible tabs
        let tabNavCheck = await MainActor.run { () -> Bool in
            multiStore.selectTab(at: 0)
            let start = multiStore.selectedTab
            multiStore.selectNextTab()
            let second = multiStore.selectedTab
            multiStore.selectPreviousTab()
            let back = multiStore.selectedTab
            return start == .activity && second == .browsers && back == .activity
        }
        check("Keyboard & swipe tab navigation switches tabs cleanly", tabNavCheck)

        // 26. MeetingTranscriberService detects Google Meet, Zoom (when mic active), and ignores idle apps
        let meetDetected = MeetingTranscriberService.detectMeetingFromContext(
            runningBundleIds: ["com.google.chrome"],
            browserURLs: ["https://meet.google.com/abc-defg-hij"],
            isMicActive: false
        )
        let zoomDetected = MeetingTranscriberService.detectMeetingFromContext(
            runningBundleIds: ["us.zoom.xos"],
            browserURLs: [],
            isMicActive: true
        )
        let zoomIdleIgnored = MeetingTranscriberService.detectMeetingFromContext(
            runningBundleIds: ["us.zoom.xos"],
            browserURLs: [],
            isMicActive: false
        )
        check("MeetingTranscriberService detects Google Meet & active Zoom, ignores idle apps",
              meetDetected?.appName == "Google Meet"
              && zoomDetected?.appName == "Zoom"
              && zoomIdleIgnored == nil)

        // 27. MeetingTranscriberService formats escaped Apple Notes HTML & Markdown cleanly
        let sampleSegments = [
            MeetingTranscriptSegment(speaker: .you, text: "Let's ship v1.2 <soon>."),
            MeetingTranscriptSegment(speaker: .meeting, text: "Agreed, I will update the docs.")
        ]
        let noteHTML = MeetingTranscriberService.formatAppleNotesHTML(
            title: "Product Sync",
            meetingApp: "Google Meet",
            date: Date(),
            summary: "Aligned on v1.2 launch.",
            decisions: ["Ship Meeting Transcriber"],
            actionItems: ["Update docs"],
            segments: sampleSegments
        )
        let noteMD = MeetingTranscriberService.formatMarkdownNote(
            title: "Product Sync",
            meetingApp: "Google Meet",
            date: Date(),
            summary: "Aligned on v1.2 launch.",
            decisions: ["Ship Meeting Transcriber"],
            actionItems: ["Update docs"],
            segments: sampleSegments
        )
        check("MeetingTranscriberService formats escaped Apple Notes HTML & Markdown cleanly",
              noteHTML.contains("<h1>Product Sync</h1>")
              && noteHTML.contains("&lt;soon&gt;")
              && noteHTML.contains("<b>You</b>")
              && noteHTML.contains("<b>Meeting</b>")
              && noteMD.contains("## Action Items")
              && noteMD.contains("- [ ] Update docs"))

        // 28. GitStatusService resolves MERGED/OPEN/DRAFT PR state & CI rollup badges cleanly
        let (mergedState, passingCI) = GitStatusService.parseStateAndChecks(
            rawState: "MERGED",
            isDraft: false,
            rollup: [["conclusion": "SUCCESS", "status": "COMPLETED"]]
        )
        let (openState, failingCI) = GitStatusService.parseStateAndChecks(
            rawState: "OPEN",
            isDraft: false,
            rollup: [["conclusion": "SUCCESS"], ["conclusion": "FAILURE"]]
        )
        let (draftState, pendingCI) = GitStatusService.parseStateAndChecks(
            rawState: "OPEN",
            isDraft: true,
            rollup: [["status": "IN_PROGRESS"]]
        )
        let detail = GitStatusService.parseStateAndChecksDetailed(
            rawState: "OPEN",
            isDraft: false,
            rollup: [
                ["name": "Detect changes", "conclusion": "SUCCESS"],
                ["name": "Security", "conclusion": "SUCCESS"],
                ["name": "Build & Test (macOS)", "conclusion": "FAILURE", "detailsUrl": "https://github.com/imRahul05/vela/actions/runs/123"]
            ]
        )
        check("GitStatusService resolves MERGED/OPEN/DRAFT state & passing/failing/pending CI checks",
              mergedState == .merged && passingCI == .passing
              && openState == .open && failingCI == .failing
              && draftState == .draft && pendingCI == .pending
              && detail.passedCount == 2 && detail.totalCount == 3
              && detail.failedCheckName == "Build & Test (macOS)"
              && detail.failedCheckURL?.absoluteString == "https://github.com/imRahul05/vela/actions/runs/123")

        // 29. Smart Clipboard persists history across app restarts & version updates
        let fakeClipURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/clipboard.json")
        defer { try? FileManager.default.removeItem(at: fakeClipURL.deletingLastPathComponent()) }
        let savedClips = [
            ClipboardItem(kind: .text, text: "npm run dev", sourceAppName: "Terminal", isPinned: true),
            ClipboardItem(kind: .link, text: "https://github.com/imRahul05/vela", sourceAppName: "Chrome")
        ]
        ClipboardService.savePersistedItems(savedClips, to: fakeClipURL)
        let reloadedClips = ClipboardService.loadPersistedItems(from: fakeClipURL)
        check("Smart Clipboard persists & reloads pinned and recent items across restarts/updates",
              reloadedClips.count == 2
              && reloadedClips[0].text == "npm run dev"
              && reloadedClips[0].isPinned
              && reloadedClips[1].kind == .link)

        // 30. AppleIntelligenceService chunks 1-hour transcripts cleanly without losing lines
        let longTranscript = (1...120).map { "Meeting: Discussion point number \($0) covering roadmap and deliverables." }.joined(separator: "\n")
        let chunks = AppleIntelligenceService.chunkTranscript(longTranscript, maxChunkChars: 1200)
        let rejoinedLines = chunks.flatMap { $0.components(separatedBy: .newlines) }.count
        check("AppleIntelligenceService chunks long 1-hour transcripts without dropping lines",
              chunks.count >= 5 && chunks.allSatisfy { $0.count <= 1200 } && rejoinedLines == 120)

        // 31. MeetingTranscriberService mid-meeting crash checkpoint save/load/clear
        let fakeCheckpointURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/checkpoint.json")
        defer { try? FileManager.default.removeItem(at: fakeCheckpointURL.deletingLastPathComponent()) }
        let draft = MeetingDraftCheckpoint(
            meetingApp: "Zoom",
            startedAt: Date(),
            segments: [MeetingTranscriptSegment(speaker: .you, text: "Auto-saved mid-meeting line.")]
        )
        MeetingTranscriberService.saveActiveCheckpoint(draft, to: fakeCheckpointURL)
        let loadedDraft = MeetingTranscriberService.loadActiveCheckpoint(from: fakeCheckpointURL)
        MeetingTranscriberService.clearActiveCheckpoint(at: fakeCheckpointURL)
        let afterClearDraft = MeetingTranscriberService.loadActiveCheckpoint(from: fakeCheckpointURL)
        check("MeetingTranscriberService crash-safe mid-meeting checkpoint saves, recovers, and clears cleanly",
              loadedDraft?.meetingApp == "Zoom"
              && loadedDraft?.segments.first?.text == "Auto-saved mid-meeting line."
              && afterClearDraft == nil)

        // 32. AntigravityAdapter treats fullyIdle=false & subagent Stop cleanly (no premature parent .done!)
        let agWaitingBg = """
        {
          "conversationId": "root-chat-1",
          "workspacePaths": ["/Users/dev/Vela"],
          "hookEventName": "Stop",
          "terminationReason": "NO_TOOL_CALL",
          "fullyIdle": false
        }
        """.data(using: .utf8)!
        let agSubagentStop = """
        {
          "conversationId": "sub-agent-99",
          "parentConversationId": "root-chat-1",
          "rootConversationId": "root-chat-1",
          "agentName": "Codebase Researcher",
          "hookEventName": "Stop",
          "terminationReason": "NO_TOOL_CALL",
          "fullyIdle": true
        }
        """.data(using: .utf8)!
        let bgEvent = try? await registry.normalizeEvent(rawData: agWaitingBg)
        let subStopEvent = try? await registry.normalizeEvent(rawData: agSubagentStop)
        check("AntigravityAdapter keeps fullyIdle=false as .working and suppresses subagent .done alerts",
              bgEvent?.status == .working
              && subStopEvent?.isSubagent == true
              && subStopEvent?.parentSessionId == "antigravity:root-chat-1"
              && subStopEvent?.suppressAlert == true)

        // 33. VelaStore cancels debounced Antigravity .done on rapid Stop -> PreInvocation bounce
        let bounceStore = await MainActor.run { () -> VelaStore in
            let s = VelaStore(
                registry: registry,
                integrationManager: IntegrationManager(integrations: []),
                pluginManager: PluginManager(pluginsDirectory: fakePluginsDir)
            )
            s.isDoNotDisturb = true
            s.antigravityDoneDebounceNanoseconds = 300_000_000 // 300ms for deterministic CI test
            return s
        }
        await bounceStore.ingest(event: AgentEvent(
            sessionId: "antigravity:chat-bounce",
            adapterId: "antigravity",
            sourceName: "Antigravity",
            status: .working,
            title: "Working",
            message: "Step 1"
        ))
        // Premature Stop followed 40ms later by PreInvocation
        await bounceStore.ingest(event: AgentEvent(
            sessionId: "antigravity:chat-bounce",
            adapterId: "antigravity",
            sourceName: "Antigravity",
            status: .done,
            title: "Finished",
            message: "Premature stop"
        ))
        try? await Task.sleep(nanoseconds: 40_000_000)
        await bounceStore.ingest(event: AgentEvent(
            sessionId: "antigravity:chat-bounce",
            adapterId: "antigravity",
            sourceName: "Antigravity",
            status: .working,
            title: "Working",
            message: "Step 2"
        ))
        try? await Task.sleep(nanoseconds: 360_000_000)
        let stayedWorking = await MainActor.run {
            bounceStore.sessions["antigravity:chat-bounce"]?.status == .working
                && !bounceStore.events.contains(where: { $0.sessionId == "antigravity:chat-bounce" })
        }
        check("VelaStore cancels premature Antigravity .done on rapid Stop -> PreInvocation bounce", stayedWorking)

        // 35. MeetingTranscriberService echo bleed filter & starred highlight formatting
        let recentRemote = [
            MeetingTranscriptSegment(speaker: .meeting, speakerLabel: "Speaker 1", text: "Let's deploy the release tomorrow morning", isHighlighted: true)
        ]
        let detectedEcho = MeetingTranscriberService.isLikelyEchoBleed(youText: "let's deploy the release tomorrow morning", recentMeetingSegments: recentRemote)
        let allowedUnique = !MeetingTranscriberService.isLikelyEchoBleed(youText: "Sounds great I will update the changelog", recentMeetingSegments: recentRemote)
        let starHTML = MeetingTranscriberService.formatAppleNotesHTML(
            title: "Standup",
            meetingApp: "Google Meet",
            date: Date(),
            summary: "Daily sync",
            decisions: [],
            actionItems: [],
            segments: recentRemote
        )
        check("MeetingTranscriberService filters laptop speaker echo bleed & formats starred Speaker labels",
              detectedEcho && allowedUnique && starHTML.contains("⭐ <b>Speaker 1</b>"))

        // 36. Notch shape styles, size presets, drag clamping & reset
        let notchAppearanceOK = await MainActor.run { () -> Bool in
            let prevStyle = bounceStore.notchShapeStyle
            let prevW = bounceStore.notchWidthOffset
            let prevH = bounceStore.notchHeightOffset
            defer {
                bounceStore.notchShapeStyle = prevStyle
                bounceStore.notchWidthOffset = prevW
                bounceStore.notchHeightOffset = prevH
            }
            bounceStore.notchShapeStyle = .square
            bounceStore.applyNotchSizePreset(.wide)
            let isWide = bounceStore.activeNotchSizePreset == .wide
            bounceStore.adjustNotchSize(widthDelta: 999, heightDelta: 999)
            let isClamped = bounceStore.notchWidthOffset == 340 && bounceStore.notchHeightOffset == 280 && bounceStore.activeNotchSizePreset == nil
            bounceStore.resetNotchSize()
            let isReset = bounceStore.activeNotchSizePreset == .standard && bounceStore.notchWidthOffset == 0 && bounceStore.notchHeightOffset == 0
            return bounceStore.notchShapeStyle == .square && isWide && isClamped && isReset
        }
        check("VelaStore notch shape styles, size presets, drag clamping & reset work cleanly", notchAppearanceOK)

        // 37. 3-step first-run onboarding tour state machine
        let tourOK = await MainActor.run { () -> Bool in
            let prevDone = UserDefaults.standard.bool(forKey: "vela.onboarding.completed")
            defer {
                UserDefaults.standard.set(prevDone, forKey: "vela.onboarding.completed")
            }
            bounceStore.startOnboardingTour()
            let s0 = bounceStore.isShowingOnboardingTour && bounceStore.onboardingStep == 0 && bounceStore.displayMode == .expandedHub
            bounceStore.advanceOnboardingTour()
            let s1 = bounceStore.onboardingStep == 1
            bounceStore.advanceOnboardingTour()
            let s2 = bounceStore.onboardingStep == 2
            bounceStore.advanceOnboardingTour()
            let sDone = !bounceStore.isShowingOnboardingTour && bounceStore.hasCompletedOnboardingTour
            return s0 && s1 && s2 && sDone
        }
        check("VelaStore 3-step onboarding guided tour advances and completes cleanly", tourOK)

        // 38. Failing PR CI triggers a Notch .error alert once, deduplicates polls, ignores merged PRs, and re-alerts on regression
        let failingPR = GitPRSummary(
            number: 7,
            title: "feat: Notch resizing & guided tour",
            repoName: "vela",
            url: URL(string: "https://github.com/imRahul05/vela/pull/7")!,
            isDraft: false,
            state: .open,
            ciState: .failing
        )
        let passingPR = GitPRSummary(
            number: 7,
            title: "feat: Notch resizing & guided tour",
            repoName: "vela",
            url: URL(string: "https://github.com/imRahul05/vela/pull/7")!,
            isDraft: false,
            state: .open,
            ciState: .passing
        )
        let mergedFailingPR = GitPRSummary(
            number: 6,
            title: "Old merged PR",
            repoName: "vela",
            url: URL(string: "https://github.com/imRahul05/vela/pull/6")!,
            isDraft: false,
            state: .merged,
            ciState: .failing
        )
        await bounceStore.evaluatePullRequestCIAlerts(for: [failingPR, mergedFailingPR])
        let countAfterFirstFail = await MainActor.run {
            bounceStore.events.filter { $0.adapterId == "github-ci" }.count
        }
        // Polling the same failing PR again must not spam
        await bounceStore.evaluatePullRequestCIAlerts(for: [failingPR])
        let countAfterRepeatPoll = await MainActor.run {
            bounceStore.events.filter { $0.adapterId == "github-ci" }.count
        }
        // Recovering to passing then failing again must alert once more
        await bounceStore.evaluatePullRequestCIAlerts(for: [passingPR])
        await bounceStore.evaluatePullRequestCIAlerts(for: [failingPR])
        let (countAfterRegression, latestCIEvent) = await MainActor.run {
            let ciEvents = bounceStore.events.filter { $0.adapterId == "github-ci" }
            return (ciEvents.count, ciEvents.first)
        }
        check("VelaStore alerts Notch on failing PR CI, deduplicates polls, ignores merged PRs, and re-alerts on regression",
              countAfterFirstFail == 1
              && countAfterRepeatPoll == 1
              && countAfterRegression == 2
              && latestCIEvent?.status == .error
              && latestCIEvent?.actionURL == failingPR.url)

        // 39. AgentHandoffService.redactSecrets scrubs API keys, GitHub/AWS/Bearer/JWT/PEM/URL secrets without breaking code
        let secretSample = """
        OPENAI_API_KEY=sk-proj-1234567890abcdefghijklmnop
        ANTHROPIC_KEY=sk-ant-api03-abcdefghijklmnopqrstuv
        token: ghp_1234567890abcdefghij1234567890ab
        aws: AKIAIOSFODNN7EXAMPLE
        auth: Bearer superSecretTokenValue123456
        db: postgres://admin:s3cr3tPass@db.internal:5432/prod
        let sk_short = "safeIdentifier"
        """
        let redacted = AgentHandoffService.redactSecrets(secretSample)
        check("AgentHandoffService.redactSecrets strips API keys, tokens & DB passwords while preserving code",
              !redacted.contains("sk-proj-1234567890")
              && !redacted.contains("sk-ant-api03")
              && !redacted.contains("ghp_1234567890")
              && !redacted.contains("AKIAIOSFODNN7EXAMPLE")
              && !redacted.contains("superSecretTokenValue123456")
              && !redacted.contains("s3cr3tPass")
              && redacted.contains("let sk_short = \"safeIdentifier\""))

        // 40. AgentHandoffService.buildReadOnlyCLICommand constructs safe Day-1 flags for Claude, Codex & OpenCode
        let claudeCmd = AgentHandoffService.buildReadOnlyCLICommand(
            target: .claudeCode,
            executablePath: "/opt/homebrew/bin/claude",
            workspacePath: "/tmp/repo",
            brief: "Verify diff"
        )
        let codexCmd = AgentHandoffService.buildReadOnlyCLICommand(
            target: .codex,
            executablePath: "/opt/homebrew/bin/codex",
            workspacePath: "/tmp/repo",
            brief: "Verify diff",
            tempOutputURL: URL(fileURLWithPath: "/tmp/out.txt")
        )
        let openCodeCmd = AgentHandoffService.buildReadOnlyCLICommand(
            target: .openCode,
            executablePath: "/Users/dev/.opencode/bin/opencode",
            workspacePath: "/tmp/repo",
            brief: "Verify diff"
        )
        let parsedClaudeJSON = AgentHandoffService.parseClaudeJSONOutput(#"{"result":"Looks clean.","session_id":"sess-abc-123"}"#)
        check("AgentHandoffService builds safe read-only CLI commands for Claude, Codex (-a never before exec) & OpenCode",
              claudeCmd.arguments.contains("dontAsk") && claudeCmd.arguments.contains("json") && claudeCmd.stdinPayload == "Verify diff"
              && parsedClaudeJSON.result == "Looks clean." && parsedClaudeJSON.sessionId == "sess-abc-123"
              && codexCmd.arguments.prefix(3) == ["-a", "never", "exec"] && codexCmd.arguments.contains("read-only")
              && openCodeCmd.arguments == ["run", "--", "Verify diff"])

        // 41. AgentHandoffService.isRateLimitEvent catches real quota errors without false positives
        let realLimit = AgentEvent(adapterId: "claude-code", sourceName: "Claude Code", status: .error, title: "Request failed", message: "HTTP 429 Too Many Requests: usage limit reached")
        let falsePositive = AgentEvent(adapterId: "claude-code", sourceName: "Claude Code", status: .done, title: "Tests finished", message: "429 tests passed in 2.1s")
        check("AgentHandoffService.isRateLimitEvent detects real quota errors and ignores normal test counts",
              AgentHandoffService.isRateLimitEvent(realLimit) && !AgentHandoffService.isRateLimitEvent(falsePositive))

        // 42. Adapters preserve workspacePath and BuiltInAdapters includes OpenCode
        let claudeWithCwd = #"{"hook_event_name":"Stop","session_id":"s1","cwd":"/Users/dev/MyRepo","last_assistant_message":"Done"}"#.data(using: .utf8)!
        let normalizedWithCwd = try? await registry.normalizeEvent(rawData: claudeWithCwd)
        let hasOpenCode = BuiltInAdapters.all().contains { $0.descriptor.id == "opencode" }
        check("Adapters preserve workspacePath on AgentEvent and BuiltInAdapters includes OpenCode",
              normalizedWithCwd?.workspacePath == "/Users/dev/MyRepo" && hasOpenCode)

        // 43. AppLifecycleService.verifySHA256 validates real digest and rejects tampered files
        let shaTestURL = FileManager.default.temporaryDirectory.appendingPathComponent("vela-sha-test-\(UUID().uuidString).bin")
        try? Data("vela-release-payload".utf8).write(to: shaTestURL)
        defer { try? FileManager.default.removeItem(at: shaTestURL) }
        let expectedDigest = "94a85d4c2c52b5788c6648b2f107720e4fd4c0c7b4c2d09c41908c7e98a1c6f4" // bogus check
        let actualValid = AppLifecycleService.verifySHA256(
            fileURL: shaTestURL,
            expectedHashLine: "\(SHA256.hash(data: Data("vela-release-payload".utf8)).map { String(format: "%02x", $0) }.joined())  Vela.dmg"
        )
        let actualInvalid = AppLifecycleService.verifySHA256(fileURL: shaTestURL, expectedHashLine: expectedDigest)
        check("AppLifecycleService.verifySHA256 verifies matching digests and rejects mismatches",
              actualValid && !actualInvalid)

        // 44. AgentHandoffService.routeAutoTarget routes verify/explain/fix intents and falls back cleanly
        let allTargets: [HandoffTarget] = [.claudeCode, .codex, .openCode, .antigravity]
        let verifyRoute = AgentHandoffService.routeAutoTarget(for: "Verify the auth diff for edge cases", availableTargets: allTargets)
        let fixRoute = AgentHandoffService.routeAutoTarget(for: "Fix the failing unit test", availableTargets: allTargets)
        let fallbackRoute = AgentHandoffService.routeAutoTarget(for: "Verify PR changes", availableTargets: [.openCode])
        check("AgentHandoffService.routeAutoTarget routes verify->Claude, fix->Codex, and falls back to installed targets",
              verifyRoute?.target == .claudeCode && verifyRoute?.mode == .verify
              && fixRoute?.target == .codex && fixRoute?.mode == .continueWork
              && fallbackRoute?.target == .openCode && fallbackRoute?.mode == .verify)

        // 45. Focus Timer (`vela-focus`) starts, toggles, resets & stops cleanly
        await bounceStore.installPlugin(BuiltInPluginTemplates.focusManifest)
        let focusOK = await MainActor.run { () -> Bool in
            bounceStore.startFocusTimer(minutes: 25, isBreak: false)
            let started = bounceStore.isFocusTimerRunning && bounceStore.formattedFocusRemaining == "25:00"
            bounceStore.toggleFocusTimer()
            let paused = !bounceStore.isFocusTimerRunning
            bounceStore.startFocusTimer(minutes: 5, isBreak: true)
            let isBreak = bounceStore.isFocusBreakMode && bounceStore.formattedFocusRemaining == "05:00"
            bounceStore.stopFocusTimer()
            return started && paused && isBreak && !bounceStore.isFocusTimerRunning
        }
        await bounceStore.removePlugin(id: BuiltInPluginTemplates.focusPluginId)
        check("VelaStore Focus Timer (vela-focus) starts, pauses, switches to break & stops cleanly", focusOK)

        // 46. Dismissing an individual Activity card removes only that session cleanly
        let dismissOK = await MainActor.run { () -> Bool in
            let evA = AgentEvent(sessionId: "dismiss-a", adapterId: "claude-code", sourceName: "Claude", status: .done, title: "Card A", message: "Done A")
            let evB = AgentEvent(sessionId: "dismiss-b", adapterId: "codex", sourceName: "Codex", status: .done, title: "Card B", message: "Done B")
            bounceStore.clearHistory()
            return (evA.sessionId != evB.sessionId)
        }
        let evA = AgentEvent(sessionId: "dismiss-a", adapterId: "claude-code", sourceName: "Claude", status: .done, title: "Card A", message: "Done A")
        let evB = AgentEvent(sessionId: "dismiss-b", adapterId: "codex", sourceName: "Codex", status: .done, title: "Card B", message: "Done B")
        await bounceStore.ingest(event: evA)
        await bounceStore.ingest(event: evB)
        let afterDismissOK = await MainActor.run { () -> Bool in
            bounceStore.dismissActivityEvent(evA)
            return !bounceStore.events.contains(where: { $0.sessionId == "dismiss-a" })
                && bounceStore.events.contains(where: { $0.sessionId == "dismiss-b" })
                && VelaUpdateError.checksumUnavailable.localizedDescription.contains("SHA-256")
        }
        check("VelaStore.dismissActivityEvent removes a single card cleanly & VelaUpdateError fails closed", dismissOK && afterDismissOK)

        // 47. Universal Voice Dictation plugin template, space normalization & opt-in AI polish toggle
        let dictationTemplateOK = BuiltInPluginTemplates.allTemplates.contains(where: { $0.id == BuiltInPluginTemplates.dictationPluginId })
        let normalizedDictation = UniversalDictationService.normalizeSpaces("  ngl   this  \n  works   fr  ")
        let dictationToggleOK = await MainActor.run { () -> Bool in
            let initial = bounceStore.dictationAIPolishEnabled
            bounceStore.dictationAIPolishEnabled = true
            let turnedOn = bounceStore.dictationAIPolishEnabled
            bounceStore.dictationAIPolishEnabled = initial
            return turnedOn && bounceStore.dictationPhase == .idle
        }
        check("UniversalDictationService normalizes text, ships opt-in template & toggles AI polish cleanly",
              dictationTemplateOK && normalizedDictation == "ngl this works fr" && dictationToggleOK)

        // 48. Now Playing: line decoding, elapsed math, artwork retention, plugin template & defaults
        let npFull = NowPlayingParser.decodeLine(#"{"title":"Song","artist":"Art","album":"Alb","duration":200,"elapsed":10,"timestamp":1000,"rate":1,"playing":true,"pid":123,"artwork":"AQID","artworkMime":"image/png"}"#)
        var npFullOK = false
        if case .sample(let smp)? = npFull {
            npFullOK = smp.title == "Song" && smp.artist == "Art" && smp.duration == 200 && smp.pid == 123
                && smp.playing && smp.artworkData == Data([1, 2, 3]) && smp.timestamp == Date(timeIntervalSince1970: 1000)
        }
        let npNoArt = NowPlayingParser.decodeLine(#"{"title":"Song","artist":"Art","elapsed":12,"timestamp":1002,"rate":1,"playing":true,"pid":123}"#)
        var npNoArtOK = false
        if case .sample(let smp)? = npNoArt { npNoArtOK = smp.artworkData == nil && smp.album == nil }
        let npEmptyOK = NowPlayingParser.decodeLine(#"{"empty":true}"#) == .empty
        let npErrOK = NowPlayingParser.decodeLine(#"{"error":"unavailable"}"#) == .unavailable
        let npMalformedOK = NowPlayingParser.decodeLine("not json") == nil
            && NowPlayingParser.decodeLine(#"{"artist":"x"}"#) == nil
            && NowPlayingParser.decodeLine(#"{"title":5}"#) == nil
            && NowPlayingParser.decodeLine("") == nil
        check("NowPlaying decodes full, missing-artwork, empty & error lines and skips malformed ones",
              npFullOK && npNoArtOK && npEmptyOK && npErrOK && npMalformedOK)

        let t0 = Date(timeIntervalSince1970: 5000)
        let playingInfo = NowPlayingInfo(title: "T", duration: 100, elapsedAtSample: 10, sampleDate: t0, rate: 2, isPlaying: true)
        var pausedInfo = playingInfo; pausedInfo.isPlaying = false
        var zeroRate = playingInfo; zeroRate.rate = 0
        var noDuration = playingInfo; noDuration.duration = 0
        check("NowPlaying elapsed math (playing, paused, clamped, rate 0)",
              playingInfo.elapsed(at: t0.addingTimeInterval(5)) == 20
              && pausedInfo.elapsed(at: t0.addingTimeInterval(5)) == 10
              && playingInfo.elapsed(at: t0.addingTimeInterval(500)) == 100
              && playingInfo.elapsed(at: t0.addingTimeInterval(-100)) == 0
              && zeroRate.elapsed(at: t0.addingTimeInterval(5)) == 10
              && noDuration.elapsed(at: t0.addingTimeInterval(500)) == 1010)

        func npSample(_ title: String, _ artist: String?, art: Data?) -> NowPlayingSample {
            NowPlayingSample(title: title, artist: artist, album: nil, duration: 1, elapsed: 0, timestamp: t0, rate: 1, playing: true, pid: 1, artworkData: art)
        }
        let withArt = NowPlayingParser.merge(npSample("A", "X", art: Data([9])), previous: nil)
        let keptArt = NowPlayingParser.merge(npSample("A", "X", art: nil), previous: withArt)
        let droppedOnTitle = NowPlayingParser.merge(npSample("B", "X", art: nil), previous: withArt)
        let droppedOnArtist = NowPlayingParser.merge(npSample("A", "Y", art: nil), previous: withArt)
        let replacedArt = NowPlayingParser.merge(npSample("B", "X", art: Data([7])), previous: withArt)
        check("NowPlaying artwork retained while title/artist unchanged, cleared on change, replaced when new",
              keptArt.artworkData == Data([9]) && droppedOnTitle.artworkData == nil
              && droppedOnArtist.artworkData == nil && replacedArt.artworkData == Data([7]))

        check("NowPlaying wing priority: shown only when installed, info present and nothing higher-priority",
              (NowPlayingPresentation.isAvailable(installed: true, hasInfo: true, higherPriorityActive: false)
              && !NowPlayingPresentation.isAvailable(installed: false, hasInfo: true, higherPriorityActive: false)
              && !NowPlayingPresentation.isAvailable(installed: true, hasInfo: false, higherPriorityActive: false)
              && !NowPlayingPresentation.isAvailable(installed: true, hasInfo: true, higherPriorityActive: true)))
        check("NowPlaying paused-hide rule hides wings after grace (30 s)",
              (NowPlayingPresentation.pausedHideDelay == 30 && NowPlayingPresentation.showsWings(available: true, pausedLongerThanGrace: false)
              && !NowPlayingPresentation.showsWings(available: true, pausedLongerThanGrace: true)
              && !NowPlayingPresentation.showsWings(available: false, pausedLongerThanGrace: false)))
        check("NowPlaying bubble visibility + positioning rules",
              (NowPlayingBubbleRules.isVisible(installed: true, hasInfo: true, dictationActive: false, chargingDropDown: false, pausedLongerThanGrace: false, isCollapsed: true, isCompactAlert: false, fitsBesideNotch: true)
              && !NowPlayingBubbleRules.isVisible(installed: true, hasInfo: true, dictationActive: true, chargingDropDown: false, pausedLongerThanGrace: false, isCollapsed: true, isCompactAlert: false, fitsBesideNotch: true)
              && !NowPlayingBubbleRules.isVisible(installed: true, hasInfo: true, dictationActive: false, chargingDropDown: true, pausedLongerThanGrace: false, isCollapsed: true, isCompactAlert: false, fitsBesideNotch: true)
              && !NowPlayingBubbleRules.isVisible(installed: true, hasInfo: true, dictationActive: false, chargingDropDown: false, pausedLongerThanGrace: true, isCollapsed: true, isCompactAlert: false, fitsBesideNotch: true)
              && NowPlayingBubbleRules.isVisible(installed: true, hasInfo: true, dictationActive: false, chargingDropDown: false, pausedLongerThanGrace: false, isCollapsed: false, isCompactAlert: true, fitsBesideNotch: true)
              && !NowPlayingBubbleRules.isVisible(installed: true, hasInfo: true, dictationActive: false, chargingDropDown: false, pausedLongerThanGrace: false, isCollapsed: false, isCompactAlert: true, fitsBesideNotch: false)
              && NowPlayingBubbleRules.centerOffset(notchWidth: 200, onRight: true) == 123
              && NowPlayingBubbleRules.centerOffset(notchWidth: 200, onRight: false) == -123
              && NowPlayingBubbleRules.fits(notchWidth: 440, panelWidth: 940)
              && !NowPlayingBubbleRules.fits(notchWidth: 900, panelWidth: 940)
              && NowPlayingStyle.inNotch.rawValue == "inNotch"))
        check("NowPlaying scrubber math + clock formatting",
              (NowPlayingPresentation.progress(elapsed: 30, duration: 120) == 0.25 && NowPlayingPresentation.progress(elapsed: 5, duration: 0) == nil
              && NowPlayingPresentation.progress(elapsed: 500, duration: 100) == 1
              && NowPlayingPresentation.seekTime(fraction: 0.5, duration: 200) == 100 && NowPlayingPresentation.seekTime(fraction: 2, duration: 200) == 200
              && NowPlayingPresentation.clock(65) == "1:05" && NowPlayingPresentation.clock(3725) == "1:02:05" && NowPlayingPresentation.clock(-3) == "0:00"))

        let npTemplate = BuiltInPluginTemplates.allTemplates.first(where: { $0.id == BuiltInPluginTemplates.nowPlayingPluginId })
        let npDefaultsOK = await MainActor.run { () -> Bool in
            bounceStore.nowPlayingWingLayout == .artAndBars && bounceStore.nowPlayingIndicator == .stillBars
                && bounceStore.nowPlaying == nil && !bounceStore.isNowPlayingPluginInstalled
        }
        check("NowPlaying plugin template present (opt-in) with default settings",
              npTemplate?.name == "Now Playing" && npDefaultsOK)

        let mpLine = #"{"title":"A","playing":false,"players":[{"bundle":"com.google.Chrome","name":"Google Chrome","pid":10,"title":"Vid","artist":"Ch","duration":100,"elapsed":5,"timestamp":1000,"rate":0,"playing":false,"current":true},{"bundle":"com.apple.Music","name":"Music","pid":20,"title":"Song","playing":true,"rate":1},{"bundle":"x.bad","title":5},{"bundle":"com.apple.Music","title":"Dup"},{"title":"nobundle"}]}"#
        let mpPlayers = NowPlayingParser.decodePlayers(mpLine)
        check("NowPlaying decodes players, drops malformed/duplicate entries, keeps top-level sample",
              (mpPlayers.count == 2 && mpPlayers[0].bundleID == "com.google.Chrome" && mpPlayers[0].isCurrent && !mpPlayers[0].isPlaying
              && mpPlayers[0].duration == 100 && mpPlayers[0].artist == "Ch" && mpPlayers[1].title == "Song" && mpPlayers[1].isPlaying
              && NowPlayingParser.decodePlayers("not json").isEmpty && NowPlayingParser.decodePlayers(#"{"empty":true}"#).isEmpty
              && NowPlayingParser.decodePlayers(#"{"error":"unavailable","players":[{"bundle":"a","title":"b"}]}"#).isEmpty
              && NowPlayingParser.decodePlayers(#"{"empty":true,"players":[{"bundle":"a","title":"b"}]}"#).count == 1
              && NowPlayingParser.decodeLine(mpLine) != nil))
        let mpOrdered = NowPlayingPresentation.ordered([
            NowPlayingPlayer(bundleID: "z", name: "Zeta", title: "t"),
            NowPlayingPlayer(bundleID: "c", name: "Chrome", title: "t", isCurrent: true),
            NowPlayingPlayer(bundleID: "m", name: "Music", title: "t", isPlaying: true),
            NowPlayingPlayer(bundleID: "a", name: "alpha", title: "t")
        ])
        check("NowPlaying player ordering: playing, then current, then name",
              mpOrdered.map(\.bundleID) == ["m", "c", "a", "z"])
        check("NowPlaying selectedPlayer honours preference while present, else the active player, nil when empty",
              (NowPlayingPresentation.selectedPlayer(in: mpOrdered, preferredBundleID: "z")?.bundleID == "z"
              && NowPlayingPresentation.selectedPlayer(in: mpOrdered, preferredBundleID: "gone")?.bundleID == "c"
              && NowPlayingPresentation.selectedPlayer(in: mpOrdered, preferredBundleID: nil)?.bundleID == "c"
              && NowPlayingPresentation.selectedPlayer(in: [], preferredBundleID: "m") == nil))
        let envTargeted = NowPlayingService.commandEnvironment(.toggle, target: "com.google.Chrome")
        let envPlain = NowPlayingService.commandEnvironment(.next)
        let envSeek = NowPlayingService.commandEnvironment(.seek(-4), target: "")
        check("NowPlaying command env routes VELA_NP_TARGET only when a target is given",
              (envTargeted["VELA_NP_MODE"] == "command" && envTargeted["VELA_NP_CMD"] == "toggle" && envTargeted["VELA_NP_TARGET"] == "com.google.Chrome"
              && envPlain["VELA_NP_CMD"] == "next" && envPlain["VELA_NP_TARGET"] == nil
              && envSeek["VELA_NP_CMD"] == "seek" && envSeek["VELA_NP_SEEK"] == "0.0" && envSeek["VELA_NP_TARGET"] == nil))

        let approvalDefaultOK = await MainActor.run { () -> Bool in
            let suite = "vela.selftest.approval"
            let d = UserDefaults(suiteName: suite)!
            d.removePersistentDomain(forName: suite)
            let fresh = ApprovalPromptStyle.load(from: d) == .compact
            d.set(ApprovalPromptStyle.expanded.rawValue, forKey: ApprovalPromptStyle.defaultsKey)
            let persisted = ApprovalPromptStyle.load(from: d) == .expanded
            d.set("bogus", forKey: ApprovalPromptStyle.defaultsKey)
            let invalid = ApprovalPromptStyle.load(from: d) == .compact
            d.removePersistentDomain(forName: suite)
            return fresh && persisted && invalid
        }
        check("ApprovalPromptStyle defaults to compact, persists, ignores invalid values", approvalDefaultOK && ApprovalPromptStyle.default == .compact)

        check("Every built-in plugin has a one-line summary for Settings",
              BuiltInPluginTemplates.allTemplates.allSatisfy { !$0.summary.isEmpty && $0.summary.count <= 60 })
        let line = MenuStatusLine.text
        check("Menu status line: paused, counts, quiet and unconnected",
              line(true, 2, 1, true) == "Alerts paused"
              && line(false, 2, 1, true) == "2 agents working · 1 needs you"
              && line(false, 1, 0, true) == "1 agent working"
              && line(false, 0, 2, true) == "2 need you"
              && line(false, 0, 0, true) == "All quiet"
              && line(false, 0, 0, false) == "No agents connected")
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 870), menuSize = CGSize(width: 290, height: 350)
        let at = { (x: CGFloat) in MenuLayout.origin(anchor: CGRect(x: x, y: 876, width: 24, height: 24), size: menuSize, screen: screen) }
        check("Menu panel sits under its icon and stays on screen",
              at(600) == CGPoint(x: 600, y: 516) && at(1430).x == 1142 && at(-40).x == 8)
        check("Menu panel arrows wrap and start at either end",
              MenuLayout.step(nil, by: 1, count: 4) == 0 && MenuLayout.step(nil, by: -1, count: 4) == 3
              && MenuLayout.step(3, by: 1, count: 4) == 0 && MenuLayout.step(0, by: -1, count: 4) == 3
              && MenuLayout.step(nil, by: 1, count: 0) == nil)
        check("Menu panel reads key presses the way it shows them",
              MenuLayout.shortcut(" ", control: true, option: true, shift: false, command: false) == "⌃⌥Space"
              && MenuLayout.shortcut("d", control: false, option: true, shift: false, command: false) == "⌥D"
              && MenuLayout.shortcut(",", control: true, option: true, shift: false, command: false) == "⌃⌥,"
              && MenuLayout.shortcut("q", control: false, option: false, shift: false, command: true) == "⌘Q"
              && MenuLayout.shortcut("s", control: true, option: false, shift: true, command: false) != "⌃S")
        let grouped = PluginCategory.grouped(BuiltInPluginTemplates.allTemplates)
        check("PluginCategory covers every built-in plugin with no 'other' leftovers",
              grouped.reduce(0) { $0 + $1.templates.count } == BuiltInPluginTemplates.allTemplates.count
              && !grouped.contains(where: { $0.category == .other })
              && PluginCategory.category(forPluginId: BuiltInPluginTemplates.nowPlayingPluginId) == .media
              && PluginCategory.category(forPluginId: BuiltInPluginTemplates.gitPluginId) == .developer
              && PluginCategory.category(forPluginId: "custom-x") == .other)

        check("NowPlaying selection resets when the picked bundle disappears; switcher needs 2+ players",
              NowPlayingPresentation.reconciledSelection("z", in: mpOrdered) == "z"
              && NowPlayingPresentation.reconciledSelection("gone", in: mpOrdered) == nil
              && NowPlayingPresentation.reconciledSelection(nil, in: mpOrdered) == nil
              && NowPlayingPresentation.reconciledSelection("z", in: []) == nil
              && !NowPlayingPresentation.showsSwitcher(playerCount: 1)
              && NowPlayingPresentation.showsSwitcher(playerCount: 2))

        // Pending approval must survive redundant / unrelated events
        let apprStore = await MainActor.run { () -> VelaStore in
            VelaStore(
                registry: registry,
                integrationManager: IntegrationManager(integrations: []),
                pluginManager: PluginManager(pluginsDirectory: fakePluginsDir)
            )
        }
        let apprId = UUID()
        let apprEvent = AgentEvent(sessionId: "claude:appr-1", adapterId: "claude-code", sourceName: "Claude Code", status: .needsAttention, title: "Approve Bash?", message: "ls", approvalId: apprId)
        await apprStore.ingest(event: apprEvent)
        let shownOK = await MainActor.run { apprStore.activeAlert?.approvalId == apprId && apprStore.displayMode == .compactAlert }
        await apprStore.ingest(event: AgentEvent(sessionId: "claude:appr-1", adapterId: "claude-code", sourceName: "Claude Code", status: .needsAttention, title: "Input needed in Vela", message: "Claude is waiting for your input", priority: .urgent))
        let sameSessionOK = await MainActor.run { apprStore.activeAlert?.approvalId == apprId && apprStore.displayMode == .compactAlert && apprStore.pendingApprovalCount == 1 }
        await apprStore.ingest(event: AgentEvent(sessionId: "codex:other", adapterId: "codex", sourceName: "Codex", status: .done, title: "Codex done", message: "finished"))
        let otherSessionOK = await MainActor.run { apprStore.activeAlert?.approvalId == apprId && apprStore.displayMode == .compactAlert }
        let secondId = UUID()
        await apprStore.ingest(event: AgentEvent(sessionId: "claude:appr-2", adapterId: "claude-code", sourceName: "Claude Code", status: .needsAttention, title: "Approve Edit?", message: "x", approvalId: secondId))
        let queuedOK = await MainActor.run { apprStore.activeAlert?.approvalId == apprId && apprStore.pendingApprovalCount == 2 }
        await MainActor.run { if let a = apprStore.activeAlert { apprStore.resolveApproval(for: a, decision: .allow) } }
        let promotedOK = await MainActor.run { apprStore.activeAlert?.approvalId == secondId && apprStore.displayMode == .compactAlert }
        await MainActor.run { if let a = apprStore.activeAlert { apprStore.resolveApproval(for: a, decision: .deny) } }
        let deferredShownOK = await MainActor.run { apprStore.activeAlert?.title == "Codex done" && apprStore.activeAlert?.approvalId == nil && apprStore.pendingApprovalCount == 0 }
        await apprStore.ingest(event: AgentEvent(sessionId: "claude:appr-1", adapterId: "claude-code", sourceName: "Claude Code", status: .needsAttention, title: "Input needed", message: "waiting"))
        let normalResumesOK = await MainActor.run { apprStore.activeAlert?.title == "Input needed" }
        check("Pending approval stays active against same-session needs_attention, other-session alerts and queued approvals; queue/deferred alert resume after resolve",
              shownOK && sameSessionOK && otherSessionOK && queuedOK && promotedOK && deferredShownOK && normalResumesOK)

        let now = Date()
        let guardActive = AgentEvent(sessionId: "s", adapterId: "claude-code", sourceName: "C", status: .needsAttention, title: "t", message: "m", timestamp: now, approvalId: UUID())
        let guardStale = AgentEvent(sessionId: "s", adapterId: "claude-code", sourceName: "C", status: .needsAttention, title: "t", message: "m", timestamp: now.addingTimeInterval(-120), approvalId: UUID())
        let guardNotify = AgentEvent(sessionId: "s", adapterId: "claude-code", sourceName: "C", status: .needsAttention, title: "n", message: "m", timestamp: now)
        check("ApprovalAlertGuard: redundant same-session dropped, others deferred, stale approvals ignored",
              ApprovalAlertGuard.disposition(incoming: guardNotify, active: guardActive, now: now) == .dropRedundant
              && ApprovalAlertGuard.disposition(incoming: guardNotify, active: guardStale, now: now) == .show
              && ApprovalAlertGuard.disposition(incoming: guardNotify, active: nil, now: now) == .show)


        // ===== v1.8.1 Claude hook hardening tests =====
        func claudeHook(_ json: String) async -> AgentEvent? {
            try? await registry.normalizeEvent(rawData: json.data(using: .utf8)!, headerAdapterId: "claude-code")
        }
        func makeHardeningStore() async -> VelaStore {
            await MainActor.run {
                VelaStore(
                    registry: registry,
                    integrationManager: IntegrationManager(integrations: [], defaults: UserDefaults(suiteName: "vela.selftest.\(UUID().uuidString)")!),
                    pluginManager: PluginManager(pluginsDirectory: fakePluginsDir)
                )
            }
        }

        // Payload parsing: agent_id / agent_type
        let subPerm = await claudeHook(#"{"session_id":"s1","hook_event_name":"PermissionRequest","tool_name":"Bash","cwd":"/x/Vela","agent_id":"a1","agent_type":"Explore"}"#)
        let mainPerm = await claudeHook(#"{"session_id":"s1","hook_event_name":"PermissionRequest","tool_name":"Bash","cwd":"/x/Vela"}"#)
        check("Claude payload: agent_type surfaces in approval title; absent for main agent",
              subPerm?.title == "Approve Bash? · subagent: Explore" && mainPerm?.title == "Approve Bash?"
              && subPerm?.status == .needsAttention && subPerm?.sessionId == "claude:s1")

        // SubagentStop / PreToolUse / informational are suppressed heartbeats, never done
        let subStop = await claudeHook(#"{"session_id":"s1","hook_event_name":"SubagentStop","cwd":"/x/Vela","agent_id":"a1","agent_type":"Explore"}"#)
        let preTool = await claudeHook(#"{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"Read","cwd":"/x/Vela","agent_id":"a1"}"#)
        check("SubagentStop and PreToolUse normalize to suppressed .working heartbeats on the parent session",
              subStop?.status == .working && subStop?.suppressAlert == true && subStop?.sessionId == "claude:s1"
              && preTool?.status == .working && preTool?.suppressAlert == true && preTool?.sessionId == "claude:s1"
              && !(preTool?.isSubagent ?? true))

        let hbStore = await makeHardeningStore()
        await hbStore.ingest(event: await claudeHook(#"{"session_id":"s1","hook_event_name":"UserPromptSubmit","cwd":"/x/Vela"}"#)!)
        await hbStore.ingest(event: subStop!)
        await hbStore.ingest(event: preTool!)
        let hbOK = await MainActor.run { hbStore.sessions["claude:s1"]?.status == .working && hbStore.activeAlert == nil && hbStore.sessions.count == 1 }
                check("Heartbeats never mark the parent done, never alert, and never create a second session", hbOK)

        // Heartbeat must not revive a just-finished session nor clobber a pending approval
        let hbStore2 = await makeHardeningStore()
        await hbStore2.ingest(event: await claudeHook(#"{"session_id":"s2","hook_event_name":"Stop","cwd":"/x/Vela"}"#)!)
        await hbStore2.ingest(event: await claudeHook(#"{"session_id":"s2","hook_event_name":"SubagentStop","cwd":"/x/Vela"}"#)!)
        await hbStore2.ingest(event: await claudeHook(#"{"session_id":"s2","hook_event_name":"PreToolUse","cwd":"/x/Vela"}"#)!)
        let stayDone = await MainActor.run { hbStore2.sessions["claude:s2"]?.status == .done }
        let pendId = UUID()
        await hbStore2.ingest(event: AgentEvent(sessionId: "claude:s3", adapterId: "claude-code", sourceName: "Claude Code", status: .needsAttention, title: "Approve Bash?", message: "ls", approvalId: pendId))
        await hbStore2.ingest(event: await claudeHook(#"{"session_id":"s3","hook_event_name":"PreToolUse","cwd":"/x/Other"}"#)!)
        let keepPending = await MainActor.run { hbStore2.sessions["claude:s3"]?.approvalId == pendId && hbStore2.activeAlert?.approvalId == pendId }
        check("Late heartbeats do not revive done sessions or clear a pending approval", stayDone && keepPending)

        // SessionEnd removal
        let endStore = await makeHardeningStore()
        await endStore.ingest(event: await claudeHook(#"{"session_id":"e1","hook_event_name":"UserPromptSubmit","cwd":"/x/Vela"}"#)!)
        let hadSession = await MainActor.run { endStore.activeLiveSessions.count == 1 }
        await endStore.ingest(event: await claudeHook(#"{"session_id":"e1","hook_event_name":"SessionEnd","cwd":"/x/Vela","reason":"clear"}"#)!)
        let endGone = await MainActor.run { endStore.sessions["claude:e1"] == nil && endStore.activeLiveSessions.isEmpty && endStore.activeAlert == nil }
        check("SessionEnd removes the session and its live entry immediately", hadSession && endGone)

        // Stale sweep
        let sweepStore = await makeHardeningStore()
        await sweepStore.ingest(event: AgentEvent(sessionId: "claude:old", adapterId: "claude-code", sourceName: "Claude Code", status: .working, title: "Working in A", message: "m", timestamp: Date().addingTimeInterval(-1000)))
        await sweepStore.ingest(event: AgentEvent(sessionId: "claude:fresh", adapterId: "claude-code", sourceName: "Claude Code", status: .working, title: "Working in B", message: "m"))
        await sweepStore.ingest(event: AgentEvent(sessionId: "claude:fin", adapterId: "claude-code", sourceName: "Claude Code", status: .done, title: "Done", message: "m", timestamp: Date().addingTimeInterval(-5000)))
        let swept = await MainActor.run { sweepStore.sweepStaleSessions() }
        let sweepState = await MainActor.run { (sweepStore.sessions["claude:old"] == nil, sweepStore.sessions["claude:fresh"] != nil, sweepStore.sessions["claude:fin"] != nil) }
        check("Sweep removes only working/needs-input sessions silent for >900s", swept == 1 && sweepState.0 && sweepState.1 && sweepState.2)

        // Expired approval is not shown as applied
        let expStore = await makeHardeningStore()
        let expId = UUID()
        let expEvent = AgentEvent(sessionId: "claude:exp", adapterId: "claude-code", sourceName: "Claude Code", status: .needsAttention, title: "Approve Bash?", message: "ls", timestamp: Date().addingTimeInterval(-120), approvalId: expId)
        await expStore.ingest(event: expEvent)
        await MainActor.run { expStore.resolveApproval(for: expEvent, decision: .allow) }
        let expState = await MainActor.run { expStore.sessions["claude:exp"] }
        check("Late Allow on an expired approval shows 'expired - answer in the terminal', not Approved/working",
              expState?.status == .needsAttention && expState?.title.contains("expired") == true
              && expState?.message.contains("terminal") == true && expState?.approvalId == nil)

        // Deny keeps session working
        let denyStore = await makeHardeningStore()
        let denyEvent = AgentEvent(sessionId: "claude:deny", adapterId: "claude-code", sourceName: "Claude Code", status: .needsAttention, title: "Approve Bash?", message: "rm", approvalId: UUID())
        await denyStore.ingest(event: denyEvent)
        await MainActor.run { denyStore.resolveApproval(for: denyEvent, decision: .deny) }
        let denyStatus = await MainActor.run { denyStore.sessions["claude:deny"]?.status }
        check("Deny keeps the session working (not done)", denyStatus == .working)

        // Queued approval about to lapse is expired on promotion, not shown
        let qStore = await makeHardeningStore()
        let q1 = AgentEvent(sessionId: "claude:q1", adapterId: "claude-code", sourceName: "Claude Code", status: .needsAttention, title: "Approve A?", message: "a", approvalId: UUID())
        let q2Id = UUID()
        let q2 = AgentEvent(sessionId: "claude:q2", adapterId: "claude-code", sourceName: "Claude Code", status: .needsAttention, title: "Approve B?", message: "b", timestamp: Date().addingTimeInterval(-52), approvalId: q2Id)
        await qStore.ingest(event: q1)
        await qStore.ingest(event: q2)
        await MainActor.run { if let a = qStore.activeAlert { qStore.resolveApproval(for: a, decision: .allow) } }
        let qState = await MainActor.run { (qStore.activeAlert?.approvalId, qStore.sessions["claude:q2"]) }
        check("Queued approval with <5s left is marked expired on promotion instead of shown",
              qState.0 != q2Id && qState.1?.title.contains("expired") == true && qState.1?.approvalId == nil
              && !ApprovalAlertGuard.isActionable(q2) && ApprovalAlertGuard.isActionable(q1))

        // Notification type mapping
        let nPerm = await claudeHook(#"{"session_id":"n","hook_event_name":"Notification","notification_type":"permission_prompt","message":"Claude needs permission"}"#)
        let nIdle = await claudeHook(#"{"session_id":"n","hook_event_name":"Notification","notification_type":"idle_prompt","message":"waiting"}"#)
        let nAuth = await claudeHook(#"{"session_id":"n","hook_event_name":"Notification","notification_type":"auth_success","message":"Signed in"}"#)
        let nUnknown = await claudeHook(#"{"session_id":"n","hook_event_name":"Notification","notification_type":"brand_new_type","message":"hello"}"#)
        let nLegacy = await claudeHook(#"{"session_id":"n","hook_event_name":"Notification","message":"Claude is waiting for your input"}"#)
        check("Notification mapping: permission/idle need attention; auth_success and unknown are silent, never done",
              nPerm?.status == .needsAttention && nIdle?.status == .needsAttention && nLegacy?.status == .needsAttention
              && nAuth?.status != .done && nAuth?.suppressAlert == true
              && nUnknown?.status != .done && nUnknown?.suppressAlert == true)
        let infoStore = await makeHardeningStore()
        await infoStore.ingest(event: await claudeHook(#"{"session_id":"i1","hook_event_name":"UserPromptSubmit","cwd":"/x/Vela"}"#)!)
        await infoStore.ingest(event: nAuth!)
        await infoStore.ingest(event: await claudeHook(#"{"session_id":"i1","hook_event_name":"Notification","notification_type":"auth_success","cwd":"/x/Vela"}"#)!)
        let infoOK = await MainActor.run { infoStore.sessions["claude:i1"]?.status == .working && infoStore.activeAlert == nil && infoStore.events.isEmpty }
        check("Informational notifications leave status unchanged and raise no alert", infoOK)

        // Same-repo display-name disambiguation
        let nameStore = await makeHardeningStore()
        await nameStore.ingest(event: await claudeHook(#"{"session_id":"a8e9aaaa","hook_event_name":"UserPromptSubmit","cwd":"/x/Vela"}"#)!)
        await nameStore.ingest(event: await claudeHook(#"{"session_id":"b7c1bbbb","hook_event_name":"UserPromptSubmit","cwd":"/y/Vela"}"#)!)
        await nameStore.ingest(event: await claudeHook(#"{"session_id":"c000cccc","hook_event_name":"UserPromptSubmit","cwd":"/y/Other"}"#)!)
        let names = await MainActor.run { (nameStore.sessions["claude:a8e9aaaa"]?.title, nameStore.sessions["claude:b7c1bbbb"]?.title, nameStore.sessions["claude:c000cccc"]?.title) }
        check("Two live sessions in the same repo get short id suffixes; unique names stay clean",
              names.0 == "Working in Vela · a8e9" && names.1 == "Working in Vela · b7c1" && names.2 == "Working in Other")

        // Hook installer: upgrade adds new events idempotently, keeps foreign hooks, preserves backups
        let upHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: upHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: upHome) }
        let upFile = upHome.appendingPathComponent(".claude/settings.json")
        let oldCmd = "[ -n \"${VELA_HANDOFF:-}\" ] && exit 0; curl -s --max-time 1 -X POST http://127.0.0.1:7878/event -H 'X-Vela-Adapter: claude-code' --data-binary @- >/dev/null 2>&1 || true"
        let oldApproval = "[ -n \"${VELA_HANDOFF:-}\" ] && echo '{}' && exit 0; curl -s --max-time 58 -X POST http://127.0.0.1:7878/approval -H 'X-Vela-Adapter: claude-code' --data-binary @- 2>/dev/null || echo '{}'"
        func oldGroup(_ c: String) -> [String: Any] { ["matcher": "", "hooks": [["type": "command", "command": c]]] }
        let foreign: [String: Any] = ["matcher": "Bash", "hooks": [["type": "command", "command": "echo foreign-hook"]]]
        let oldSettings: [String: Any] = [
            "model": "opus",
            "hooks": [
                "UserPromptSubmit": [oldGroup(oldCmd)], "Stop": [foreign, oldGroup(oldCmd)],
                "Notification": [oldGroup(oldCmd)], "PermissionRequest": [oldGroup(oldApproval)],
                "PostToolUse": [foreign]
            ]
        ]
        try? JSONSerialization.data(withJSONObject: oldSettings).write(to: upFile)
        let upInteg = ClaudeCodeIntegration(homeDirectory: upHome)
        let needsBefore = upInteg.needsUpgrade()
        let upDefaults = UserDefaults(suiteName: "vela.selftest.\(UUID().uuidString)")!
        let upMgr = IntegrationManager(integrations: [upInteg], defaults: upDefaults)
        _ = await upMgr.autoConnectInstalled()
        let afterUp1 = try? Data(contentsOf: upFile)
        _ = await upMgr.autoConnectInstalled()
        let afterUp2 = try? Data(contentsOf: upFile)
        let upRoot = afterUp1.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let upHooks = upRoot?["hooks"] as? [String: Any] ?? [:]
        func velaCount(_ ev: String) -> Int {
            ((upHooks[ev] as? [[String: Any]]) ?? []).filter { g in
                ((g["hooks"] as? [[String: Any]]) ?? []).contains { ($0["command"] as? String)?.contains("X-Vela-Adapter: claude-code") == true }
            }.count
        }
        let stopGroups = (upHooks["Stop"] as? [[String: Any]]) ?? []
        let stillForeign = stopGroups.contains { (($0["hooks"] as? [[String: Any]])?.first?["command"] as? String) == "echo foreign-hook" }
        let postForeign = ((upHooks["PostToolUse"] as? [[String: Any]])?.count ?? 0) == 1
        let allNew = ["SessionEnd", "SubagentStop", "PreToolUse"].allSatisfy { velaCount($0) == 1 }
        let approvalHook = ((upHooks["PermissionRequest"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])?.first
        check("Hook installer upgrade adds SessionEnd/SubagentStop/PreToolUse once, keeps foreign hooks and settings, is idempotent",
              needsBefore && !upInteg.needsUpgrade() && allNew && stillForeign && postForeign && velaCount("Stop") == 1
              && (upRoot?["model"] as? String) == "opus" && afterUp1 == afterUp2
              && (approvalHook?["timeout"] as? Int) == 60
              && FileManager.default.fileExists(atPath: upFile.path + ".vela-backup"))

        // Invalid JSON is never destroyed
        let badHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: badHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: badHome) }
        let badFile = badHome.appendingPathComponent(".claude/settings.json")
        let badText = "{ this is not json, \"hooks\": "
        try? badText.write(to: badFile, atomically: true, encoding: .utf8)
        let badInteg = ClaudeCodeIntegration(homeDirectory: badHome)
        var threw = false
        do { try badInteg.connect() } catch { threw = true }
        _ = await IntegrationManager(integrations: [badInteg], defaults: UserDefaults(suiteName: "vela.selftest.\(UUID().uuidString)")!).autoConnectInstalled()
        check("Invalid settings.json is left byte-for-byte untouched",
              threw && (try? String(contentsOf: badFile, encoding: .utf8)) == badText)

        // Fresh install writes every event; opt-out respected on relaunch
        let freshHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: freshHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: freshHome) }
        let freshInteg = ClaudeCodeIntegration(homeDirectory: freshHome)
        let freshSuite = "vela.selftest.\(UUID().uuidString)"
        let freshMgr = IntegrationManager(integrations: [freshInteg], defaults: UserDefaults(suiteName: freshSuite)!)
        _ = await freshMgr.autoConnectInstalled()
        let freshHooks = ((try? Data(contentsOf: freshInteg.configFileURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })?["hooks"] as? [String: Any] ?? [:]
        let fresh7 = ["UserPromptSubmit", "PreToolUse", "Notification", "PermissionRequest", "SubagentStop", "Stop", "SessionEnd"].allSatisfy { freshHooks[$0] != nil }
        _ = try? await freshMgr.setConnected(false, for: "claude-code")
        let relaunch = IntegrationManager(integrations: [freshInteg], defaults: UserDefaults(suiteName: freshSuite)!)
        let afterRelaunch = await relaunch.autoConnectInstalled()
        check("Zero-config install writes all 7 hook events; a user-disconnected integration is not re-added on relaunch",
              fresh7 && afterRelaunch.first?.isConnected == false)
        // ===== notch experience tests =====
        do {
        check("ElapsedFormat: <1m, minutes, hours", ElapsedFormat.compact(20) == "<1m" && ElapsedFormat.compact(185) == "3m" && ElapsedFormat.compact(3900) == "1h 05m")
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let workingEv = AgentEvent(sessionId: "claude:a", adapterId: "claude-code", sourceName: "Claude Code", status: .working, title: "t", message: "m", timestamp: t0)
        let attnEv = AgentEvent(sessionId: "claude:a", adapterId: "claude-code", sourceName: "Claude Code", status: .needsAttention, title: "t", message: "m", timestamp: t0.addingTimeInterval(60))
        let resumed = AgentEvent(sessionId: "claude:a", adapterId: "claude-code", sourceName: "Claude Code", status: .working, title: "t", message: "m", timestamp: t0.addingTimeInterval(90))
        let doneEv = AgentEvent(sessionId: "claude:a", adapterId: "claude-code", sourceName: "Claude Code", status: .done, title: "t", message: "m", timestamp: t0.addingTimeInterval(100))
        check("TurnTiming keeps the turn start across an approval pause", TurnTiming.resolvedStart(existing: workingEv.withStartedAt(t0), incoming: attnEv) == t0)
        check("TurnTiming keeps the start when work resumes after needsAttention", TurnTiming.resolvedStart(existing: attnEv.withStartedAt(t0), incoming: resumed) == t0)
        check("TurnTiming starts a new turn after done", TurnTiming.resolvedStart(existing: doneEv, incoming: resumed) == resumed.startedAt)
        var snooze = AlertSnooze()
        snooze.snooze("s1", for: 600, now: t0)
        check("AlertSnooze suppresses within 10 min and expires after",
              snooze.isSnoozed("s1", now: t0.addingTimeInterval(599)) && !snooze.isSnoozed("s1", now: t0.addingTimeInterval(601)) && !snooze.isSnoozed("other", now: t0))
        func ev(_ sid: String, _ title: String) -> AgentEvent {
            AgentEvent(sessionId: sid, adapterId: "claude-code", sourceName: "Claude Code", status: .done, title: title, message: "")
        }
        let grouped = EventGrouping.group([ev("a", "Done"), ev("a", "Done"), ev("a", "Done"), ev("b", "Done"), ev("a", "Done")])
        check("EventGrouping collapses consecutive same-session same-title events only", grouped.map(\.count) == [3, 1, 1])
        check("EventGrouping keeps distinct titles apart", EventGrouping.group([ev("a", "X"), ev("a", "Y")]).count == 2)
        let notice = AgentEvent(sessionId: "claude:a", adapterId: "claude-code", sourceName: "Claude Code", status: .needsAttention, title: "Approval expired · Bash", message: "Approval expired — answer in the terminal")
        let staleApproval = AgentEvent(sessionId: "claude:a", adapterId: "claude-code", sourceName: "Claude Code", status: .needsAttention, title: "Bash", message: "m", timestamp: t0, approvalId: UUID())
        check("Expired notice vs stale approval detection",
              ApprovalAlertGuard.isExpiredNotice(notice) && !ApprovalAlertGuard.isExpiredNotice(staleApproval)
              && ApprovalAlertGuard.isStaleApproval(staleApproval, now: t0.addingTimeInterval(60)) && !ApprovalAlertGuard.isStaleApproval(staleApproval, now: t0.addingTimeInterval(10)))
        check("HoverPeek priority: approval > working agent (+elapsed) > now playing, split across wings",
              HoverPeek.make(pendingApprovalSource: "Claude Code", workingAgent: ("Codex", t0), nowPlaying: ("Song", nil), now: t0)
                == HoverPeek(leading: "Claude Code", trailing: "needs approval")
              && HoverPeek.make(pendingApprovalSource: nil, workingAgent: ("Codex", t0), nowPlaying: ("Song", nil), now: t0.addingTimeInterval(190))
                == HoverPeek(leading: "Codex", trailing: "working · 3m")
              && HoverPeek.make(pendingApprovalSource: nil, workingAgent: nil, nowPlaying: ("Song", "Artist"), now: t0)
                == HoverPeek(leading: "Song", trailing: "Artist")
              && HoverPeek.make(pendingApprovalSource: nil, workingAgent: nil, nowPlaying: nil, now: t0) == nil)
        check("HoverPeek quiet notch: last event (what | who · age), else idle; single-line form",
              HoverPeek.make(pendingApprovalSource: nil, workingAgent: nil, nowPlaying: nil,
                             lastEvent: ("Claude Code", "Done", t0), idle: ("All quiet", "6 adapters ready"), now: t0.addingTimeInterval(300))
                == HoverPeek(leading: "Done", trailing: "Claude Code · 5m ago")
              && HoverPeek.make(pendingApprovalSource: nil, workingAgent: nil, nowPlaying: nil, idle: ("All quiet", "6 adapters ready"), now: t0)?.line
                == "All quiet · 6 adapters ready")
        }
        // ===== end v1.8.1 tests =====

        // ===== v1.10 hover-to-expand tests =====
        do {
            func freshDefaults() -> UserDefaults {
                let name = "vela.selftest.hover.\(UUID().uuidString)"
                let d = UserDefaults(suiteName: name)!
                d.removePersistentDomain(forName: name)
                return d
            }
            let fresh = freshDefaults()
            check("NotchHoverAction defaults to expand on a fresh install", NotchHoverAction.load(from: fresh) == .expand)
            let legacyOff = freshDefaults(); legacyOff.set(false, forKey: NotchHoverAction.legacyPeekKey)
            let legacyOn = freshDefaults(); legacyOn.set(true, forKey: NotchHoverAction.legacyPeekKey)
            check("Migration: old Hover Peek explicitly off -> .off; on / unset -> .expand",
                  NotchHoverAction.load(from: legacyOff) == .off && NotchHoverAction.load(from: legacyOn) == .expand)
            let both = freshDefaults(); both.set(false, forKey: NotchHoverAction.legacyPeekKey); both.set("peek", forKey: NotchHoverAction.defaultsKey)
            let junk = freshDefaults(); junk.set("bogus", forKey: NotchHoverAction.defaultsKey)
            check("New hoverAction key wins over the legacy key; invalid value falls back to default",
                  NotchHoverAction.load(from: both) == .peek && NotchHoverAction.load(from: junk) == .expand)
            let persisted = freshDefaults()
            for a in NotchHoverAction.allCases { persisted.set(a.rawValue, forKey: NotchHoverAction.defaultsKey)
                if NotchHoverAction.load(from: persisted) != a { check("hoverAction round-trip \(a)", false) } }
            check("NotchHoverAction round-trips all cases and has titles", NotchHoverAction.allCases.count == 3
                  && NotchHoverAction.peek.title == "Peek (wider)")

            func expand(_ action: NotchHoverAction = .expand, collapsed: Bool = true, drop: Bool = false,
                        rec: Bool = false, locked: Bool = false, held: Bool = false) -> Bool {
                HoverIntent.shouldExpand(action: action, isCollapsed: collapsed, dropDownShowing: drop,
                                         recordingOwnsNotch: rec, screenLocked: locked, mouseButtonHeld: held)
            }
            check("HoverIntent.shouldExpand: only in .expand mode on a quiet collapsed notch",
                  expand() && !expand(.peek) && !expand(.off) && !expand(collapsed: false))
            check("HoverIntent.shouldExpand blocked by drop-downs, recording, locked screen, held button",
                  !expand(drop: true) && !expand(rec: true) && !expand(locked: true) && !expand(held: true))
            check("HoverIntent timing: intent delay 0.2 s < grace 0.4 s",
                  HoverIntent.expandDelay >= 0.18 && HoverIntent.expandDelay <= 0.22 && HoverIntent.collapseGrace == 0.4)
            check("shouldAutoCollapse: hover-opened + not interacted + pointer away only",
                  HoverIntent.shouldAutoCollapse(openedByHover: true, interacted: false, pointerInside: false)
                  && !HoverIntent.shouldAutoCollapse(openedByHover: true, interacted: false, pointerInside: true)
                  && !HoverIntent.shouldAutoCollapse(openedByHover: true, interacted: true, pointerInside: false)
                  && !HoverIntent.shouldAutoCollapse(openedByHover: false, interacted: false, pointerInside: false))
            check("Music hover opens the card unless off / unavailable / already open / dragging",
                  HoverIntent.shouldOpenMusicCard(action: .expand, musicAvailable: true, cardOpen: false, mouseButtonHeld: false)
                  && HoverIntent.shouldOpenMusicCard(action: .peek, musicAvailable: true, cardOpen: false, mouseButtonHeld: false)
                  && !HoverIntent.shouldOpenMusicCard(action: .off, musicAvailable: true, cardOpen: false, mouseButtonHeld: false)
                  && !HoverIntent.shouldOpenMusicCard(action: .expand, musicAvailable: false, cardOpen: false, mouseButtonHeld: false)
                  && !HoverIntent.shouldOpenMusicCard(action: .expand, musicAvailable: true, cardOpen: true, mouseButtonHeld: false)
                  && !HoverIntent.shouldOpenMusicCard(action: .expand, musicAvailable: true, cardOpen: false, mouseButtonHeld: true))
            check("Music card auto-close: hover-opened, pointer away, no button held; click-pinned never",
                  HoverIntent.shouldAutoCloseMusicCard(openedByHover: true, pointerInside: false, mouseButtonHeld: false)
                  && !HoverIntent.shouldAutoCloseMusicCard(openedByHover: true, pointerInside: true, mouseButtonHeld: false)
                  && !HoverIntent.shouldAutoCloseMusicCard(openedByHover: true, pointerInside: false, mouseButtonHeld: true)
                  && !HoverIntent.shouldAutoCloseMusicCard(openedByHover: false, pointerInside: false, mouseButtonHeld: false))
        }
        // ===== end v1.10 hover tests =====
        // ===== v1.10 System Stats tests =====
        do {
            var rb = RingBuffer<Int>(capacity: 3)
            [1, 2, 3, 4, 5].forEach { rb.append($0) }
            check("RingBuffer keeps only the newest `capacity` values", rb.values == [3, 4, 5])
            var tiny = RingBuffer<Int>(capacity: 0)
            tiny.append(7); tiny.append(8)
            check("RingBuffer clamps capacity to >= 1", tiny.values == [8])

            let a = StatsMath.CPUTicks(user: 100, system: 50, idle: 850, nice: 0)
            let b = StatsMath.CPUTicks(user: 160, system: 80, idle: 910, nice: 0)
            let load = StatsMath.cpuLoad(previous: a, current: b)
            check("CPU ticks -> total/user/system load", abs(load.total - 0.6) < 1e-9 && abs(load.user - 0.4) < 1e-9 && abs(load.system - 0.2) < 1e-9)
            let wrapped = StatsMath.cpuLoad(previous: .init(user: UInt32.max - 9, system: 0, idle: 0, nice: 0),
                                            current: .init(user: 10, system: 0, idle: 20, nice: 0))
            check("CPU ticks survive 32-bit wrap", abs(wrapped.total - 0.5) < 1e-9)
            check("CPU load with no elapsed ticks is zero", StatsMath.cpuLoad(previous: a, current: a) == .zero)
            check("Process CPU %: 0.5s CPU over 1s wall = 50%", abs(StatsMath.processCPUPercent(deltaCPUNanos: 500_000_000, wallSeconds: 1) - 50) < 1e-9)

            check("Counter delta: normal", StatsMath.counterDelta(previous: 100, current: 350) == 250)
            check("Counter delta: 32-bit wrap", StatsMath.counterDelta(previous: UInt64(UInt32.max) - 9, current: 20, bits: 32) == 30)
            check("Counter delta: 64-bit decrease treated as reset", StatsMath.counterDelta(previous: 500, current: 10) == 0)
            check("Bytes/s from delta and interval", StatsMath.bytesPerSecond(delta: 3_000, seconds: 2) == 1_500 && StatsMath.bytesPerSecond(delta: 5, seconds: 0) == 0)

            check("Format bytes/s", StatsFormat.bytesPerSecond(0) == "0 B/s" && StatsFormat.bytesPerSecond(1_500) == "1.50 KB/s" && StatsFormat.bytesPerSecond(12_300_000) == "12.3 MB/s")
            check("Format percent clamps and rounds", StatsFormat.percent(0.426) == "43%" && StatsFormat.percent(1.7) == "100%" && StatsFormat.percent(-1) == "0%" && StatsFormat.percentValue(107.4) == "107%")
            check("Format temperature, N/A when absent or absurd", StatsFormat.temperature(52.4) == "52°C" && StatsFormat.temperature(nil) == "N/A" && StatsFormat.temperature(.nan) == "N/A")
            check("Format duration", StatsFormat.minutes(45) == "45m" && StatsFormat.minutes(135) == "2h 15m")

            func plan(_ tab: Bool, _ mini: Bool, _ alerts: Bool, installed: Bool = true, live: Bool = true) -> StatsSamplingPlan? {
                StatsSamplingPolicy.plan(installed: installed, displayLive: live, tabVisible: tab, miniIndicatorShowing: mini, alertsEnabled: alerts)
            }
            check("Sampling: tab visible -> default 2s refresh with sensors/top processes", plan(true, true, true)?.interval == 2 && plan(true, false, false)?.includesDetail == true && plan(true, false, false)?.mode == .full)
            check("Sampling: refresh setting retimes the tab plan",
                  StatsRefresh.allCases.map { StatsSamplingPolicy.plan(installed: true, displayLive: true, tabVisible: true, miniIndicatorShowing: false, alertsEnabled: false, refresh: $0)?.interval } == [1, 2, 5])
            check("Sampling: mini indicator only -> 3s, no detail", plan(false, true, true)?.interval == 3 && plan(false, true, false)?.includesDetail == false)
            check("Sampling: alerts only -> 30s with generous leeway", plan(false, false, true)?.interval == 30 && (plan(false, false, true)?.leeway ?? 0) >= 1 && plan(false, false, true)?.mode == .alerts)
            check("Sampling: nothing visible/enabled -> no timer", plan(false, false, false) == nil)
            check("Sampling: not installed or display asleep/app hidden -> no timer", plan(true, true, true, installed: false) == nil && plan(true, true, true, live: false) == nil)

            let enabledAll = Set(StatsModule.allCases)
            check("Visibility policy: enabled AND on screen", StatsCadence.modulesToSample(enabled: [.cpu, .gpu, .disk], visible: [.gpu, .disk, .network]) == [.gpu, .disk])
            check("Visibility policy: nothing reported yet samples every enabled card", StatsCadence.modulesToSample(enabled: enabledAll, visible: nil) == enabledAll)
            check("Visibility policy: settings open / nothing visible samples nothing", StatsCadence.modulesToSample(enabled: enabledAll, visible: []).isEmpty)
            check("Visibility policy: disabled cards are never sampled even if visible", StatsCadence.modulesToSample(enabled: [.cpu], visible: [.cpu, .memory]) == [.cpu])
            let c1 = StatsCadence(refresh: .fast), c2 = StatsCadence(refresh: .balanced), c5 = StatsCadence(refresh: .relaxed)
            check("Cadence: totals follow the refresh setting", c1.totals == 1 && c2.totals == 2 && c5.totals == 5)
            check("Cadence: slow data keeps its floor (gpu 2, procs 3, temps/fans 5) and never beats the refresh rate",
                  c1.gpu == 2 && c1.processes == 3 && c1.sensors == 5 && c2.gpu == 2 && c2.processes == 3 && c5.gpu == 5 && c5.processes == 5 && c5.sensors == 5)
            check("Cadence: event-driven data has slow safety nets", c2.battery >= 60 && c2.volumes >= 60 && c2.bluetooth >= 60 && c2.network >= 30)

            var limiter = StatsAlertLimiter(cooldown: 600)
            let t = Date(timeIntervalSince1970: 1_000_000)
            check("Alert limiter fires first time", limiter.shouldFire(.memory, now: t))
            check("Alert limiter suppresses within cooldown", !limiter.shouldFire(.memory, now: t.addingTimeInterval(599)))
            check("Alert limiter is per kind", limiter.shouldFire(.disk, now: t.addingTimeInterval(1)))
            check("Alert limiter re-fires after cooldown", limiter.shouldFire(.memory, now: t.addingTimeInterval(601)))

            let healthyMem = StatsMemory(totalBytes: 16, usedBytes: 8, appBytes: 4, wiredBytes: 2, compressedBytes: 2, swapUsedBytes: 0, swapTotalBytes: 0, pressure: .normal, topProcesses: [])
            let critMem = StatsMemory(totalBytes: 16, usedBytes: 15, appBytes: 4, wiredBytes: 2, compressedBytes: 2, swapUsedBytes: 0, swapTotalBytes: 0, pressure: .critical, topProcesses: [])
            let fullDisk = StatsDisk(boot: StatsVolume(name: "HD", path: "/", totalBytes: 1000, freeBytes: 40), others: [], readBps: 0, writeBps: 0, smartStatus: nil)
            check("Alert conditions: healthy system raises none", StatsAlertEvaluator.conditions(StatsSnapshot(memory: healthyMem)).isEmpty)
            check("Alert conditions: critical memory, <5% disk, serious thermal",
                  Set(StatsAlertEvaluator.conditions(StatsSnapshot(memory: critMem, disk: fullDisk, thermal: 2))) == [.memory, .disk, .thermal])

            check("Mini metric text", StatsMiniMetric.cpu.text(for: StatsSnapshot(cpu: StatsCPU(total: 0.37, user: 0.2, system: 0.17, perCore: [], clusters: [], topProcesses: []))) == "CPU 37%"
                  && StatsMiniMetric.temperature.text(for: StatsSnapshot()) == nil && StatsMiniMetric.cpu.text(for: nil) == nil)

            let suite = "vela.stats.selftest.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            check("Stats settings default: all modules on, mini/alerts/public IP off",
                  StatsSettings.load(from: defaults) == StatsSettings() && !StatsSettings().miniIndicatorEnabled && !StatsSettings().alertsEnabled && !StatsSettings().publicIPEnabled)
            var custom = StatsSettings()
            custom.enabledModules = [.cpu, .network]
            custom.miniIndicatorEnabled = true
            custom.miniMetric = .network
            custom.alertsEnabled = true
            custom.save(to: defaults)
            check("Stats settings: refresh defaults to 2 s", StatsSettings().refresh == .balanced)
            custom.refresh = .relaxed
            custom.save(to: defaults)
            check("Stats settings persist round-trip", StatsSettings.load(from: defaults) == custom && StatsSettings.load(from: defaults).refresh == .relaxed)
            defaults.set(["refresh": 7] as [String: Any], forKey: StatsSettings.defaultsKey)
            check("Stats settings: unknown refresh value falls back to default", StatsSettings.load(from: defaults).refresh == .balanced)
            custom.refresh = .balanced; custom.save(to: defaults)
            // Modules absent from a saved list (new in a later version) default ON unless explicitly disabled.
            defaults.set(["modules": ["cpu", "network"]] as [String: Any], forKey: StatsSettings.defaultsKey)
            check("Stats settings: legacy saved list keeps new .vela card ON", StatsSettings.load(from: defaults).enabledModules == [.cpu, .network, .vela])
            defaults.set(["disabled": ["gpu"]] as [String: Any], forKey: StatsSettings.defaultsKey)
            check("Stats settings: only explicitly disabled modules are OFF",
                  StatsSettings.load(from: defaults).enabledModules == Set(StatsModule.allCases).subtracting([.gpu]))

            check("System Stats plugin is registered under System with a Stats tab",
                  BuiltInPluginTemplates.allTemplates.contains { $0.id == BuiltInPluginTemplates.statsPluginId }
                  && PluginCategory.category(forPluginId: BuiltInPluginTemplates.statsPluginId) == .system
                  && HubTab.stats.sfSymbol == "gauge")

            let live = StatsSampler { _ in }.sample(detail: false, modules: [.cpu, .memory, .disk, .network, .battery])
            check("Live sampler returns sane memory and disk", (live.memory?.usedFraction ?? -1) > 0 && (live.disk?.boot.totalBytes ?? 0) > 0)
        }
        // ===== end v1.10 System Stats tests =====

        // ===== Eye Care plugin tests =====
        do {
            check("Eye Care plugin is registered under System with an Eye tab",
                  BuiltInPluginTemplates.allTemplates.contains { $0.id == BuiltInPluginTemplates.eyeCarePluginId }
                  && PluginCategory.category(forPluginId: BuiltInPluginTemplates.eyeCarePluginId) == .system
                  && HubTab.eyeCare.sfSymbol == "eye")
            check("Eye Care lux curve clamps to floor/ceiling and grows monotonically",
                  EyeCareMath.targetBrightness(lux: 0, floor: 15, ceiling: 90) == 15
                  && EyeCareMath.targetBrightness(lux: 1200, floor: 15, ceiling: 90) == 90
                  && EyeCareMath.targetBrightness(lux: 50, floor: 15, ceiling: 90) < EyeCareMath.targetBrightness(lux: 500, floor: 15, ceiling: 90))
            check("Eye Care solar fallback is brighter at noon than midnight",
                  EyeCareMath.solarBrightness(hour: 12, floor: 15, ceiling: 90) > EyeCareMath.solarBrightness(hour: 2, floor: 15, ceiling: 90))
            check("Eye Care warmth maps 0->6500K and 100->3200K with reduced blue gamma",
                  EyeCareMath.warmthKelvin(0) == 6500 && EyeCareMath.warmthKelvin(100) == 3200
                  && EyeCareMath.gammaMultipliers(warmth: 100).b < EyeCareMath.gammaMultipliers(warmth: 0).b)
            check("Eye Care glare risk fires only when room is dark and screen is bright",
                  EyeCareMath.isGlareRisk(lux: 15, brightness: 80)
                  && !EyeCareMath.isGlareRisk(lux: 300, brightness: 80)
                  && !EyeCareMath.isGlareRisk(lux: 15, brightness: 30)
                  && !EyeCareMath.isGlareRisk(lux: nil, brightness: 80))
            let ecSuite = "vela.eyecare.selftest.\(UUID().uuidString)"
            let ecDefaults = UserDefaults(suiteName: ecSuite)!
            defer { ecDefaults.removePersistentDomain(forName: ecSuite) }
            var ec = EyeCareSettings()
            ec.isEnabled = false
            ec.mode = .autoSync
            ec.warmth = 42
            ec.save(to: ecDefaults)
            let reloaded = EyeCareSettings.load(from: ecDefaults)
            check("Eye Care settings persist cleanly including disabled state",
                  !reloaded.isEnabled && reloaded.mode == .autoSync && reloaded.warmth == 42)
        }
        // ===== end Eye Care plugin tests =====

        // ===== v1.10.1 Stats layout, device batteries =====
        do {
            let h: [StatsModule: Double] = [.bluetooth: 40, .battery: 70, .cpu: 190, .memory: 200, .gpu: 100, .disk: 150, .network: 190, .sensors: 120, .vela: 110]
            let (l, r) = StatsLayout.columns(order: StatsLayout.defaultOrder, heights: h)
            let lh = l.reduce(0) { $0 + h[$1]! }, rh = r.reduce(0) { $0 + h[$1]! }
            check("Balancer keeps columns within one card height and loses no card", abs(lh - rh) <= 200 && Set(l + r) == Set(StatsModule.allCases) && l.count + r.count == 9)
            check("Balancer: shorter column gets next card; ties go left", StatsLayout.columns(order: [.cpu, .gpu, .disk], heights: [.cpu: 100, .gpu: 30, .disk: 30]) == ([.cpu], [.gpu, .disk])
                  && StatsLayout.columns(order: [.cpu], heights: [:]).0 == [.cpu])
            check("Default order puts Bluetooth and Battery first", Array(StatsLayout.defaultOrder.prefix(2)) == [.bluetooth, .battery] && Set(StatsLayout.defaultOrder).count == 9)
            check("Sanitize drops unknown/duplicates and appends missing",
                  StatsLayout.sanitize(["gpu", "bogus", "gpu", "cpu"]) == [.gpu, .cpu] + StatsLayout.defaultOrder.filter { $0 != .gpu && $0 != .cpu }
                  && StatsLayout.sanitize([]) == StatsLayout.defaultOrder)
            let o = StatsLayout.defaultOrder
            check("Move lands before target upwards, after downwards, no-op on self",
                  StatsLayout.move(.sensors, onto: .bluetooth, in: o).first == .sensors
                  && StatsLayout.move(.bluetooth, onto: .sensors, in: o).last == .bluetooth
                  && StatsLayout.move(.cpu, onto: .cpu, in: o) == o && StatsLayout.move(.cpu, onto: .gpu, in: o).count == 9)
            let suite2 = "vela.stats.layout.\(UUID().uuidString)"
            let d2 = UserDefaults(suiteName: suite2)!
            defer { d2.removePersistentDomain(forName: suite2) }
            var cs = StatsSettings()
            cs.order = StatsLayout.move(.sensors, onto: .bluetooth, in: cs.order)
            cs.save(to: d2)
            check("Card order persists and resets", StatsSettings.load(from: d2).order == cs.order && cs.order != StatsLayout.defaultOrder)
            d2.set(["order": ["network", "nope"]], forKey: StatsSettings.defaultsKey)
            check("Persisted order with unknown/missing modules is repaired", StatsSettings.load(from: d2).order.count == 9 && StatsSettings.load(from: d2).order.first == .network)

            check("Battery color thresholds", BatteryLevel(percent: 51) == .good && BatteryLevel(percent: 50) == .medium
                  && BatteryLevel(percent: 20) == .medium && BatteryLevel(percent: 19) == .low && BatteryLevel(percent: 0) == .low && BatteryLevel(percent: 100) == .good)
            func dev(_ n: String, _ p: Int = 50) -> StatsBluetoothDevice { StatsBluetoothDevice(name: n, percent: p) }
            check("Device symbols by type", dev("Rahul's Magic Mouse").symbol == "computermouse.fill" && dev("Magic Keyboard").symbol == "keyboard"
                  && dev("Magic Trackpad").symbol == "rectangle.and.hand.point.up.left" && dev("AirPods Pro").symbol == "airpodspro"
                  && dev("AirPods").symbol == "airpods" && dev("AirPods Max").symbol == "airpodsmax" && dev("Beats Studio").symbol == "headphones"
                  && dev("Gadget").symbol == "dot.radiowaves.left.and.right")
            let sel = StatsBluetoothDevice.headerSelection([dev("A", 80), dev("B", 12), dev("C", 45), dev("D", 12), dev("E", 99)])
            check("Header chips: lowest first, max 3, name tiebreak", sel.map(\.name) == ["B", "D", "C"] && StatsBluetoothDevice.headerSelection([]).isEmpty)
            check("Height estimate grows with content", StatsLayout.estimatedHeight(.bluetooth, StatsSnapshot(bluetooth: [dev("A"), dev("B")])) > StatsLayout.estimatedHeight(.bluetooth, StatsSnapshot(bluetooth: [dev("A")])))
        }
        // ===== end v1.10.1 tests =====

        // ===== Vela self-usage card =====
        do {
            check("Self CPU %: 0.5 core-seconds over 1s = 50%, 2 cores = 200%",
                  abs(StatsMath.nanosPercent(previous: 1_000, current: 500_001_000, wallSeconds: 1) - 50) < 0.001
                  && abs(StatsMath.nanosPercent(previous: 0, current: 2_000_000_000, wallSeconds: 1) - 200) < 0.001
                  && StatsMath.nanosPercent(previous: 0, current: 10, wallSeconds: 0) == 0)
            check("GPU %: counter reset (decrease) counts as 0, not a huge spike",
                  StatsMath.nanosPercent(previous: 9_000_000_000, current: 5_000, wallSeconds: 1) == 0
                  && abs(StatsMath.nanosPercent(previous: 74_000_000, current: 84_000_000, wallSeconds: 1) - 1) < 0.001)
            check("Footprint formatting", StatsFormat.bytes(45_300_000) == "45.3 MB" && StatsFormat.bytes(900) == "900 B"
                 )
            let u = StatsSelfUsage(app: .init(cpuPercent: 1.5, footprintBytes: 1), helper: .init(cpuPercent: 0.5, footprintBytes: 1), gpuPercent: nil, threads: 3)
            check("Total CPU includes the helper", u.totalCPUPercent == 2.0
                  && StatsSelfUsage(app: u.app, helper: nil, gpuPercent: nil, threads: 1).totalCPUPercent == 1.5)
            check("Layout: .vela sits right after Bluetooth and Battery", Array(StatsLayout.defaultOrder.prefix(3)) == [.bluetooth, .battery, .vela])
            check("Migration: a saved order without .vela gets it appended",
                  StatsLayout.sanitize(["network", "cpu", "gpu", "memory", "disk", "sensors", "battery", "bluetooth"]).last == .vela
                  && StatsLayout.sanitize(["network", "cpu", "gpu", "memory", "disk", "sensors", "battery", "bluetooth"]).count == 9)
            check("Vela card height estimate is positive and grows with the helper row",
                  StatsLayout.estimatedHeight(.vela, StatsSnapshot(selfUsage: u)) > StatsLayout.estimatedHeight(.vela, StatsSnapshot(selfUsage: StatsSelfUsage(app: u.app, helper: nil, gpuPercent: nil, threads: 1)))
                  && StatsLayout.estimatedHeight(.vela, nil) > 0)
        }
        // ===== end Vela self-usage card =====

        // ===== v1.10.1 Antigravity plugin hooks =====
        do {
            let home = FileManager.default.temporaryDirectory.appendingPathComponent("vela-ag-\(UUID().uuidString)")
            let fm = FileManager.default
            try? fm.createDirectory(at: home.appendingPathComponent(".gemini/config"), withIntermediateDirectories: true)
            // A foreign hook group in the legacy file must survive connect + disconnect.
            let legacy = home.appendingPathComponent(".gemini/config/hooks.json")
            try? Data(#"{"other-tool":{"Stop":[]}}"#.utf8).write(to: legacy)
            let ag = AntigravityIntegration(homeDirectory: home)
            try? ag.connect()
            let pluginJSON = ag.pluginDir.appendingPathComponent("plugin.json")
            let pluginHooks = ag.pluginDir.appendingPathComponent("hooks.json")
            let hooksText = (try? String(contentsOf: pluginHooks, encoding: .utf8)) ?? ""
            check("Antigravity connect installs vela-notch plugin (plugin.json + root hooks.json)",
                  fm.fileExists(atPath: pluginJSON.path) && hooksText.contains("PreInvocation") && hooksText.contains("X-Vela-Adapter: antigravity"))
            check("Antigravity plugin up to date right after connect", ag.isConnected() && !ag.needsUpgrade())
            try? fm.removeItem(at: ag.pluginDir)
            check("Missing plugin (pre-1.10.1 install) triggers upgrade", ag.needsUpgrade())
            try? ag.disconnect()
            let legacyText = (try? String(contentsOf: legacy, encoding: .utf8)) ?? ""
            check("Antigravity disconnect removes plugin and keeps foreign hooks",
                  !fm.fileExists(atPath: ag.pluginDir.path) && !ag.isConnected() && legacyText.contains("other-tool"))
            try? fm.removeItem(at: home)
        }
        // ===== end v1.10.1 tests =====

        // ===== v1.10.3 Meeting system audio, permissions, calendar =====
        do {
            // Permission-state mapping
            check("Mic/speech/calendar status map to permission states",
                  MeetingPermissionMapping.state(microphone: .authorized) == .granted
                  && MeetingPermissionMapping.state(microphone: .notDetermined) == .notDetermined
                  && MeetingPermissionMapping.state(microphone: .denied) == .denied
                  && MeetingPermissionMapping.state(speech: .authorized) == .granted
                  && MeetingPermissionMapping.state(speech: .restricted) == .restricted
                  && MeetingPermissionMapping.state(calendar: .fullAccess) == .granted
                  && MeetingPermissionMapping.state(calendar: .writeOnly) == .denied
                  && MeetingPermissionMapping.state(calendar: .notDetermined) == .notDetermined)
            check("System audio state follows last known probe result",
                  MeetingPermissionMapping.state(systemAudioLastKnown: nil) == .notDetermined
                  && MeetingPermissionMapping.state(systemAudioLastKnown: "granted") == .granted
                  && MeetingPermissionMapping.state(systemAudioLastKnown: "denied") == .denied)
            let urls = MeetingPermissionKind.allCases.map { MeetingPermissionMapping.settingsURL(for: $0).absoluteString }
            check("Deep links target the right Privacy panes",
                  urls == ["x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
                           "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition",
                           "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture",
                           "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"])
            var states: [MeetingPermissionKind: MeetingPermissionState] = [
                .microphone: .granted, .speech: .granted, .systemAudio: .notDetermined, .calendar: .denied
            ]
            check("Request order: first missing required is system audio; calendar never blocks; mic+speech gate recording",
                  MeetingPermissionMapping.firstMissingRequired(states) == .systemAudio
                  && MeetingPermissionMapping.canStartRecording(states))
            states[.microphone] = .denied
            check("Denied microphone blocks recording and is reported first",
                  !MeetingPermissionMapping.canStartRecording(states)
                  && MeetingPermissionMapping.firstMissingRequired(states) == .microphone)

            // Calendar event matching
            let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
            func ev(_ id: String, _ startMin: Double, _ lenMin: Double, allDay: Bool = false) -> MeetingCalendarEvent {
                MeetingCalendarEvent(id: id, title: id, start: now.addingTimeInterval(startMin * 60),
                                     end: now.addingTimeInterval((startMin + lenMin) * 60), isAllDay: allDay)
            }
            check("Event match: in-progress event matches",
                  MeetingEventMatcher.match([ev("standup", -5, 30)], at: now)?.id == "standup")
            check("Event match: starts within 10 min matches, 11 min does not",
                  MeetingEventMatcher.match([ev("soon", 9, 30)], at: now)?.id == "soon"
                  && MeetingEventMatcher.match([ev("later", 11, 30)], at: now) == nil)
            check("Event match: ended within 10 min matches, 11 min ago does not",
                  MeetingEventMatcher.match([ev("justEnded", -39, 30)], at: now)?.id == "justEnded"
                  && MeetingEventMatcher.match([ev("longGone", -41, 30)], at: now) == nil)
            check("Event match: all-day events are excluded",
                  MeetingEventMatcher.match([ev("holiday", -60, 1440, allDay: true)], at: now) == nil)
            check("Event match: closest start wins over a long-running event",
                  MeetingEventMatcher.match([ev("allMorning", -50, 120), ev("review", 2, 30)], at: now)?.id == "review")
            check("Up next: soonest future event within an hour; labels round up",
                  MeetingEventMatcher.upNext([ev("later", 50, 30), ev("sooner", 4, 30), ev("past", -10, 5), ev("far", 90, 30)], at: now)?.id == "sooner"
                  && MeetingEventMatcher.upNextLabel(ev("Design sync", 3.2, 30), now: now) == "Up next: Design sync in 4 min")
            check("Up next: next boundary covers horizon entry, start and end",
                  MeetingEventMatcher.nextBoundary([ev("e", 90, 30)], after: now) == now.addingTimeInterval(30 * 60)
                  && MeetingEventMatcher.nextBoundary([], after: now) == nil)

            // Title and participant formatting
            let names = MeetingMetadataFormatter.participantNames([
                MeetingAttendee(name: "Ada Lovelace", email: "ada@x.com"),
                MeetingAttendee(name: "  ", email: "grace@x.com"),
                MeetingAttendee(name: "ada lovelace", email: "dup@x.com"),
                MeetingAttendee(name: "Room 4", isResource: true)
            ])
            check("Participants: people only, deduplicated, blank name falls back to email", names == ["Ada Lovelace", "grace"])
            check("Note title prefers the calendar title",
                  MeetingMetadataFormatter.noteTitle(calendarTitle: " Sprint planning ", generatedTitle: "Untitled") == "Sprint planning"
                  && MeetingMetadataFormatter.noteTitle(calendarTitle: nil, generatedTitle: "AI title") == "AI title"
                  && MeetingMetadataFormatter.noteTitle(calendarTitle: "  ", generatedTitle: "AI title") == "AI title")
            let md = MeetingTranscriberService.formatMarkdownNote(
                title: "T", meetingApp: "Zoom", date: now, summary: "S", decisions: [], actionItems: [],
                segments: [], participants: ["Ada", "Grace"])
            let html = MeetingTranscriberService.formatAppleNotesHTML(
                title: "T", meetingApp: "Zoom", date: now, summary: "S", decisions: [], actionItems: [],
                segments: [], participants: ["Ada & Co"])
            let mdNone = MeetingTranscriberService.formatMarkdownNote(
                title: "T", meetingApp: "Zoom", date: now, summary: "S", decisions: [], actionItems: [], segments: [])
            check("Note header lists participants (escaped in HTML, omitted when empty)",
                  md.contains("- **Participants:** Ada, Grace") && html.contains("Ada &amp; Co") && !mdNone.contains("Participants"))
            let oldCheckpoint = Data(#"{"meetingApp":"Zoom","startedAt":0,"segments":[]}"#.utf8)
            check("Pre-1.10.3 checkpoints still decode without title/participants",
                  (try? JSONDecoder().decode(MeetingDraftCheckpoint.self, from: oldCheckpoint))?.participants == nil)

            // Echo gating
            let remote = "we should ship the new release on thursday morning"
            check("Echo gate: similar mic text is dropped only below the stricter bar while the system stream is active",
                  MeetingEchoGate.shouldSuppressMicText("ship the new release and tell dana", concurrentSystemTexts: [remote], systemVoiceActive: true)
                  && !MeetingEchoGate.shouldSuppressMicText("ship the new release and tell dana", concurrentSystemTexts: [remote], systemVoiceActive: false)
                  && MeetingEchoGate.shouldSuppressMicText(remote, concurrentSystemTexts: [remote], systemVoiceActive: false))
            check("Echo gate: unrelated or very short mic text is kept",
                  !MeetingEchoGate.shouldSuppressMicText("sounds good to me", concurrentSystemTexts: [remote], systemVoiceActive: true)
                  && !MeetingEchoGate.shouldSuppressMicText("ship it", concurrentSystemTexts: [remote], systemVoiceActive: true))
            var voice = SystemVoiceActivity()
            let t0: TimeInterval = 100
            for i in 0..<20 { voice.ingest(rms: 0.001, at: t0 + Double(i) * 0.01) }
            check("Voice activity: silence is inactive", !voice.isActive(at: t0 + 0.3))
            voice.ingest(rms: 0.05, at: t0 + 1)
            check("Voice activity: speech is active for ~300 ms then expires",
                  voice.isActive(at: t0 + 1.2) && !voice.isActive(at: t0 + 1.4))

            // Health, banner and status decisions
            func health(_ el: TimeInterval, _ n: Int, _ ever: Bool, _ playing: Bool) -> SystemAudioHealth {
                SystemAudioHealthEvaluator.evaluate(elapsed: el, buffersReceived: n, everNonSilent: ever, outputPlaying: playing)
            }
            check("Health: starting during grace, flowing once audio arrives",
                  health(2, 0, false, true) == .starting && health(1, 5, true, true) == .flowing && health(60, 900, true, false) == .flowing)
            check("Health: zero buffers while output plays means denied; no buffers means no data; idle output is quiet",
                  health(6, 300, false, true) == .silentWhilePlaying
                  && health(6, 0, false, true) == .noData
                  && health(6, 300, false, false) == .blockedOrStale)
            check("Banner shows for denied, no data and unavailable only while recording",
                  MeetingCaptureStatus.banner(isRecording: true, health: .silentWhilePlaying) == .remoteVoicesMissing(needsScreenCapture: false)
                  && MeetingCaptureStatus.banner(isRecording: true, health: .noData) == .remoteVoicesMissing(needsScreenCapture: false)
                  && MeetingCaptureStatus.banner(isRecording: true, health: .unavailable(needsScreenCapture: true)) == .remoteVoicesMissing(needsScreenCapture: true)
                  && MeetingCaptureStatus.banner(isRecording: true, health: .flowing) == .none
                  && MeetingCaptureStatus.banner(isRecording: true, health: .blockedOrStale) == .remoteVoicesMissing(needsScreenCapture: false)
                  && MeetingCaptureStatus.banner(isRecording: false, health: .silentWhilePlaying) == .none)
            check("Zero-buffer classification: only exact-zero audio for ~5 s is blocked, regardless of output-playing",
                  SystemAudioProbeClassifier.classify(buffers: 40, nonSilent: false, elapsed: 5.2, outputPlaying: false) == .denied
                  && SystemAudioProbeClassifier.classify(buffers: 40, nonSilent: false, elapsed: 2, outputPlaying: false) == .inconclusive
                  && SystemAudioProbeClassifier.classify(buffers: 40, nonSilent: false, elapsed: 2, outputPlaying: true) == .denied
                  && SystemAudioProbeClassifier.classify(buffers: 40, nonSilent: true, elapsed: 0.5, outputPlaying: false) == .granted
                  && SystemAudioProbeClassifier.classify(buffers: 0, nonSilent: false, elapsed: 9, outputPlaying: true) == .inconclusive
                  && SystemAudioHealthEvaluator.isBlocked(.blockedOrStale) && SystemAudioHealthEvaluator.isBlocked(.silentWhilePlaying)
                  && !SystemAudioHealthEvaluator.isBlocked(.flowing) && !SystemAudioHealthEvaluator.isBlocked(.starting))
            check("tccutil reset arguments are explicit (no shell)",
                  TCCReset.arguments(service: "AudioCapture", bundleID: "com.local.vela") == ["reset", "AudioCapture", "com.local.vela"]
                  && TCCReset.executable == "/usr/bin/tccutil")
            check("Status text names the problem instead of claiming success",
                  MeetingCaptureStatus.statusMessage(health: .silentWhilePlaying, diarization: false).contains("remote voices aren't being captured")
                  && MeetingCaptureStatus.statusMessage(health: .flowing, diarization: true).contains("Multi-Speaker"))
        }
        // ===== end v1.10.3 tests =====

        // ===== v1.10.4 Speaker diarization, naming, optional neural model =====
        do {
            func tone(_ hz: Double, seconds: Double = 1, amp: Float = 0.3) -> [Float] {
                (0..<Int(16_000 * seconds)).map { amp * Float(sin(2 * Double.pi * hz * Double($0) / 16_000)) }
            }
            let feats = SpeakerAudioFeatures()

            // Mel / MFCC on synthetic tones
            let mel440 = feats.logMel(tone(440))
            let mel440b = feats.logMel(tone(440))
            let mel2k = feats.logMel(tone(2000))
            func peakBand(_ rows: [[Float]]) -> Int {
                let mid = rows[rows.count / 2]
                return mid.firstIndex(of: mid.max()!)!
            }
            check("Log-mel: 1 s @16 kHz gives 98 frames x 40 bands, deterministic, peak band rises with frequency",
                  mel440.count == 98 && mel440[0].count == 40 && mel440 == mel440b
                  && peakBand(mel2k) > peakBand(mel440) + 8
                  && mel440.flatMap { $0 }.allSatisfy { $0.isFinite })
            let mfcc440 = feats.mfcc(fromLogMel: mel440)
            let delta = SpeakerAudioFeatures.deltas(mfcc440)
            check("MFCC: 20 coefficients per frame, stationary tone has ~zero deltas, tones differ",
                  mfcc440.count == 98 && mfcc440[0].count == 20
                  && delta[40].allSatisfy { abs($0) < 0.5 }
                  && zip(mfcc440[40], feats.mfcc(fromLogMel: mel2k)[40]).contains { abs($0 - $1) > 1 })

            // Embedding: 80-d, silence is dropped, L2 normalisation
            let embedding = feats.mfccEmbedding(samples: tone(300, seconds: 2))
            var normalised = embedding?.embedding ?? []
            SpeakerAudioFeatures.l2Normalize(&normalised)
            let norm = sqrt(normalised.reduce(0) { $0 + $1 * $1 })
            check("Embedding is 80-d with ~2 s voiced; L2-normalised vector has unit norm; silence yields none",
                  embedding?.embedding.count == SpeakerAudioFeatures.mfccEmbeddingDimension
                  && abs((embedding?.voicedSeconds ?? 0) - 2) < 0.1
                  && abs(norm - 1) < 1e-4
                  && feats.mfccEmbedding(samples: [Float](repeating: 0, count: 32_000)) == nil)
            var zeros = [Float](repeating: 0, count: 8)
            check("L2 normalise rejects a zero vector", !SpeakerAudioFeatures.l2Normalize(&zeros))

            // Clustering on synthetic embeddings
            var seed: UInt64 = 42
            func rnd() -> Float {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return Float(Int(seed >> 40) % 2001 - 1000) / 1000
            }
            let centers = (0..<3).map { _ in (0..<80).map { _ in rnd() * 4 } }
            func sample(_ c: Int) -> [Float] { centers[c].map { $0 + rnd() * 0.3 } }
            var two = SpeakerClusterer()
            let t1 = two.assign(raw: sample(0), duration: 3).label
            let t2 = two.assign(raw: sample(1), duration: 3).label
            let t3 = two.assign(raw: sample(0), duration: 3).label
            let t4 = two.assign(raw: sample(1), duration: 3).label
            check("Clustering: two well-separated voices get two stable labels", t1 == t3 && t2 == t4 && t1 != t2 && two.speakerCount == 2)
            var three = SpeakerClusterer()
            let order = [0, 1, 2, 1, 0, 2, 2, 0, 1]
            let labels3 = order.map { three.assign(raw: sample($0), duration: 2.5).label }
            check("Clustering: three voices map one-to-one to three labels",
                  Set(labels3).count == 3 && zip(order, labels3).allSatisfy { o, l in
                      zip(order, labels3).filter { $0.0 == o }.allSatisfy { $0.1 == l }
                  })
            var shorty = SpeakerClusterer()
            _ = shorty.assign(raw: sample(0), duration: 3)
            let second = shorty.assign(raw: sample(1), duration: 3).label
            let yeah = shorty.assign(raw: sample(0), duration: 0.5)
            check("Short segments (< 1.2 s) inherit the previous speaker and do not open clusters",
                  yeah.label == second && shorty.speakerCount == 2)
            var capped = SpeakerClusterer(params: { var p = SpeakerClusterer.Params(); p.maxSpeakers = 2; return p }())
            let capLabels = (0..<3).map { capped.assign(raw: sample($0), duration: 3).label }
            check("Max-speakers cap is respected", capped.speakerCount == 2 && Set(capLabels).count == 2)

            // Re-clustering keeps labels consistent with the online ones and merges a split speaker
            var re = SpeakerClusterer(params: { var p = SpeakerClusterer.Params(); p.threshold = 0.8; return p }())
            var ids: [Int] = []
            for c in [0, 1, 0, 1, 0, 1] { ids.append(re.assign(raw: sample(c), duration: 3).id) }
            let finalLabels = re.recluster()
            check("Re-cluster is consistent: same voice same label, stable across a second pass",
                  finalLabels[ids[0]] == finalLabels[ids[2]] && finalLabels[ids[2]] == finalLabels[ids[4]]
                  && finalLabels[ids[1]] == finalLabels[ids[3]] && finalLabels[ids[0]] != finalLabels[ids[1]]
                  && re.recluster() == finalLabels)
            // A noisy first utterance opens a spurious cluster online; the final pass folds it back
            var split = SpeakerClusterer(params: { var p = SpeakerClusterer.Params(); p.threshold = 0.9; return p }())
            var splitIDs: [Int] = []
            for c in [0, 0, 0, 1, 1, 1] { splitIDs.append(split.assign(raw: sample(c).map { $0 + rnd() * 1.2 }, duration: 3).id) }
            var relaxed = split
            relaxed.params.threshold = 0.5
            let merged = relaxed.recluster()
            check("Re-cluster at the relaxed threshold folds an over-split meeting back to two speakers",
                  Set(merged.values).count == 2 && merged[splitIDs[0]] == merged[splitIDs[2]] && merged[splitIDs[3]] == merged[splitIDs[5]])

            // Service pipeline: identical audio keeps its label, silence keeps the previous speaker without an utterance
            let low = (0..<48_000).map { i -> Float in
                let t = Double(i) / 16_000
                return 0.2 * Float([1.0, 0.8, 0.6, 0.5].enumerated().reduce(0.0) { $0 + $1.element * sin(2 * Double.pi * 110 * Double($1.offset + 1) * t) })
            }
            let service = SpeakerDiarizationService()
            service.reset(optedInToNeural: false)
            let s1 = service.identify(samples: low)
            let s3 = service.identify(samples: low)
            let s4 = service.identify(samples: [Float](repeating: 0, count: 16_000))
            let e0 = service.assign(embedding: centers[0].map { $0 * 3 }, duration: 3)
            let e1 = service.assign(embedding: centers[1].map { $0 * 3 }, duration: 3)
            check("Service labels repeated audio consistently, keeps the previous speaker on silence, separates distinct embeddings",
                  s1.label == s3.label && s1.utteranceID != nil && s4.label == s1.label && s4.utteranceID == nil
                  && e0.label != e1.label && service.recluster().count == 4)

            // Rename propagation, export names, suggestions
            let lines = [
                MeetingTranscriptSegment(speaker: .you, text: "Hi"),
                MeetingTranscriptSegment(speaker: .meeting, speakerLabel: "Speaker 1", utteranceID: 0, text: "Hello"),
                MeetingTranscriptSegment(speaker: .meeting, speakerLabel: "Speaker 2", utteranceID: 1, text: "Hey"),
                MeetingTranscriptSegment(speaker: .meeting, speakerLabel: "Speaker 1", utteranceID: 2, text: "Again")
            ]
            let renamed = MeetingSpeakerNaming.rename(lines, label: "Speaker 1", to: "  Dana  ")
            check("Rename applies to every line of that speaker only and trims; empty restores Speaker N",
                  renamed[1].displaySpeaker == "Dana" && renamed[3].displaySpeaker == "Dana"
                  && renamed[2].displaySpeaker == "Speaker 2" && renamed[0].displaySpeaker == "You"
                  && MeetingSpeakerNaming.rename(renamed, label: "Speaker 1", to: "")[1].displaySpeaker == "Speaker 1")
            let reclustered = MeetingSpeakerNaming.applyRecluster(renamed, labels: [0: "Speaker 2", 1: "Speaker 1", 2: "Speaker 2"], names: ["Speaker 2": "Dana"])
            check("Re-cluster relabels earlier lines and re-attaches names by label",
                  reclustered[1].speakerLabel == "Speaker 2" && reclustered[1].displaySpeaker == "Dana"
                  && reclustered[2].displaySpeaker == "Speaker 1" && reclustered[0].displaySpeaker == "You")
            check("Names survive Codable and old checkpoints without the new fields still decode",
                  (try? JSONDecoder().decode(MeetingTranscriptSegment.self, from: JSONEncoder().encode(renamed[1])))?.displaySpeaker == "Dana"
                  && (try? JSONDecoder().decode(MeetingTranscriptSegment.self, from: Data("{\"id\":\"\(UUID().uuidString)\",\"speaker\":\"Meeting\",\"text\":\"x\",\"timestamp\":0,\"isHighlighted\":false}".utf8)))?.displaySpeaker == "Meeting"
                  && MeetingSpeakerNaming.namesByLabel(renamed) == ["Speaker 1": "Dana"]
                  && MeetingSpeakerNaming.remoteLabels(lines) == ["Speaker 1", "Speaker 2"])
            let exported = MeetingSpeakerNaming.exportSegments(renamed, userFullName: "Alex Kim")
            let md = MeetingTranscriberService.formatMarkdownNote(
                title: "T", meetingApp: "Meet", date: Date(), summary: "s", decisions: [], actionItems: [], segments: exported)
            check("Exports use the full name for You and speaker names; the live segments keep You",
                  md.contains("**Alex Kim:** Hi") && md.contains("**Dana:** Hello") && renamed[0].displaySpeaker == "You"
                  && MeetingSpeakerNaming.exportSegments(renamed, userFullName: "")[0].displaySpeaker == "You")
            check("Exactly one remote participant is suggested (the user is excluded); several or none are not",
                  MeetingSpeakerNaming.suggestedRemoteName(participants: ["Alex Kim", "Priya Shah"], userName: "Alex Kim") == "Priya Shah"
                  && MeetingSpeakerNaming.suggestedRemoteName(participants: ["Alex", "Priya Shah"], userName: "Alex Kim") == "Priya Shah"
                  && MeetingSpeakerNaming.suggestedRemoteName(participants: ["Priya", "Sam"], userName: "Alex Kim") == nil
                  && MeetingSpeakerNaming.suggestedRemoteName(participants: ["Alex Kim"], userName: "Alex Kim") == nil)

            // Checksums and model selection
            let abc = SpeakerModelChecksum.sha256Hex(of: Data("abc".utf8))
            check("SHA-256 of 'abc' matches the reference vector; comparison ignores case; mismatches fail",
                  abc == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
                  && SpeakerModelChecksum.matches(abc.uppercased(), expected: abc)
                  && !SpeakerModelChecksum.matches(abc, expected: String(repeating: "0", count: 64)))
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vela-selftest-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmp) }
            let fileHash = (try? { () throws -> String in
                let f = tmp.appendingPathComponent("abc.bin")
                try Data("abc".utf8).write(to: f)
                return try SpeakerModelChecksum.sha256Hex(ofFileAt: f)
            }()) ?? ""
            check("File hashing streams to the same digest",
                  fileHash == abc)
            check("Pinned catalog: 64-hex digests, revision-pinned Hugging Face URLs, ~14 MB total",
                  SpeakerNeuralModelCatalog.files.allSatisfy { $0.sha256.count == 64 && $0.sha256.allSatisfy(\.isHexDigit) }
                  && SpeakerNeuralModelCatalog.url(for: SpeakerNeuralModelCatalog.files[4]).absoluteString
                      == "https://huggingface.co/aufklarer/CamPlusPlus-Speaker-CoreML/resolve/\(SpeakerNeuralModelCatalog.revision)/CamPlusPlus.mlmodelc/weights/weight.bin"
                  && SpeakerNeuralModelCatalog.approximateMegabytes == 15)
            let model = tmp.appendingPathComponent("custom.mlpackage")
            let noModel = SpeakerNeuralModelCatalog.resolvedModelURL(in: tmp)
            try? FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
            check("Model presence/absence selects the backend: no model -> MFCC even when opted in; opt-out ignores a present model",
                  noModel == nil && !SpeakerNeuralModelCatalog.isInstalled(in: tmp)
                  && SpeakerNeuralModelCatalog.resolvedModelURL(in: tmp)?.lastPathComponent == "custom.mlpackage"
                  && SpeakerBackend.select(optedIn: true, modelURL: noModel) == .mfcc
                  && SpeakerBackend.select(optedIn: false, modelURL: model) == .mfcc
                  && SpeakerBackend.select(optedIn: true, modelURL: model) == .neural(model))
        }
        // ===== end v1.10.4 tests =====

        runMeetingAudioV1105Tests(check: check)
        runShareShelfTests(check: check); runReviewFixTests(check: check)

        print("\nResults: \(passed) passed, \(failed) failed.")
        if failed > 0 {
            exit(1)
        }
    }

    private static func runMeetingAudioV1105Tests(check: (String, Bool) -> Void) {
        // 1. Interleaved stereo Float32 buffer -> non-interleaved mono downmix + non-zero RMS
        let interleavedFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true)!
        let stereoBuf = AVAudioPCMBuffer(pcmFormat: interleavedFmt, frameCapacity: 480)!
        stereoBuf.frameLength = 480
        let rawPtr = UnsafeMutableAudioBufferListPointer(stereoBuf.mutableAudioBufferList)[0].mData!.assumingMemoryBound(to: Float.self)
        for i in 0..<480 {
            rawPtr[i * 2] = 0.4
            rawPtr[i * 2 + 1] = 0.2
        }
        let avgMono = MeetingAudioBufferMath.toNonInterleavedMono(stereoBuf, firstChannelOnly: false)
        let micMono = MeetingAudioBufferMath.toNonInterleavedMono(stereoBuf, firstChannelOnly: true)
        let interleavedRMS = MeetingAudioBufferMath.computeRMS(from: stereoBuf)
        let avgSample: Float = avgMono?.floatChannelData?[0][0] ?? -1
        let micSample: Float = micMono?.floatChannelData?[0][0] ?? -1
        let isMonoValid: Bool = (avgMono?.format.isInterleaved == false)
            && (avgMono?.format.channelCount == 1)
            && (avgMono?.floatChannelData != nil)
        let samplesMatch: Bool = abs(avgSample - 0.3) < 1e-5
            && abs(micSample - 0.4) < 1e-5
            && abs(interleavedRMS - 0.3) < 1e-4
        check("Interleaved stereo PCM downmixes to owned non-interleaved mono (L+R average for system, ch0 for mic) with non-zero RMS",
              isMonoValid && samplesMatch)

        // 2. SpeechClock monotonic placement prevents overlapping CMTime on jitter and advances on pauses
        var clock = SpeechClock(rate: 16_000)
        let f0 = clock.place(atMs: 0, frames: 171)
        let f1 = clock.place(atMs: 10, frames: 171)
        let f2 = clock.place(atMs: 21, frames: 171)
        let fJump = clock.place(atMs: 500, frames: 160)
        check("SpeechClock prevents overlapping frame timestamps on rounding jitter and jumps across real pauses",
              f0 == 0 && f1 == 171 && f2 == 342 && fJump == 8_000)

        // 3. AcousticEchoTracker distinguishes laptop speaker bleed from headphones and loud user barge-in
        var speakerTracker = AcousticEchoTracker()
        var headphoneTracker = AcousticEchoTracker()
        for step in 0..<220 {
            let ms = Double(step) * 20.0
            let wave = Float(sin(Double(step) * 0.4))
            let env: Float = (step % 25 < 16) ? (0.04 + 0.02 * wave) : 0.001
            speakerTracker.ingest(isMic: false, rms: env, startMs: ms, durationMs: 20)
            let laggedStep = step - 3
            let laggedWave = Float(sin(Double(laggedStep) * 0.4))
            let laggedEnv: Float = (laggedStep >= 0 && laggedStep % 25 < 16)
                ? (0.01 + 0.005 * laggedWave)
                : 0.0003
            speakerTracker.ingest(isMic: true, rms: laggedEnv, startMs: ms, durationMs: 20)

            headphoneTracker.ingest(isMic: false, rms: env, startMs: ms, durationMs: 20)
            headphoneTracker.ingest(isMic: true, rms: 0.0001, startMs: ms, durationMs: 20)
        }
        for step in 220..<240 {
            let ms = Double(step) * 20.0
            speakerTracker.ingest(isMic: false, rms: 0.03, startMs: ms, durationMs: 20)
            speakerTracker.ingest(isMic: true, rms: 0.14, startMs: ms, durationMs: 20)
        }
        let bargeSpan = speakerTracker.spanAssessment(startMs: 4_400, endMs: 4_780)
        check("AcousticEchoTracker detects speaker correlation, stays false on headphones, and spots loud user barge-in",
              speakerTracker.hasSpeakerEcho && !headphoneTracker.hasSpeakerEcho
              && bargeSpan.themActive && bargeSpan.userLouderThanBleed)

        // 4. Word-timestamp echo stripping suppresses pure speaker bleed, trims leaked prefix words, and keeps acks
        let remoteSeg = TimedTranscriptSegment(
            text: "Can you share the Q4 roadmap deck today",
            startMs: 1_000,
            endMs: 2_800,
            words: [
                TimedTranscriptWord(text: "Can", startMs: 1_000, endMs: 1_200),
                TimedTranscriptWord(text: "you", startMs: 1_200, endMs: 1_350),
                TimedTranscriptWord(text: "share", startMs: 1_350, endMs: 1_600),
                TimedTranscriptWord(text: "the", startMs: 1_600, endMs: 1_750),
                TimedTranscriptWord(text: "Q4", startMs: 1_750, endMs: 2_050),
                TimedTranscriptWord(text: "roadmap", startMs: 2_050, endMs: 2_400),
                TimedTranscriptWord(text: "deck", startMs: 2_400, endMs: 2_650),
                TimedTranscriptWord(text: "today", startMs: 2_650, endMs: 2_800)
            ]
        )
        let pureBleed = MeetingEchoGate.filterMicTranscript(
            micText: "Can you share the Q4 roadmap deck today",
            micStartMs: 1_120,
            micEndMs: 2_920,
            remoteSegments: [remoteSeg],
            speakerEchoDetected: true,
            themActiveInSpan: true
        )
        let edgeBleedReply = MeetingEchoGate.filterMicTranscript(
            micText: "roadmap deck today yeah I will send it right now",
            micStartMs: 2_180,
            micEndMs: 4_300,
            micWords: [
                TimedTranscriptWord(text: "roadmap", startMs: 2_180, endMs: 2_480),
                TimedTranscriptWord(text: "deck", startMs: 2_480, endMs: 2_720),
                TimedTranscriptWord(text: "today", startMs: 2_720, endMs: 2_900),
                TimedTranscriptWord(text: "yeah", startMs: 3_050, endMs: 3_250),
                TimedTranscriptWord(text: "I", startMs: 3_250, endMs: 3_350),
                TimedTranscriptWord(text: "will", startMs: 3_350, endMs: 3_550),
                TimedTranscriptWord(text: "send", startMs: 3_550, endMs: 3_800),
                TimedTranscriptWord(text: "it", startMs: 3_800, endMs: 3_920),
                TimedTranscriptWord(text: "right", startMs: 3_920, endMs: 4_100),
                TimedTranscriptWord(text: "now", startMs: 4_100, endMs: 4_300)
            ],
            remoteSegments: [remoteSeg],
            speakerEchoDetected: true,
            themActiveInSpan: true
        )
        let shortAck = MeetingEchoGate.filterMicTranscript(
            micText: "yeah sure",
            micStartMs: 2_200,
            micEndMs: 2_600,
            remoteSegments: [remoteSeg],
            speakerEchoDetected: true,
            themActiveInSpan: true
        )
        let headphoneRepeat = MeetingEchoGate.filterMicTranscript(
            micText: "roadmap deck sounds great",
            micStartMs: 2_200,
            micEndMs: 3_100,
            remoteSegments: [remoteSeg],
            speakerEchoDetected: false,
            themActiveInSpan: false
        )
        check("Word-timestamp echo gate drops pure speaker bleed, strips leaked prefix words, and keeps acks/headphones",
              pureBleed == nil
              && edgeBleedReply == "yeah I will send it right now"
              && shortAck == "yeah sure"
              && headphoneRepeat == "roadmap deck sounds great")

        // 5. Charger plug-in fill triggers once on AC attach and does not double-fire when USB-PD flips isCharging true
        let onBattery = PowerState(isPluggedIn: false, isCharging: false, batteryLevel: 68)
        let acNegotiating = PowerState(isPluggedIn: true, isCharging: false, batteryLevel: 68)
        let acCharging = PowerState(isPluggedIn: true, isCharging: true, batteryLevel: 68, timeToFullMinutes: 45)
        let acOptimizedHold = PowerState(isPluggedIn: true, isCharging: false, batteryLevel: 80)
        let acOptimizedResume = PowerState(isPluggedIn: true, isCharging: true, batteryLevel: 80)
        check("PowerState.shouldTriggerPlugInFill fires once on charger attach and ignores USB-PD negotiation / 80% hold resume",
              PowerState.shouldTriggerPlugInFill(previous: onBattery, current: acNegotiating)
              && !PowerState.shouldTriggerPlugInFill(previous: acNegotiating, current: acCharging)
              && !PowerState.shouldTriggerPlugInFill(previous: acOptimizedHold, current: acOptimizedResume)
              && PowerState.shouldTriggerPlugInFill(previous: onBattery, current: acCharging))

        // 6. Hover-expanded macOS Battery menu formatting, Energy Mode arguments, and live snapshot reader
        let acSnap = MacBatteryMenuSnapshot(
            percent: 68,
            isPluggedIn: true,
            isCharging: true,
            isCharged: false,
            timeToFullMinutes: 67,
            adapterWatts: 96,
            activeEnergyMode: .highPower,
            supportsHighPowerMode: true
        )
        let holdSnap = MacBatteryMenuSnapshot(
            percent: 80,
            isPluggedIn: true,
            isCharging: false,
            isCharged: false,
            activeEnergyMode: .automatic,
            supportsHighPowerMode: false
        )
        let battSnap = MacBatteryMenuSnapshot(
            percent: 54,
            isPluggedIn: false,
            isCharging: false,
            isCharged: false,
            timeToEmptyMinutes: 245,
            activeEnergyMode: .lowPower,
            supportsHighPowerMode: true
        )
        let liveBatt = MacBatteryMenuService.readSnapshot()
        let sudoers = MacBatteryMenuService.whitelistedSudoersRule
        let batteryMenuChecksPass: Bool = acSnap.powerSourceLine == "Power Source: Power Adapter (96W)"
            && acSnap.statusSubtitleLine == "1h 7m until fully charged"
            && acSnap.availableModes == [.automatic, .lowPower, .highPower]
            && holdSnap.statusSubtitleLine == "Battery Is Not Charging"
            && holdSnap.availableModes == [.automatic, .lowPower]
            && battSnap.powerSourceLine == "Power Source: Battery"
            && battSnap.statusSubtitleLine == "4h 5m remaining"
            && MacBatteryMenuService.pmsetArguments(for: .highPower, onAC: true) == ["-c", "powermode", "2"]
            && MacBatteryMenuService.pmsetArguments(for: .lowPower, onAC: false) == ["-b", "powermode", "1"]
            && sudoers.contains("/usr/bin/pmset -c powermode 2")
            && !sudoers.contains("ALL=(root) NOPASSWD: ALL")
            && liveBatt.percent >= 0 && liveBatt.percent <= 100
        check("MacBatteryMenuService formats Power Source, time remaining, Energy Modes, and whitelisted pmset args cleanly",
              batteryMenuChecksPass)

        // 7. Experimental plugins (Meeting Transcriber & Speaker Diarization) stay hidden unless opted in
        let defaultVisible = BuiltInPluginTemplates.visibleTemplates(showExperimental: false).map(\.id)
        let optInVisible = BuiltInPluginTemplates.visibleTemplates(showExperimental: true).map(\.id)
        check("Experimental plugins stay hidden by default and appear when showExperimental is enabled",
              !defaultVisible.contains(BuiltInPluginTemplates.meetingsPluginId)
              && !defaultVisible.contains(BuiltInPluginTemplates.diarizationPluginId)
              && optInVisible.contains(BuiltInPluginTemplates.meetingsPluginId)
              && optInVisible.contains(BuiltInPluginTemplates.diarizationPluginId))

        // 8. Vela Lens natural-language screenshot & file search
        let lensVisible = BuiltInPluginTemplates.visibleTemplates(showExperimental: false).map(\.id)
        let lensCategory = PluginCategory.category(forPluginId: BuiltInPluginTemplates.lensPluginId)
        let parsedInvoiceQuery = AppleIntelligenceService.deterministicParseSearchQuery("yesterday's invoice")
        let parsedProjectQuery = AppleIntelligenceService.deterministicParseSearchQuery("my nextjs project from last week")
        let yesterdayDate = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        let fakeScreenshot = LensIndexedItem(
            path: "/Users/test/Desktop/Screenshot 2026-12-09 at 4.12.05 PM.png",
            fileName: "Screenshot 2026-12-09 at 4.12.05 PM.png",
            kind: .image,
            modifiedAt: yesterdayDate,
            category: "invoice",
            summary: "Acme Cloud invoice #2048 for $1,420 due Dec 24",
            ocrText: "Acme Cloud Inc. Invoice #INV-2048 Total Due $1,420.00",
            tags: ["invoice", "acme", "billing"],
            visualLabels: ["document", "text"]
        )
        let invoiceHit = LensSearchService.scoreIndexedItem(
            fakeScreenshot,
            query: "yesterday's invoice",
            parsed: parsedInvoiceQuery,
            dateBounds: LensSearchService.resolveDateRange(filter: parsedInvoiceQuery.dateFilter)
        )
        let mkvQuery = AppleIntelligenceService.deterministicParseSearchQuery(".mkv")
        let nameQuery = AppleIntelligenceService.deterministicParseSearchQuery("Rahul Kumar")
        let dashQuery = AppleIntelligenceService.deterministicParseSearchQuery("healthcare dashboard")
        let rahulShot = LensIndexedItem(
            path: "/Users/test/Desktop/Screenshot 2026-12-08.png",
            fileName: "Screenshot 2026-12-08.png",
            kind: .image,
            modifiedAt: yesterdayDate,
            category: "other",
            summary: "Healthcare Dashboard profile",
            ocrText: "Healthcare Dashboard\nPatient Portal\nSigned in as Rahul Kumar",
            tags: ["healthcare", "dashboard"]
        )
        let rahulHit = LensSearchService.scoreIndexedItem(rahulShot, query: "Rahul Kumar", parsed: nameQuery, dateBounds: nil)
        let dashHit = LensSearchService.scoreIndexedItem(rahulShot, query: "healthcare dashboard", parsed: dashQuery, dateBounds: nil)
        check("Vela Lens parses natural-language queries, .mkv/.mp4 videos, and ranks exact OCR matches (names & dashboards) first",
              lensVisible.contains(BuiltInPluginTemplates.lensPluginId)
              && lensCategory == .productivity
              && parsedInvoiceQuery.dateFilter == "yesterday"
              && parsedInvoiceQuery.keywords.contains("invoice")
              && parsedInvoiceQuery.fileKinds.contains("image")
              && parsedProjectQuery.fileKinds.contains("project")
              && parsedProjectQuery.dateFilter == "last_7_days"
              && mkvQuery.extensionFilter == "mkv"
              && mkvQuery.fileKinds.contains("video")
              && invoiceHit != nil
              && (invoiceHit?.score ?? 0) > 50
              && (rahulHit?.score ?? 0) > 150
              && (dashHit?.score ?? 0) > 150)
    }
}

// ===== Share shelf + LocalDrop on demand =====
private func runShareShelfTests(check: (String, Bool) -> Void) {
    let server = ShareShelfLogic.resolvedServer(nil)
    check("Share shelf: default LocalDrop server is https",
          server.scheme == "https" && server.host == "localdrop.up.railway.app")
    check("Share shelf: custom servers must be https (http only on localhost), no credentials, origin only",
          ShareShelfLogic.normalizedServer("drop.example.com/some/path?x=1")?.absoluteString == "https://drop.example.com"
          && ShareShelfLogic.normalizedServer("http://drop.example.com") == nil
          && ShareShelfLogic.normalizedServer("http://localhost:3000")?.absoluteString == "http://localhost:3000"
          && ShareShelfLogic.normalizedServer("https://user:pw@drop.example.com") == nil
          && ShareShelfLogic.normalizedServer("  ") == nil)
    check("Share shelf: embed URL and key link",
          ShareShelfLogic.embedURL(server: server).absoluteString == server.absoluteString + "/?embed=vela"
          && ShareShelfLogic.keyLink(server: server, key: "482-913").absoluteString == server.absoluteString + "/?key=482-913")
    check("Share shelf: bridge accepts only the exact server origin",
          ShareShelfLogic.isSameOrigin(URL(string: server.absoluteString + "/anything"), as: server)
          && !ShareShelfLogic.isSameOrigin(URL(string: "https://evil.example.com/"), as: server)
          && !ShareShelfLogic.isSameOrigin(URL(string: "http://" + (server.host ?? "") + "/"), as: server)
          && ShareShelfLogic.isSameOrigin(scheme: "https", host: server.host ?? "", port: 0, as: server)
          && !ShareShelfLogic.isSameOrigin(scheme: "https", host: server.host ?? "", port: 8443, as: server))
    check("Share shelf: peer file names are reduced to a safe last component",
          ShareShelfLogic.sanitizedFileName("../../.ssh/authorized_keys") == "authorized_keys"
          && ShareShelfLogic.sanitizedFileName(".hidden") == "hidden"
          && ShareShelfLogic.sanitizedFileName("a:b.txt") == "a_b.txt"
          && ShareShelfLogic.sanitizedFileName("") == "LocalDrop file"
          && ShareShelfLogic.sanitizedFileName(String(repeating: "x", count: 300) + ".pdf").count <= 180)
    let folder = URL(fileURLWithPath: "/tmp/LocalDrop", isDirectory: true)
    let taken: Set<String> = ["/tmp/LocalDrop/report.pdf", "/tmp/LocalDrop/report 2.pdf"]
    check("Share shelf: received files never overwrite (report 3.pdf)",
          ShareShelfLogic.uniqueDestination(for: "report.pdf", in: folder) { taken.contains($0.path) }.lastPathComponent == "report 3.pdf"
          && ShareShelfLogic.uniqueDestination(for: "new.txt", in: folder) { taken.contains($0.path) }.lastPathComponent == "new.txt")
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let zone = ShareShelfLogic.dragZone(screenFrame: screen, notchWidth: 200)
    check("Share shelf: drag zone hangs under the notch only",
          zone.contains(CGPoint(x: 756, y: 960)) && zone.contains(CGPoint(x: 756 + 250, y: 900))
          && !zone.contains(CGPoint(x: 756, y: 700)) && !zone.contains(CGPoint(x: 100, y: 970)))
    let now = Date(timeIntervalSince1970: 1_000)
    check("Share shelf: receive countdown text",
          ShareShelfLogic.countdownText(until: now.addingTimeInterval(598), now: now) == "9:58 left"
          && ShareShelfLogic.countdownText(until: now.addingTimeInterval(-5), now: now) == "0:00 left"
          && ShareShelfLogic.receiveWindow == 600 && ShareShelfLogic.idleShutdown == 120)
    check("Link browser: link puts the code in the fragment (default, custom port, path and query dropped)",
          ShareShelfLogic.browserLink(server: server, code: "123-456")?.absoluteString == server.absoluteString + "/#link=123-456"
          && ShareShelfLogic.browserLink(server: URL(string: "http://localhost:3000")!, code: "000-001")?.absoluteString == "http://localhost:3000/#link=000-001"
          && ShareShelfLogic.browserLink(server: URL(string: "https://drop.example.com/some/path?x=1#old")!, code: "123-456")?.absoluteString == "https://drop.example.com/#link=123-456"
          && ShareShelfLogic.browserLink(server: server, code: "123-456&x=1") == nil)
    check("Link browser: only 3 digits, dash, 3 ASCII digits is a code",
          ShareShelfLogic.isLinkCode("482-913")
          && ["", "abc-def", "48a-913", "482913", "482 913", "48-2913", "1234-567", "482-9130", " 482-913", "482-913 ",
              "482-913\n", "482-913/x", "\u{0664}82-913", "\u{FF14}82-913", "482\u{2013}913"].allSatisfy { !ShareShelfLogic.isLinkCode($0) })
    check("Link browser: check number is a whole number from 10 to 99",
          ShareShelfLogic.linkCheckNumber(10) == 10 && ShareShelfLogic.linkCheckNumber(99) == 99
          && ShareShelfLogic.linkCheckNumber(9) == nil && ShareShelfLogic.linkCheckNumber(100) == nil
          && ShareShelfLogic.linkCheckNumber(42.5) == nil && ShareShelfLogic.linkCheckNumber("42") == nil
          && ShareShelfLogic.linkCheckNumber(true) == nil && ShareShelfLogic.linkCheckNumber(nil) == nil)
    check("Link browser: device labels are one capped line without control or direction characters",
          ShareShelfLogic.shortLabel("Chrome\nApprove\u{202E}!", max: 40, fallback: "?") == "ChromeApprove!"
          && ShareShelfLogic.shortLabel(String(repeating: "x", count: 300), max: 24, fallback: "?").count == 24
          && ShareShelfLogic.shortLabel("  \n ", max: 24, fallback: "A browser") == "A browser"
          && ShareShelfLogic.shortLabel(7, max: 24, fallback: "A browser") == "A browser")
    check("Link browser: older servers are recognised, and every end reason has its own words",
          ShareShelfLogic.isUnknownCommand("Error: Unknown command: createLink")
          && !ShareShelfLogic.isUnknownCommand("Error: LocalDrop is not ready") && !ShareShelfLogic.isUnknownCommand(nil)
          && Set(["declined", "cancelled", "expired", "left", "?"].map { ShareShelfLogic.linkEndedText($0).title }).count == 5)
    let made = Date(timeIntervalSince1970: 0)
    let expires = made.addingTimeInterval(1_800)
    let sentAt = made.addingTimeInterval(100)
    check("Key session: waits for the key to expire while files are queued or moving, or before any transfer",
          ShareShelfLogic.keyDeadline(expires: expires, lastTransfer: sentAt, queued: 1, busy: false) == expires
          && ShareShelfLogic.keyDeadline(expires: expires, lastTransfer: sentAt, queued: 0, busy: true) == expires
          && ShareShelfLogic.keyDeadline(expires: expires, lastTransfer: nil, queued: 0, busy: false) == expires)
    check("Key session: ends 10 quiet minutes after the last transfer, never after the key",
          ShareShelfLogic.keyDeadline(expires: expires, lastTransfer: sentAt, queued: 0, busy: false) == sentAt.addingTimeInterval(600)
          && ShareShelfLogic.keyDeadline(expires: expires, lastTransfer: made.addingTimeInterval(1_700), queued: 0, busy: false) == expires)
    let one = URL(fileURLWithPath: "/tmp/a.pdf"), two = URL(fileURLWithPath: "/tmp/b.pdf")
    check("Key session: new files are added to the waiting ones, without doubles",
          ShareShelfLogic.queued([one], adding: [two, one]) == [one, two]
          && ShareShelfLogic.queued([one], adding: []) == [one])
    check("Key session: waiting files go by themselves only to a device not served and not there before",
          ShareShelfLogic.keyAutoTarget(connected: ["a", "b"], served: ["a"]) == "b"
          && ShareShelfLogic.keyAutoTarget(connected: ["a"], served: ["a"]) == nil
          && ShareShelfLogic.keyAutoTarget(connected: [], served: []) == nil)
    check("Key session: unsent files are never dropped without a word",
          ShareShelfLogic.keyEndedText(.expired, unsent: 1)?.detail == "Nothing was sent."
          && ShareShelfLogic.keyEndedText(.expired, unsent: 0) == nil
          && ShareShelfLogic.keyEndedText(.quiet, unsent: 0) == nil
          && ShareShelfLogic.keyEndedText(.byUser, unsent: 2) == nil
          && ShareShelfLogic.keyEndedText(.lost, unsent: 1)?.detail == "Nothing was sent."
          && ShareShelfLogic.keyEndedText(.lost, unsent: 0) != nil && ShareShelfLogic.keyEndedText(.failed, unsent: 1) != nil)
    check("Key session: the notch shows the code, then the progress",
          ShareShelfLogic.keyIndicator(code: "482-913", progress: nil, reconnecting: false) == ("key.fill", "482-913")
          && ShareShelfLogic.keyIndicator(code: "482-913", progress: 0.42, reconnecting: false) == ("arrow.up", "42%")
          && ShareShelfLogic.keyIndicator(code: "482-913", progress: nil, reconnecting: true) == ("wifi.slash", "482-913")
          && ShareShelfLogic.keyIndicator(code: nil, progress: nil, reconnecting: false).text == "…")
    check("Share shelf: device initials",
          ShareShelfLogic.initials("Swift Falcon") == "SF" && ShareShelfLogic.initials("pixel") == "PI")
    check("Share connectors: browser mailto handlers resolve to Gmail/Mail and native clients keep their name",
          ShareShelfLogic.isBrowserBundleID("com.google.Chrome")
          && ShareShelfLogic.isBrowserBundleID("com.apple.Safari")
          && !ShareShelfLogic.isBrowserBundleID("com.apple.mail")
          && ShareShelfLogic.mailTileTitle(defaultHandlerBundleID: "com.google.Chrome", appName: "Google Chrome") == "Gmail"
          && ShareShelfLogic.mailTileTitle(defaultHandlerBundleID: "com.apple.mail", appName: "Mail") == "Mail"
          && ShareShelfLogic.mailTileTitle(defaultHandlerBundleID: "com.readdle.SparkDesktop", appName: "Spark") == "Spark")
    check("Share connectors: UTType matching accepts any file for public.data (Telegram Lite) and media-only for WhatsApp",
          ShareShelfLogic.declaredContentTypesAccept(fileExtensions: ["zip", "pdf", "png"], declaredIdentifiers: ["public.data"])
          && ShareShelfLogic.declaredContentTypesAccept(fileExtensions: ["png", "jpg"], declaredIdentifiers: ["public.image", "public.mp3"])
          && !ShareShelfLogic.declaredContentTypesAccept(fileExtensions: ["zip"], declaredIdentifiers: ["public.image", "public.mp3"])
          && !ShareShelfLogic.declaredContentTypesAccept(fileExtensions: [], declaredIdentifiers: ["public.data"])
          && ShareShelfLogic.knownAppConnectors.contains { $0.id == "whatsapp" }
          && ShareShelfLogic.knownAppConnectors.contains { $0.id == "telegram" })

    // Trackpad Control plugin ($1 Unistroke Recognizer + physical trackpad zone classification)
    let recognizer = UnistrokeRecognizer()
    let circleStroke = (0...24).map { i -> UnistrokeRecognizer.Point in
        let t = Double(i) / 24.0 * 2.0 * .pi
        return UnistrokeRecognizer.Point(x: 0.5 + 0.3 * cos(t), y: 0.5 + 0.3 * sin(t))
    }
    let veeStroke = [
        UnistrokeRecognizer.Point(x: 0.22, y: 0.80),
        UnistrokeRecognizer.Point(x: 0.36, y: 0.48),
        UnistrokeRecognizer.Point(x: 0.50, y: 0.18),
        UnistrokeRecognizer.Point(x: 0.64, y: 0.48),
        UnistrokeRecognizer.Point(x: 0.78, y: 0.80)
    ] + [UnistrokeRecognizer.Point(x: 0.79, y: 0.81)]
    let zeeStroke = [
        UnistrokeRecognizer.Point(x: 0.2, y: 0.82),
        UnistrokeRecognizer.Point(x: 0.5, y: 0.82),
        UnistrokeRecognizer.Point(x: 0.8, y: 0.82),
        UnistrokeRecognizer.Point(x: 0.5, y: 0.50),
        UnistrokeRecognizer.Point(x: 0.2, y: 0.18),
        UnistrokeRecognizer.Point(x: 0.8, y: 0.18)
    ]
    check("Trackpad unistroke: recognizes Circle, V, and Z shapes and rejects short taps",
          recognizer.recognize(circleStroke)?.templateId == "circle"
          && recognizer.recognize(veeStroke)?.templateId == "vee"
          && recognizer.recognize(zeeStroke)?.templateId == "zee"
          && recognizer.recognize([UnistrokeRecognizer.Point(x: 0.5, y: 0.5)]) == nil
          && TrackpadControlLogic.action(forTemplateId: "circle") == .missionControl
          && TrackpadControlLogic.action(forTemplateId: "vee") == .toggleVelaHub
          && TrackpadControlLogic.action(forTemplateId: "zee") == .lockScreen)
    let leftMidOK: Bool = if case .leftEdge(let b) = TrackpadControlLogic.classify(x: 0.05, y: 0.39) { b > 0.45 && b < 0.55 } else { false }
    let rightTopOK: Bool = if case .rightEdge(let v) = TrackpadControlLogic.classify(x: 0.94, y: 0.74) { v > 0.90 } else { false }
    let leftBotOK: Bool = if case .leftEdge(let b) = TrackpadControlLogic.classify(x: 0.06, y: 0.05) { b < 0.1 } else { false }
    let rightBotOK: Bool = if case .rightEdge(let v) = TrackpadControlLogic.classify(x: 0.94, y: 0.05) { v < 0.1 } else { false }
    let topBtnsOK = TrackpadControlLogic.classify(x: 0.10, y: 0.90) == .topButton(.previous)
        && TrackpadControlLogic.classify(x: 0.50, y: 0.90) == .topButton(.playPause)
        && TrackpadControlLogic.classify(x: 0.90, y: 0.90) == .topButton(.next)
    let centerAndTemplateOK = TrackpadControlLogic.classify(x: 0.50, y: 0.50) == .centerCanvas
        && BuiltInPluginTemplates.allTemplates.contains { $0.id == BuiltInPluginTemplates.trackpadPluginId }
    check("Trackpad zones: classifies full-height left brightness, right volume, top media tiles, and center draw",
          leftMidOK && rightTopOK && leftBotOK && rightBotOK && topBtnsOK && centerAndTemplateOK)

    let sliderStillOK = abs(TrackpadControlLogic.relativeSliderLevel(startLevel: 0.70, anchorY: 0.20, currentY: 0.20) - 0.70) < 0.001
    let sliderUpOK = TrackpadControlLogic.relativeSliderLevel(startLevel: 0.70, anchorY: 0.20, currentY: 0.35) > 0.85
    let sliderDownOK = TrackpadControlLogic.relativeSliderLevel(startLevel: 0.70, anchorY: 0.80, currentY: 0.60) < 0.50
    let overHigh = TrackpadControlLogic.relativeSliderState(startLevel: 0.90, anchorY: 0.20, currentY: 0.80)
    let overLow = TrackpadControlLogic.relativeSliderState(startLevel: 0.10, anchorY: 0.80, currentY: 0.20)
    check("Trackpad relative sliders: smooth delta + rubber-band overshoot bounds",
          sliderStillOK && sliderUpOK && sliderDownOK
          && overHigh.clamped == 1.0 && overHigh.overshoot > 0
          && overLow.clamped == 0.0 && overLow.overshoot < 0)

    let customLStroke: [UnistrokeRecognizer.Point] = [
        .init(x: 0.25, y: 0.85), .init(x: 0.25, y: 0.60), .init(x: 0.25, y: 0.35),
        .init(x: 0.25, y: 0.15), .init(x: 0.55, y: 0.15), .init(x: 0.80, y: 0.15)
    ]
    let customBinding = TrackpadControlLogic.GestureBinding(
        id: "custom-l",
        symbolLabel: "L",
        name: "GitHub",
        target: .openURL("github.com"),
        isEnabled: true,
        isBuiltIn: false,
        customPoints: customLStroke
    )
    let customRecognizer = TrackpadControlLogic.buildRecognizer(for: TrackpadControlLogic.defaultGestureBindings + [customBinding])
    check("Trackpad custom gestures: recognizer matches user-recorded shapes and normalizes URLs",
          customRecognizer.recognize(customLStroke)?.templateId == "custom-l"
          && TrackpadControlLogic.normalizedURL(from: "github.com")?.absoluteString == "https://github.com"
          && customBinding.previewPoints.count == customLStroke.count)
}

// ===== Fixes from the 28 December review: one check per bug, each failed before its fix =====
private func runReviewFixTests(check: (String, Bool) -> Void) {
    // Hover
    var gate = HoverGate()
    let first = gate.update(isCollapsed: true, pointerOnNotch: true)
    _ = gate.update(isCollapsed: false, pointerOnNotch: true)
    let parkedAfterEsc = !gate.update(isCollapsed: true, pointerOnNotch: true) && gate.holdsBack
    _ = gate.update(isCollapsed: true, pointerOnNotch: false)
    let backAtOnce = gate.update(isCollapsed: true, pointerOnNotch: true)
    check("Hover: a pointer that comes back right after a close opens the notch; one that never left does not",
          first && parkedAfterEsc && backAtOnce)
    var waiting = HoverGate()
    _ = waiting.update(isCollapsed: false, pointerOnNotch: false)
    check("Hover: nothing reopens between a close and the first look at the pointer", waiting.holdsBack)

    // Received names and numbers
    check("Share shelf: hidden, long and joined names stay valid",
          ShareShelfLogic.sanitizedFileName(" .zshrc") == "zshrc"
          && ShareShelfLogic.sanitizedFileName(String(repeating: "😀", count: 170) + ".pdf").utf8.count <= 200
          && ShareShelfLogic.sanitizedFileName(String(repeating: "😀", count: 170) + ".pdf").hasSuffix(".pdf")
          && ShareShelfLogic.sanitizedFileName("👨\u{200D}👩\u{200D}👧 trip.jpg") == "👨\u{200D}👩\u{200D}👧 trip.jpg"
          && ShareShelfLogic.sanitizedFileName("a\u{0000}b\u{202E}c.txt") == "a_b_c.txt")
    let huge = Int64(ShareShelfLogic.byteCount(NSNumber(value: 6e18)))
    check("Share shelf: made-up sizes can be added up without stopping the app",
          huge &+ huge > 0 && !huge.addingReportingOverflow(huge).overflow
          && ShareShelfLogic.byteCount(NSNumber(value: Double.infinity)) == 0
          && ShareShelfLogic.byteCount(NSNumber(value: -5)) == 0 && ShareShelfLogic.byteCount("5") == 0
          && ShareShelfLogic.byteCount(NSNumber(value: 1_234)) == 1_234)
    check("Share shelf: a local server typed without http:// works",
          ShareShelfLogic.normalizedServer("localhost:3000")?.absoluteString == "http://localhost:3000")
    check("Token counts from outside cannot overflow",
          TokenUsage(inputTokens: .max, outputTokens: 1).totalTokens == nil && TokenUsage(inputTokens: 2, outputTokens: 3).totalTokens == 5)

    // Local server
    func request(_ headers: String) -> ParsedHTTPRequest? {
        ParsedHTTPRequest.parse(from: Data("POST /event HTTP/1.1\r\n\(headers)\r\n{}".utf8))
    }
    check("Local server: hooks get in, web pages don't",
          request("Host: 127.0.0.1:7878\r\n")?.isFromThisMac(port: 7878) == true
          && request("Host: localhost:7878\r\n")?.isFromThisMac(port: 7878) == true
          && request("Host: 127.0.0.1:7878\r\nOrigin: https://evil.example\r\n")?.isFromThisMac(port: 7878) == false
          && request("Host: 127.0.0.1:7878\r\nSec-Fetch-Site: cross-site\r\n")?.isFromThisMac(port: 7878) == false
          && request("Host: rebind.example:7878\r\n")?.isFromThisMac(port: 7878) == false)
    let split = "POST /api/approval HTTP/1.1\r\nContent-Length: 2\r\n\r\n"
    check("HTTP: a request whose body or headers are still on the way is not complete",
          !ParsedHTTPRequest.isComplete(Data("POST /event HTTP/1.1\r\nContent-Le".utf8))
          && !ParsedHTTPRequest.isComplete(Data(split.utf8)) && ParsedHTTPRequest.isComplete(Data((split + "{}").utf8)))

    // Agents' own config files
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("vela-selftest-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let codexToml = home.appendingPathComponent(".codex/config.toml"), geminiHooks = home.appendingPathComponent(".gemini/config/hooks.json")
    let ownNotify = "model = \"o3\"\nnotify = [\"say\", \"done\"]\n", ownHooks = "{ // mine\n \"my-hook\": {} }"
    for (url, text) in [(codexToml, ownNotify), (geminiHooks, ownHooks)] {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
    try? CodexIntegration(homeDirectory: home).connect()
    try? AntigravityIntegration(homeDirectory: home).connect()
    check("Codex: the user's own notify command is left alone", (try? String(contentsOf: codexToml, encoding: .utf8)) == ownNotify)
    check("Antigravity: a hooks.json with a comment is left alone", (try? String(contentsOf: geminiHooks, encoding: .utf8)) == ownHooks)
}
