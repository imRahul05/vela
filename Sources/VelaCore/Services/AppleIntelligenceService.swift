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

    // MARK: - Vela Lens (Natural-Language File & Screenshot Search)

    public struct LensParsedQuery: Sendable, Equatable {
        public let keywords: [String]
        public let exactPhrase: String
        public let fileKinds: [String] // "image", "video", "pdf", "document", "project", "code", "any"
        public let extensionFilter: String? // e.g. "mkv", "mp4", "pdf"
        public let dateFilter: String  // "today", "yesterday", "last_7_days", "last_30_days", "any"
        public let intentLabel: String

        public init(
            keywords: [String],
            exactPhrase: String = "",
            fileKinds: [String],
            extensionFilter: String? = nil,
            dateFilter: String,
            intentLabel: String
        ) {
            self.keywords = keywords
            self.exactPhrase = exactPhrase
            self.fileKinds = fileKinds
            self.extensionFilter = extensionFilter
            self.dateFilter = dateFilter
            self.intentLabel = intentLabel
        }
    }

    public struct LensFileSemanticTag: Sendable, Equatable {
        public let category: String
        public let summary: String
        public let tags: [String]

        public init(category: String, summary: String, tags: [String]) {
            self.category = category
            self.summary = summary
            self.tags = tags
        }
    }

    private struct RawParsedQueryPayload: Decodable {
        let keywords: [String]?
        let fileKinds: [String]?
        let dateFilter: String?
        let intentLabel: String?
    }

    private struct RawFileTagPayload: Decodable {
        let category: String?
        let summary: String?
        let tags: [String]?
    }

    /// Translates a natural-language search query (e.g. "yesterday's invoice", "that nextjs dashboard project")
    /// into structured keywords, semantic synonyms, file kinds, and date filters using on-device Apple Intelligence.
    public func parseNaturalSearchQuery(_ query: String) async -> LensParsedQuery {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = Self.deterministicParseSearchQuery(trimmed)
        guard !trimmed.isEmpty, isAvailable else {
            return fallback
        }

        let session = LanguageModelSession(
            instructions: """
            You are Vela Lens, an on-device macOS natural-language file, screenshot, and video search planner.
            Convert the user's natural-language search query into ONLY valid JSON (no markdown fences):
            {"keywords":["<3-6 lowercase search keywords and close synonyms>"],"fileKinds":["image"|"video"|"pdf"|"document"|"project"|"code"|"any"],"dateFilter":"today"|"yesterday"|"last_7_days"|"last_30_days"|"any","intentLabel":"<short 2-5 word label>"}
            Rules:
            - ALWAYS keep proper names, specific nouns, and extensions (e.g. "rahul", "kumar", "healthcare", "dashboard", "mkv", "mp4").
            - Remove filler words ("find", "show me", "that", "file", "from", "yesterday", "screenshot of").
            - If user mentions screenshot/image/photo/picture, include "image" in fileKinds.
            - If user mentions video/movie/clip/mkv/mp4/mov, include "video" in fileKinds.
            - If user mentions project/repo/app/folder, include "project" in fileKinds.
            - If user mentions pdf/invoice/receipt/bill, include both "image" and "pdf" in fileKinds.
            """
        )

        do {
            let response = try await session.respond(to: trimmed)
            guard let data = Self.extractJSONObjectData(from: response.content),
                  let parsed = try? JSONDecoder().decode(RawParsedQueryPayload.self, from: data) else {
                return fallback
            }

            // Always put the user's exact fallback keywords FIRST so proper names & nouns are never lost
            var mergedKeywords = fallback.keywords
            for kw in (parsed.keywords ?? []) {
                let clean = kw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if clean.count >= 2 && !mergedKeywords.contains(clean) {
                    mergedKeywords.append(clean)
                }
            }

            let validKinds = Set(["image", "video", "pdf", "document", "project", "code", "any"])
            let kinds = (parsed.fileKinds ?? [])
                .map { $0.lowercased() }
                .filter { validKinds.contains($0) }

            let validDates = Set(["today", "yesterday", "last_7_days", "last_30_days", "any"])
            let dateFilter: String
            if let df = parsed.dateFilter?.lowercased(), validDates.contains(df), df != "any" {
                dateFilter = df
            } else {
                dateFilter = fallback.dateFilter
            }

            let intent = parsed.intentLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
            return LensParsedQuery(
                keywords: Array(mergedKeywords.prefix(8)),
                exactPhrase: fallback.exactPhrase,
                fileKinds: kinds.isEmpty ? fallback.fileKinds : kinds,
                extensionFilter: fallback.extensionFilter,
                dateFilter: dateFilter,
                intentLabel: (intent?.isEmpty == false) ? intent! : fallback.intentLabel
            )
        } catch {
            return fallback
        }
    }

    /// Generates a compact 1-line semantic summary, category, and searchable tags for an indexed screenshot or PDF
    /// using on-device Apple Intelligence (with a fast deterministic fallback).
    public func tagIndexedFile(
        fileName: String,
        extractedText: String,
        visualLabels: [String]
    ) async -> LensFileSemanticTag {
        let fallback = Self.deterministicTagFile(
            fileName: fileName,
            extractedText: extractedText,
            visualLabels: visualLabels
        )
        let clipped = String(extractedText.prefix(1600)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard isAvailable, (!clipped.isEmpty || !visualLabels.isEmpty) else {
            return fallback
        }

        let session = LanguageModelSession(
            instructions: """
            You index screenshots and documents on-device for natural-language search.
            Respond ONLY with valid JSON (no markdown fences):
            {"category":"invoice|receipt|code|error|chat|design|document|note|photo|other","summary":"<one crisp sentence under 16 words describing vendor, topic, or content>","tags":["<4-7 lowercase searchable keywords>"]}
            Ground everything strictly in the provided text and visual labels.
            """
        )

        let prompt = """
        Filename: \(fileName)
        Visual labels: \(visualLabels.prefix(6).joined(separator: ", "))
        Extracted text:
        \(clipped.isEmpty ? "(none)" : clipped)
        """

        do {
            let response = try await session.respond(to: prompt)
            guard let data = Self.extractJSONObjectData(from: response.content),
                  let parsed = try? JSONDecoder().decode(RawFileTagPayload.self, from: data) else {
                return fallback
            }
            let category = parsed.category?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let summary = parsed.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
            var tags = (parsed.tags ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { $0.count >= 2 }
            for t in fallback.tags where !tags.contains(t) {
                tags.append(t)
            }
            return LensFileSemanticTag(
                category: (category?.isEmpty == false) ? category! : fallback.category,
                summary: (summary?.isEmpty == false) ? summary! : fallback.summary,
                tags: Array(tags.prefix(10))
            )
        } catch {
            return fallback
        }
    }

    public nonisolated static func deterministicParseSearchQuery(_ query: String) -> LensParsedQuery {
        let lower = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Detect explicit extension queries like ".mkv", ".mp4", "mkv", "mp4", ".pdf"
        let knownExtensions: Set<String> = ["mkv", "mp4", "mov", "avi", "webm", "m4v", "pdf", "png", "jpg", "jpeg", "dmg", "zip"]
        let videoExtensions: Set<String> = ["mkv", "mp4", "mov", "avi", "webm", "m4v"]

        var detectedExt: String?
        for rawPart in lower.split(separator: " ") {
            let cleaned = rawPart.trimmingCharacters(in: CharacterSet(charactersIn: ".,*"))
            if knownExtensions.contains(cleaned) && (rawPart.hasPrefix(".") || rawPart.hasPrefix("*.") || videoExtensions.contains(cleaned)) {
                detectedExt = cleaned
                break
            }
        }

        let dateFilter: String
        if lower.contains("yesterday") {
            dateFilter = "yesterday"
        } else if lower.contains("today") {
            dateFilter = "today"
        } else if lower.contains("last week") || lower.contains("this week") || lower.contains("past week") || lower.contains("recent") {
            dateFilter = "last_7_days"
        } else if lower.contains("last month") || lower.contains("this month") {
            dateFilter = "last_30_days"
        } else {
            dateFilter = "any"
        }

        var kinds: [String] = []
        if let ext = detectedExt, videoExtensions.contains(ext) {
            kinds.append("video")
        }
        if lower.contains("video") || lower.contains("movie") || lower.contains("clip") || lower.contains("recording") {
            if !kinds.contains("video") { kinds.append("video") }
        }
        if lower.contains("screenshot") || lower.contains("image") || lower.contains("photo") || lower.contains("picture") || lower.contains("png") {
            kinds.append("image")
        }
        if lower.contains("pdf") || detectedExt == "pdf" {
            kinds.append("pdf")
        }
        if lower.contains("invoice") || lower.contains("receipt") || lower.contains("bill") {
            if !kinds.contains("image") { kinds.append("image") }
            if !kinds.contains("pdf") { kinds.append("pdf") }
        }
        if lower.contains("project") || lower.contains("repo") || lower.contains("folder") || lower.contains("workspace") {
            kinds.append("project")
        }
        if lower.contains("code") || lower.contains("script") || lower.contains("swift") || lower.contains("tsx") || lower.contains("python") {
            kinds.append("code")
        }
        if kinds.isEmpty {
            kinds = ["any"]
        }

        let stopWords: Set<String> = [
            "the", "and", "for", "with", "from", "that", "this", "find", "show", "open",
            "search", "where", "what", "file", "files", "screenshot", "screenshots",
            "video", "videos", "movie", "movies",
            "yesterday", "today", "last", "week", "month", "recent", "took", "made",
            "about", "have", "can", "you", "one", "some", "all", "my", "me", "of", "in", "on", "to", "a"
        ]

        let tokens = lower
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !stopWords.contains($0) && $0 != detectedExt }

        var keywords: [String] = []
        for token in tokens where !keywords.contains(token) {
            keywords.append(token)
        }
        let exactPhrase = keywords.joined(separator: " ")

        if lower.contains("invoice") {
            for syn in ["receipt", "bill", "total"] where !keywords.contains(syn) {
                keywords.append(syn)
            }
        } else if lower.contains("receipt") {
            for syn in ["invoice", "order", "total"] where !keywords.contains(syn) {
                keywords.append(syn)
            }
        }

        let label: String
        if let ext = detectedExt {
            label = keywords.isEmpty ? ".\(ext) files" : ".\(ext) · \(keywords.prefix(2).joined(separator: " "))"
        } else if kinds == ["video"] && keywords.isEmpty {
            label = "Videos & movies"
        } else {
            label = keywords.isEmpty ? "Recent files" : keywords.prefix(3).joined(separator: " ")
        }

        return LensParsedQuery(
            keywords: Array(keywords.prefix(8)),
            exactPhrase: exactPhrase,
            fileKinds: kinds,
            extensionFilter: detectedExt,
            dateFilter: dateFilter,
            intentLabel: label
        )
    }

    public nonisolated static func deterministicTagFile(
        fileName: String,
        extractedText: String,
        visualLabels: [String]
    ) -> LensFileSemanticTag {
        let lower = (fileName + "\n" + extractedText + "\n" + visualLabels.joined(separator: " ")).lowercased()
        let category: String
        if lower.contains("invoice") || lower.contains("amount due") || lower.contains("bill to") || lower.contains("subtotal") {
            category = "invoice"
        } else if lower.contains("receipt") || lower.contains("order summary") || lower.contains("paid") {
            category = "receipt"
        } else if lower.contains("traceback") || lower.contains("error:") || lower.contains("exception") || lower.contains("fatal error") {
            category = "error"
        } else if lower.contains("func ") || lower.contains("import ") || lower.contains("const ") || lower.contains("class ") {
            category = "code"
        } else if visualLabels.contains(where: { $0.lowercased().contains("document") || $0.lowercased().contains("text") }) {
            category = "document"
        } else {
            category = "other"
        }

        var tags: [String] = []
        if category != "other" { tags.append(category) }
        for label in visualLabels.prefix(4) {
            let clean = label.lowercased().replacingOccurrences(of: "_", with: " ")
            if !tags.contains(clean) { tags.append(clean) }
        }

        let firstLine = extractedText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { $0.count >= 6 })

        let summary = firstLine.map { String($0.prefix(96)) } ?? fileName
        return LensFileSemanticTag(category: category, summary: summary, tags: tags)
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
