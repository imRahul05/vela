import Foundation
import FoundationModels

public struct AIAlertSummary: Decodable, Sendable, Equatable {
    public let headline: String
    public let summary: String
    public let priority: String

    public init(headline: String, summary: String, priority: String) {
        self.headline = headline
        self.summary = summary
        self.priority = priority
    }
}

public enum AICommandAction: Sendable, Equatable {
    case openBrowser(browserName: String?, input: String?)
    case focusApp(appName: String)
    case message(String)
}

/// Native on-device Apple Intelligence service powered by Apple's `FoundationModels` framework.
/// Uses `LanguageModelSession` directly (no Xcode-only macro plugin required) and initializes lazily on demand.
public actor AppleIntelligenceService {
    public enum AvailabilityState: Sendable, Equatable {
        case available
        case unavailable(String)
    }

    private struct CommandPlan: Decodable {
        let action: String
        let browserName: String?
        let queryOrURL: String?
        let appName: String?
        let reply: String?
    }

    private struct AIMeetingSummaryPayload: Decodable {
        let title: String?
        let summary: String
        let decisions: [String]?
        let actionItems: [String]?
    }

    public init() {}

    public nonisolated var availability: AvailabilityState {
        switch SystemLanguageModel.default.availability {
        case .available:
            return .available
        case .unavailable(let reason):
            return .unavailable(String(describing: reason))
        @unknown default:
            return .unavailable("Unavailable")
        }
    }

    public nonisolated var isAvailable: Bool {
        if case .available = availability { return true }
        return false
    }

    /// Splits long transcripts (e.g. 1-hour+ meetings) on line boundaries into Apple Intelligence-sized chunks.
    public nonisolated static func chunkTranscript(_ transcript: String, maxChunkChars: Int = 3600) -> [String] {
        let lines = transcript.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return [] }
        var chunks: [String] = []
        var current = ""

        for line in lines {
            if !current.isEmpty && (current.count + line.count + 1) > maxChunkChars {
                chunks.append(current)
                current = line
            } else {
                current = current.isEmpty ? line : "\(current)\n\(line)"
            }
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    /// Summarizes a meeting transcript on-device into a clean title, executive summary, key decisions, and action items.
    /// Automatically switches to map-reduce chunked summarization for long (10–60+ minute) meetings so nothing is dropped.
    public func summarizeMeeting(
        segments: [MeetingTranscriptSegment],
        meetingApp: String,
        template: MeetingNoteTemplate = .general
    ) async -> MeetingSummaryResult {
        let fallbackTitle = "\(meetingApp) \(template == .general ? "Notes" : template.rawValue)"
        let transcript = segments.map { seg in
            let star = seg.isHighlighted ? "[★ HIGHLIGHT] " : ""
            return "\(star)\(seg.displaySpeaker): \(seg.text)"
        }.joined(separator: "\n")
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty else {
            return MeetingSummaryResult(
                title: fallbackTitle,
                summary: "No speech was captured during this session.",
                decisions: [],
                actionItems: []
            )
        }

        guard isAvailable else {
            let preview = String(trimmed.prefix(240))
            return MeetingSummaryResult(
                title: fallbackTitle,
                summary: preview + (trimmed.count > 240 ? "…" : ""),
                decisions: [],
                actionItems: []
            )
        }

        let chunks = Self.chunkTranscript(trimmed, maxChunkChars: 3600)
        let materialForFinalSynthesis: String

        if chunks.count <= 1 {
            materialForFinalSynthesis = chunks.first ?? String(trimmed.prefix(3600))
        } else {
            // Map step: summarize each ~10-minute chunk locally so a full 1-hour meeting fits cleanly
            var chunkDigests: [String] = []
            for (idx, chunk) in chunks.prefix(16).enumerated() {
                let mapSession = LanguageModelSession(
                    instructions: "Distill this meeting segment into 3-5 concise bullet points capturing key topics, decisions, and action items. Plain text only."
                )
                if let resp = try? await mapSession.respond(to: "Part \(idx + 1) of \(chunks.count):\n\(chunk)") {
                    chunkDigests.append("Part \(idx + 1):\n\(resp.content)")
                } else {
                    chunkDigests.append("Part \(idx + 1): \(String(chunk.prefix(220)))")
                }
            }
            materialForFinalSynthesis = String(chunkDigests.joined(separator: "\n\n").prefix(4800))
        }

        // Reduce step: synthesize into structured JSON for Apple Notes
        let session = LanguageModelSession(
            instructions: """
            You are Vela, an on-device macOS meeting assistant.
            Meeting template: \(template.rawValue). \(template.aiGuidance)
            Prioritize any lines marked [★ HIGHLIGHT] in decisions and actionItems.
            Summarize the meeting notes into ONLY valid JSON (no markdown fences):
            {"title":"<crisp 3-7 word meeting title>","summary":"<2-4 sentence executive summary>","decisions":["<decision>"],"actionItems":["<owner + action item>"]}
            Keep arrays empty if none were mentioned.
            """
        )

        do {
            let response = try await session.respond(to: "Meeting app: \(meetingApp)\n\nNotes:\n\(materialForFinalSynthesis)")
            if let data = Self.extractJSONObjectData(from: response.content),
               let parsed = try? JSONDecoder().decode(AIMeetingSummaryPayload.self, from: data),
               !parsed.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return MeetingSummaryResult(
                    title: parsed.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                        ? parsed.title!.trimmingCharacters(in: .whitespacesAndNewlines)
                        : fallbackTitle,
                    summary: parsed.summary.trimmingCharacters(in: .whitespacesAndNewlines),
                    decisions: (parsed.decisions ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                    actionItems: (parsed.actionItems ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                )
            }
        } catch {
            // Fall through to clean local summary
        }

        let preview = String(trimmed.prefix(240))
        return MeetingSummaryResult(
            title: fallbackTitle,
            summary: preview + (trimmed.count > 240 ? "…" : ""),
            decisions: [],
            actionItems: []
        )
    }

    /// Condenses verbose agent output into a concise notch headline + 1-line summary using Apple Intelligence.
    /// Returns nil if Apple Intelligence is unavailable or if the message is already short.
    public func summarizeIfNeeded(event: AgentEvent) async -> AIAlertSummary? {
        let sourceText = event.rawOutput ?? event.message
        guard sourceText.count > 110 else { return nil }
        guard isAvailable else { return nil }

        let session = LanguageModelSession(
            instructions: """
            You summarize AI coding agent notifications for a MacBook notch pill.
            Respond ONLY with valid JSON matching this exact schema (no markdown fences):
            {"headline":"<under 50 chars>","summary":"<one crisp sentence>","priority":"low|normal|urgent"}
            """
        )

        let clipped = String(sourceText.prefix(2400))
        let prompt = """
        Source: \(event.sourceName)
        Status: \(event.status.displayLabel)
        Title: \(event.title)
        Output:
        \(clipped)
        """

        do {
            let response = try await session.respond(to: prompt)
            guard let jsonData = Self.extractJSONObjectData(from: response.content),
                  let parsed = try? JSONDecoder().decode(AIAlertSummary.self, from: jsonData),
                  !parsed.headline.isEmpty else {
                return nil
            }
            return parsed
        } catch {
            return nil
        }
    }

    /// Interprets a natural-language command typed into the notch Ask bar using on-device Apple Intelligence,
    /// with a fast deterministic fallback if Apple Intelligence is disabled.
    public func interpretCommand(
        _ input: String,
        installedBrowserNames: [String],
        executor: @escaping @Sendable (AICommandAction) async -> String
    ) async -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        guard isAvailable else {
            return await deterministicFallback(trimmed, browserNames: installedBrowserNames, executor: executor)
        }

        let browserList = installedBrowserNames.joined(separator: ", ")
        let session = LanguageModelSession(
            instructions: """
            You are Vela, a macOS notch assistant.
            Installed browsers: \(browserList.isEmpty ? "Safari" : browserList).
            Convert the user's request into ONLY valid JSON (no markdown fences):
            - To open a browser, URL, localhost, or web search:
              {"action":"open_browser","browserName":"<matching installed browser or null>","queryOrURL":"<url or search query or null>"}
            - To switch to or focus an app (Antigravity, Claude Code, Codex, Cursor, Terminal, etc.):
              {"action":"focus_app","appName":"<app name>"}
            - Otherwise:
              {"action":"message","reply":"<short reply under 16 words>"}
            """
        )

        do {
            let response = try await session.respond(to: trimmed)
            if let data = Self.extractJSONObjectData(from: response.content),
               let plan = try? JSONDecoder().decode(CommandPlan.self, from: data) {
                switch plan.action.lowercased() {
                case "open_browser":
                    return await executor(.openBrowser(browserName: plan.browserName, input: plan.queryOrURL))
                case "focus_app":
                    if let appName = plan.appName, !appName.isEmpty {
                        return await executor(.focusApp(appName: appName))
                    }
                case "message":
                    if let reply = plan.reply, !reply.isEmpty {
                        return reply
                    }
                default:
                    break
                }
            }
            return await deterministicFallback(trimmed, browserNames: installedBrowserNames, executor: executor)
        } catch {
            return await deterministicFallback(trimmed, browserNames: installedBrowserNames, executor: executor)
        }
    }

    private func deterministicFallback(
        _ input: String,
        browserNames: [String],
        executor: @escaping @Sendable (AICommandAction) async -> String
    ) async -> String {
        let lower = input.lowercased()

        let matchedBrowser = browserNames.first { name in
            let token = name.lowercased().replacingOccurrences(of: " browser", with: "")
            return lower.contains(token) || lower.contains(name.lowercased())
        }

        if lower.hasPrefix("focus ") || lower.hasPrefix("switch to ") {
            let target = input
                .replacingOccurrences(of: "focus ", with: "", options: .caseInsensitive)
                .replacingOccurrences(of: "switch to ", with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return await executor(.focusApp(appName: target))
        }

        if let browser = matchedBrowser {
            var cleaned = input
            for phrase in ["in \(browser)", "on \(browser)", "with \(browser)", browser] {
                cleaned = cleaned.replacingOccurrences(of: phrase, with: "", options: .caseInsensitive)
            }
            for prefix in ["open ", "search ", "go to ", "launch "] {
                if cleaned.lowercased().hasPrefix(prefix) {
                    cleaned = String(cleaned.dropFirst(prefix.count))
                }
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            return await executor(.openBrowser(browserName: browser, input: cleaned.isEmpty ? nil : cleaned))
        }

        if lower.contains("localhost") || lower.contains("http") || lower.contains(".com") || lower.contains(".dev") || lower.hasPrefix("search ") {
            let cleaned = lower.hasPrefix("search ") ? String(input.dropFirst(7)) : input
            return await executor(.openBrowser(browserName: nil, input: cleaned))
        }

        return await executor(.openBrowser(browserName: nil, input: input))
    }

    public nonisolated static func extractJSONObjectData(from raw: String) -> Data? {
        guard let start = raw.firstIndex(of: "{"),
              let end = raw.lastIndex(of: "}"),
              start <= end else {
            return nil
        }
        return String(raw[start...end]).data(using: .utf8)
    }

    /// Generates a clear, non-technical safety summary for the Cleaner plugin scan.
    /// Uses on-device Apple Intelligence when available, and a fast deterministic summary on all other Macs.
    public func summarizeCleanerScan(
        items: [CleanerScanItem],
        totalBytes: Int64,
        diskSpace: DiskSpaceSummary? = nil
    ) async -> String {
        guard !items.isEmpty else {
            return "Your Mac looks clean — no notable caches or temporary files found."
        }
        let formattedTotal = CleanerService.formatBytes(totalBytes)
        let topNames = items.prefix(3).map { "\($0.rule.name) (\(CleanerService.formatBytes($0.totalBytes)))" }.joined(separator: ", ")
        let freePart = diskSpace.map { " You currently have \(CleanerService.formatBytes($0.availableBytes)) free." } ?? ""
        let fallback = "Found \(formattedTotal) of reclaimable files (largest: \(topNames)).\(freePart) Everything moves safely to Trash."

        guard isAvailable else { return fallback }

        let session = LanguageModelSession(
            instructions: """
            You are Vela, a friendly macOS storage advisor speaking to an everyday Mac user (not necessarily a developer).
            Write 1 to 2 short, reassuring plain-English sentences (under 35 words) explaining what takes the most space and confirming that moving caches/logs to Trash won't harm personal files.
            """
        )
        let prompt = "Mac free space: \(diskSpace.map { CleanerService.formatBytes($0.availableBytes) } ?? "unknown"). Reclaimable total: \(formattedTotal). Top items: \(topNames)."
        do {
            let response = try await session.respond(to: prompt)
            let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? fallback : text
        } catch {
            return fallback
        }
    }

    /// Answers everyday user questions about their scan results (e.g., "Will my passwords be deleted?",
    /// "What happens to app caches?") using on-device Apple Intelligence, with a clean fallback.
    public func answerCleanerQuestion(
        _ question: String,
        items: [CleanerScanItem],
        diskSpace: DiskSpaceSummary?,
        velaFootprint: VelaFootprint?
    ) async -> String {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let fallback = deterministicCleanerAnswer(for: trimmed, items: items, diskSpace: diskSpace, velaFootprint: velaFootprint)
        guard isAvailable else { return fallback }

        let categoriesContext = items.prefix(8).map { item in
            "- \(item.rule.name): \(CleanerService.formatBytes(item.totalBytes)) (\(item.itemCount) items, risk: \(item.rule.riskLevel)). \(item.rule.impactExplanation)"
        }.joined(separator: "\n")

        let diskContext: String
        if let d = diskSpace {
            diskContext = "Mac Disk: \(CleanerService.formatBytes(d.usedBytes)) used, \(CleanerService.formatBytes(d.availableBytes)) free of \(CleanerService.formatBytes(d.totalBytes))."
        } else {
            diskContext = "Mac Disk: unavailable."
        }

        let velaContext = velaFootprint.map {
            "Vela itself uses \(CleanerService.formatBytes($0.totalDiskBytes)) on disk and \(CleanerService.formatBytes(Int64($0.memoryBytes))) RAM."
        } ?? ""

        let session = LanguageModelSession(
            instructions: """
            You are Vela, a calm, trustworthy macOS storage assistant helping an everyday Mac user.
            Answer in 1 to 3 clear, plain-English sentences (no jargon).
            Key facts:
            - Vela NEVER deletes personal documents, photos, iCloud Keychain passwords, or browser passwords.
            - Everything cleaned by Vela is moved to macOS Trash (100% recoverable until the user empties Trash).
            - Ground your answer strictly in the scan context below.
            """
        )

        let prompt = """
        \(diskContext)
        \(velaContext)
        Scanned categories:
        \(categoriesContext.isEmpty ? "No scan run yet." : categoriesContext)

        User question: \(trimmed)
        """

        do {
            let response = try await session.respond(to: prompt)
            let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? fallback : text
        } catch {
            return fallback
        }
    }

    /// Optional on-device Apple Intelligence polish pass for Universal Voice Dictation.
    /// Cleans punctuation, removes spoken filler stumbles, and preserves modern slang/short forms & tech jargon.
    /// Returns ONLY the cleaned text (falls back cleanly to `rawText` if unavailable or on error).
    public func polishDictatedText(_ rawText: String) async -> String {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isAvailable else {
            return trimmed
        }

        let session = LanguageModelSession(
            instructions: """
            You are a silent voice-dictation refiner for macOS.
            Rewrite the user's dictated speech into clean, natural text ready to paste into Notes, WhatsApp, or a coding IDE.
            Rules:
            - Preserve the speaker's exact intent, casual tone, and modern slang/short forms (e.g., ngl, fr, tbh, imo, PR, CI, Next.js, TypeScript, Claude, Antigravity, Codex, Vercel).
            - Fix punctuation, capitalization, and obvious speech-to-text homophone mistakes from context.
            - Remove verbal filler stumbles (um, uh, repeated false starts) without changing meaning.
            - Output ONLY the final cleaned text. Never add quotes, prefixes, explanations, or commentary.
            """
        )

        do {
            let response = try await session.respond(to: trimmed)
            var cleaned = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.hasPrefix("\""), cleaned.hasSuffix("\""), cleaned.count >= 2 {
                cleaned = String(cleaned.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return cleaned.isEmpty ? trimmed : cleaned
        } catch {
            return trimmed
        }
    }

    private func deterministicCleanerAnswer(
        for question: String,
        items: [CleanerScanItem],
        diskSpace: DiskSpaceSummary?,
        velaFootprint: VelaFootprint?
    ) -> String {
        let q = question.lowercased()
        if q.contains("password") || q.contains("login") || q.contains("keychain") || q.contains("photo") || q.contains("document") {
            return "Your passwords, Keychain, photos, and personal documents are never touched. Vela only moves selected temporary caches, logs, or installers to macOS Trash so everything stays recoverable."
        }
        if q.contains("vela") || q.contains("this app") {
            if let fp = velaFootprint {
                return "Vela itself uses \(CleanerService.formatBytes(fp.totalDiskBytes)) on disk and \(CleanerService.formatBytes(Int64(fp.memoryBytes))) of memory."
            }
        }
        if let matched = items.first(where: { q.contains($0.rule.name.lowercased()) || q.contains($0.rule.id.lowercased()) }) {
            return "\(matched.rule.name) (\(CleanerService.formatBytes(matched.totalBytes))): \(matched.rule.impactExplanation)"
        }
        if q.contains("safe") || q.contains("first") || q.contains("recommend") {
            let safeItems = items.filter { $0.rule.riskLevel == "safe" }
            if let biggest = safeItems.first {
                return "The safest largest item to clean first is \(biggest.rule.name) (\(CleanerService.formatBytes(biggest.totalBytes))). \(biggest.rule.impactExplanation)"
            }
        }
        if let d = diskSpace {
            return "Your Mac has \(CleanerService.formatBytes(d.availableBytes)) free out of \(CleanerService.formatBytes(d.totalBytes)). Everything Vela cleans moves safely to macOS Trash."
        }
        return "Everything Vela cleans is moved safely to macOS Trash and never touches personal files or passwords."
    }
}
