import Foundation

public enum AgentStatus: String, Codable, Sendable, CaseIterable {
    case idle
    case working
    case needsAttention = "needs_attention"
    case done
    case error

    public var displayLabel: String {
        switch self {
        case .idle: return "Idle"
        case .working: return "Working"
        case .needsAttention: return "Needs Input"
        case .done: return "Done"
        case .error: return "Error"
        }
    }
}

public enum AlertPriority: String, Codable, Sendable {
    case low
    case normal
    case urgent
}

public struct TokenUsage: Codable, Sendable, Equatable {
    public let inputTokens: Int?
    public let outputTokens: Int?
    public let totalTokens: Int?
    public let costUSD: Double?

    public init(inputTokens: Int? = nil, outputTokens: Int? = nil, totalTokens: Int? = nil, costUSD: Double? = nil) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.totalTokens = totalTokens ?? ((inputTokens != nil || outputTokens != nil) ? Self.sum(inputTokens ?? 0, outputTokens ?? 0) : nil)
        self.costUSD = costUSD
    }

    /// Counts come from whatever posts to the local port: an absurd one must not trap.
    private static func sum(_ a: Int, _ b: Int) -> Int? {
        let (value, overflow) = a.addingReportingOverflow(b)
        return overflow ? nil : value
    }

    public var formattedBadge: String? {
        var parts: [String] = []
        if let total = totalTokens, total > 0 {
            if total >= 1_000_000 {
                parts.append(String(format: "%.1fM tok", Double(total) / 1_000_000.0))
            } else if total >= 1_000 {
                parts.append(String(format: "%.1fk tok", Double(total) / 1_000.0))
            } else {
                parts.append("\(total) tok")
            }
        }
        if let cost = costUSD, cost > 0 {
            parts.append(String(format: "$%.2f", cost))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

public struct AgentEvent: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public let sessionId: String
    public let adapterId: String
    public let sourceName: String
    public let status: AgentStatus
    public let title: String
    public let message: String
    public let rawOutput: String?
    public let commandPreview: String?
    public let appBundleIds: [String]
    public let actionURL: URL?
    public let priority: AlertPriority
    public let timestamp: Date
    public let startedAt: Date?
    public let tokenUsage: TokenUsage?
    public let summarizedByAI: Bool
    public let approvalId: UUID?
    public let parentSessionId: String?
    public let isSubagent: Bool
    public let suppressAlert: Bool
    public let workspacePath: String?
    public let transcriptPath: String?
    public let ciSummary: GitCIFailureSummary?

    public init(
        id: UUID = UUID(),
        sessionId: String? = nil,
        adapterId: String,
        sourceName: String,
        status: AgentStatus,
        title: String,
        message: String,
        rawOutput: String? = nil,
        commandPreview: String? = nil,
        appBundleIds: [String] = [],
        actionURL: URL? = nil,
        priority: AlertPriority = .normal,
        timestamp: Date = Date(),
        startedAt: Date? = nil,
        tokenUsage: TokenUsage? = nil,
        summarizedByAI: Bool = false,
        approvalId: UUID? = nil,
        parentSessionId: String? = nil,
        isSubagent: Bool = false,
        suppressAlert: Bool = false,
        workspacePath: String? = nil,
        transcriptPath: String? = nil,
        ciSummary: GitCIFailureSummary? = nil
    ) {
        self.id = id
        self.sessionId = sessionId?.isEmpty == false ? sessionId! : adapterId
        self.adapterId = adapterId
        self.sourceName = sourceName
        self.status = status
        self.title = title
        self.message = message
        self.rawOutput = rawOutput
        self.commandPreview = commandPreview
        self.appBundleIds = appBundleIds
        self.actionURL = actionURL
        self.priority = priority
        self.timestamp = timestamp
        self.startedAt = startedAt ?? (status == .working ? timestamp : nil)
        self.tokenUsage = tokenUsage
        self.summarizedByAI = summarizedByAI
        self.approvalId = approvalId
        self.parentSessionId = parentSessionId
        self.isSubagent = isSubagent
        self.suppressAlert = suppressAlert
        self.workspacePath = workspacePath
        self.transcriptPath = transcriptPath
        self.ciSummary = ciSummary
    }

    public func withAISummary(title: String, message: String, priority: AlertPriority) -> AgentEvent {
        AgentEvent(
            id: id,
            sessionId: sessionId,
            adapterId: adapterId,
            sourceName: sourceName,
            status: status,
            title: title,
            message: message,
            rawOutput: rawOutput,
            commandPreview: commandPreview,
            appBundleIds: appBundleIds,
            actionURL: actionURL,
            priority: priority,
            timestamp: timestamp,
            startedAt: startedAt,
            tokenUsage: tokenUsage,
            summarizedByAI: true,
            approvalId: approvalId,
            parentSessionId: parentSessionId,
            isSubagent: isSubagent,
            suppressAlert: suppressAlert,
            workspacePath: workspacePath,
            transcriptPath: transcriptPath,
            ciSummary: ciSummary
        )
    }

    public func withApprovalId(_ approvalId: UUID) -> AgentEvent {
        AgentEvent(
            id: id,
            sessionId: sessionId,
            adapterId: adapterId,
            sourceName: sourceName,
            status: .needsAttention,
            title: title,
            message: message,
            rawOutput: rawOutput,
            commandPreview: commandPreview,
            appBundleIds: appBundleIds,
            actionURL: actionURL,
            priority: .urgent,
            timestamp: timestamp,
            startedAt: startedAt,
            tokenUsage: tokenUsage,
            summarizedByAI: summarizedByAI,
            approvalId: approvalId,
            parentSessionId: parentSessionId,
            isSubagent: isSubagent,
            suppressAlert: suppressAlert,
            workspacePath: workspacePath,
            transcriptPath: transcriptPath,
            ciSummary: ciSummary
        )
    }

    public func withStartedAt(_ startedAt: Date?) -> AgentEvent {
        AgentEvent(
            id: id,
            sessionId: sessionId,
            adapterId: adapterId,
            sourceName: sourceName,
            status: status,
            title: title,
            message: message,
            rawOutput: rawOutput,
            commandPreview: commandPreview,
            appBundleIds: appBundleIds,
            actionURL: actionURL,
            priority: priority,
            timestamp: timestamp,
            startedAt: startedAt,
            tokenUsage: tokenUsage,
            summarizedByAI: summarizedByAI,
            approvalId: approvalId,
            parentSessionId: parentSessionId,
            isSubagent: isSubagent,
            suppressAlert: suppressAlert,
            workspacePath: workspacePath,
            transcriptPath: transcriptPath,
            ciSummary: ciSummary
        )
    }
}

public enum HandoffMode: String, CaseIterable, Identifiable, Sendable {
    case verify = "verify"
    case explain = "explain"
    case continueWork = "continue"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .verify: return "Verify"
        case .explain: return "Explain"
        case .continueWork: return "Continue"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .verify: return "checkmark.shield"
        case .explain: return "text.magnifyingglass"
        case .continueWork: return "arrow.right.circle"
        }
    }

    public var isReadOnly: Bool {
        self != .continueWork
    }
}

public enum HandoffTarget: String, CaseIterable, Identifiable, Sendable {
    case claudeCode = "claude-code"
    case codex = "codex"
    case openCode = "opencode"
    case antigravity = "antigravity"
    case cursor = "cursor"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claudeCode: return "Claude"
        case .codex: return "Codex"
        case .openCode: return "OpenCode"
        case .antigravity: return "Antigravity"
        case .cursor: return "Cursor"
        }
    }

    public var accentHex: String {
        switch self {
        case .claudeCode: return "#E07B54"
        case .codex: return "#34D399"
        case .openCode: return "#F59E0B"
        case .antigravity: return "#6EA8FF"
        case .cursor: return "#B388FF"
        }
    }

    public var isCLI: Bool {
        switch self {
        case .claudeCode, .codex, .openCode: return true
        case .antigravity, .cursor: return false
        }
    }

    public var cliBinaryName: String? {
        switch self {
        case .claudeCode: return "claude"
        case .codex: return "codex"
        case .openCode: return "opencode"
        case .antigravity, .cursor: return nil
        }
    }

    public var appBundleIds: [String] {
        switch self {
        case .antigravity: return ["com.google.antigravity", "com.google.Antigravity"]
        case .cursor: return ["com.todesktop.230313mzl4w4u92"]
        case .claudeCode, .codex, .openCode: return []
        }
    }
}

public enum NotchDisplayMode: Equatable, Sendable {
    case collapsed
    case compactAlert
    case expandedHub
}

public enum NotchShapeStyle: String, CaseIterable, Identifiable, Sendable {
    case notch = "notch"
    case square = "square"
    case pill = "pill"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .notch: return "Notch"
        case .square: return "Square"
        case .pill: return "Floating Pill"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .notch: return "macbook"
        case .square: return "square"
        case .pill: return "capsule"
        }
    }
}

public enum NotchSizePreset: String, CaseIterable, Identifiable, Sendable {
    case compact = "compact"
    case standard = "default"
    case wide = "wide"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: return "Compact"
        case .standard: return "Default"
        case .wide: return "Wide"
        }
    }

    public var widthOffset: Double {
        switch self {
        case .compact: return -36
        case .standard: return 0
        case .wide: return 110
        }
    }

    public var heightOffset: Double {
        switch self {
        case .compact: return -20
        case .standard: return 0
        case .wide: return 56
        }
    }
}

public enum NotchInlineDrawer: String, Equatable, Sendable {
    case none
    case plugins
    case appearance
    case battery
}

public enum HubTab: String, CaseIterable, Identifiable, Sendable {
    case activity = "Activity"
    case browsers = "Browsers"
    case ask = "Ask"
    case clipboard = "Clip"
    case ports = "Ports"
    case notes = "Notes"
    case meetings = "Meet"
    case clean = "Clean"
    case stats = "Stats"
    case eyeCare = "Eye"

    public var id: String { rawValue }

    public var sfSymbol: String {
        switch self {
        case .activity: return "dot.radiowaves.left.and.right"
        case .browsers: return "globe"
        case .ask: return "sparkles"
        case .clipboard: return "doc.on.clipboard"
        case .ports: return "network"
        case .notes: return "note.text"
        case .meetings: return "waveform"
        case .clean: return "wand.and.stars"
        case .stats: return "gauge"
        case .eyeCare: return "eye"
        }
    }
}
