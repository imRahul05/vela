import Foundation

/// Serializable descriptor that defines an adapter's identity, appearance, focus target, and setup snippet.
/// Users can drop JSON files matching this schema into `~/Library/Application Support/Vela/adapters/`
/// to register any new AI agent or tool without modifying Vela's code.
public struct AdapterDescriptor: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let sfSymbol: String
    public let accentHex: String
    public let appBundleIds: [String]
    public let setupSnippet: String?
    public let isBuiltIn: Bool

    public init(
        id: String,
        displayName: String,
        sfSymbol: String = "sparkle",
        accentHex: String = "#7C9CFF",
        appBundleIds: [String] = [],
        setupSnippet: String? = nil,
        isBuiltIn: Bool = false
    ) {
        self.id = id.lowercased()
        self.displayName = displayName
        self.sfSymbol = sfSymbol
        self.accentHex = accentHex
        self.appBundleIds = appBundleIds
        self.setupSnippet = setupSnippet
        self.isBuiltIn = isBuiltIn
    }

    enum CodingKeys: String, CodingKey {
        case id, displayName, sfSymbol, accentHex, appBundleIds, setupSnippet, isBuiltIn
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id).lowercased()
        self.displayName = try container.decode(String.self, forKey: .displayName)
        self.sfSymbol = try container.decodeIfPresent(String.self, forKey: .sfSymbol) ?? "sparkle"
        self.accentHex = try container.decodeIfPresent(String.self, forKey: .accentHex) ?? "#7C9CFF"
        self.appBundleIds = try container.decodeIfPresent([String].self, forKey: .appBundleIds) ?? []
        self.setupSnippet = try container.decodeIfPresent(String.self, forKey: .setupSnippet)
        self.isBuiltIn = try container.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
    }
}

/// Standard incoming JSON payload accepted by `POST /event` across all adapters.
public struct GenericEventPayload: Decodable, Sendable {
    public let adapter: String?
    public let source: String?
    public let sessionId: String?
    public let status: String?
    public let title: String?
    public let message: String?
    public let rawOutput: String?
    public let url: String?
    public let appBundleId: String?
    public let priority: String?
    public let workspacePath: String?
    public let cwd: String?
    public let ciSummary: GitCIFailureSummary?

    public init(
        adapter: String? = nil,
        source: String? = nil,
        sessionId: String? = nil,
        status: String? = nil,
        title: String? = nil,
        message: String? = nil,
        rawOutput: String? = nil,
        url: String? = nil,
        appBundleId: String? = nil,
        priority: String? = nil,
        workspacePath: String? = nil,
        cwd: String? = nil,
        ciSummary: GitCIFailureSummary? = nil
    ) {
        self.adapter = adapter
        self.source = source
        self.sessionId = sessionId
        self.status = status
        self.title = title
        self.message = message
        self.rawOutput = rawOutput
        self.url = url
        self.appBundleId = appBundleId
        self.priority = priority
        self.workspacePath = workspacePath
        self.cwd = cwd
        self.ciSummary = ciSummary
    }
}

/// Protocol implemented by all built-in and dynamic adapters.
public protocol AgentAdapter: Sendable {
    var descriptor: AdapterDescriptor { get }
    func normalize(rawData: Data) throws -> AgentEvent
}

public extension AgentAdapter {
    func parseStatus(_ raw: String?) -> AgentStatus {
        guard let raw else { return .done }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
        switch normalized {
        case "working", "running", "in_progress", "started", "busy":
            return .working
        case "needs_attention", "needsattention", "needs_input", "permission", "permission_request", "waiting", "approval":
            return .needsAttention
        case "error", "errored", "failed", "failure", "crashed", "exception":
            return .error
        case "idle", "clear":
            return .idle
        default:
            return .done
        }
    }

    func parsePriority(_ raw: String?, status: AgentStatus) -> AlertPriority {
        if let raw = raw?.lowercased(), let parsed = AlertPriority(rawValue: raw) {
            return parsed
        }
        switch status {
        case .needsAttention, .error:
            return .urgent
        case .done:
            return .normal
        case .working, .idle:
            return .low
        }
    }

    func firstURL(in explicit: String?, fallbackText: String?) -> URL? {
        if let explicit, let url = URL(string: explicit), url.scheme != nil {
            return url
        }
        guard let fallbackText else { return nil }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(fallbackText.startIndex..<fallbackText.endIndex, in: fallbackText)
        return detector?.firstMatch(in: fallbackText, options: [], range: range)?.url
    }
}
