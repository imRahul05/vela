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

    public var priorityRank: Int {
        switch self {
        case .needsAttention: return 4
        case .error: return 3
        case .done: return 2
        case .working: return 1
        case .idle: return 0
        }
    }
}

public enum AlertPriority: String, Codable, Sendable {
    case low
    case normal
    case urgent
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
    public let appBundleIds: [String]
    public let actionURL: URL?
    public let priority: AlertPriority
    public let timestamp: Date
    public let summarizedByAI: Bool
    public let approvalId: UUID?

    public init(
        id: UUID = UUID(),
        sessionId: String? = nil,
        adapterId: String,
        sourceName: String,
        status: AgentStatus,
        title: String,
        message: String,
        rawOutput: String? = nil,
        appBundleIds: [String] = [],
        actionURL: URL? = nil,
        priority: AlertPriority = .normal,
        timestamp: Date = Date(),
        summarizedByAI: Bool = false,
        approvalId: UUID? = nil
    ) {
        self.id = id
        self.sessionId = sessionId?.isEmpty == false ? sessionId! : adapterId
        self.adapterId = adapterId
        self.sourceName = sourceName
        self.status = status
        self.title = title
        self.message = message
        self.rawOutput = rawOutput
        self.appBundleIds = appBundleIds
        self.actionURL = actionURL
        self.priority = priority
        self.timestamp = timestamp
        self.summarizedByAI = summarizedByAI
        self.approvalId = approvalId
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
            appBundleIds: appBundleIds,
            actionURL: actionURL,
            priority: priority,
            timestamp: timestamp,
            summarizedByAI: true,
            approvalId: approvalId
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
            appBundleIds: appBundleIds,
            actionURL: actionURL,
            priority: .urgent,
            timestamp: timestamp,
            summarizedByAI: summarizedByAI,
            approvalId: approvalId
        )
    }
}

public enum NotchDisplayMode: Equatable, Sendable {
    case collapsed
    case compactAlert
    case expandedHub
}

public enum HubTab: String, CaseIterable, Identifiable, Sendable {
    case activity = "Activity"
    case browsers = "Browsers"
    case ask = "Ask"
    case clipboard = "Clip"
    case clean = "Clean"

    public var id: String { rawValue }

    public var sfSymbol: String {
        switch self {
        case .activity: return "dot.radiowaves.left.and.right"
        case .browsers: return "globe"
        case .ask: return "sparkles"
        case .clipboard: return "doc.on.clipboard"
        case .clean: return "wand.and.stars"
        }
    }
}
