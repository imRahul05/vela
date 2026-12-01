import Foundation

/// Pure rule deciding what happens to an incoming alert while an agent permission
/// request (Allow/Deny) is still waiting for the user.
///
/// Claude Code fires a `Notification` hook ("Claude is waiting for your input") at the same
/// moment as `PermissionRequest`. Without this guard that second event replaces the approval
/// prompt in the notch and the user loses Allow/Deny.
public enum ApprovalAlertGuard {
    /// The broker gives up after this many seconds (the hook's `curl --max-time 58` and Claude's
    /// own 60s hook timeout sit just above it); after that an approval is no longer actionable
    /// even if its UI state was never cleaned up.
    public static let pendingWindow: TimeInterval = 55
    /// A queued approval with less than this left is skipped as expired rather than shown for a blink.
    public static let minimumActionableSeconds: TimeInterval = 5

    public static func remaining(_ event: AgentEvent?, now: Date = Date()) -> TimeInterval {
        guard let event, event.approvalId != nil else { return 0 }
        return max(0, pendingWindow - now.timeIntervalSince(event.timestamp))
    }

    /// Pending AND with enough time left that the user can realistically answer.
    public static func isActionable(_ event: AgentEvent?, now: Date = Date()) -> Bool {
        remaining(event, now: now) >= minimumActionableSeconds
    }

    public enum Disposition: Equatable, Sendable {
        /// Present the incoming event as the active alert.
        case show
        /// Redundant "needs input" notice for the session already awaiting approval; record only.
        case dropRedundant
        /// Another approval request; keep queued (counted) and promote once the current one resolves.
        case queueApproval
        /// Unrelated alert; hold it and show after the approval resolves.
        case deferAlert
    }

    public static func isPending(_ event: AgentEvent?, now: Date = Date()) -> Bool {
        guard let event, event.approvalId != nil else { return false }
        return now.timeIntervalSince(event.timestamp) < pendingWindow
    }

    public static func disposition(incoming: AgentEvent, active: AgentEvent?, now: Date = Date()) -> Disposition {
        guard let active, isPending(active, now: now) else { return .show }
        if let incomingApproval = incoming.approvalId {
            return incomingApproval == active.approvalId ? .show : .queueApproval
        }
        if incoming.sessionId == active.sessionId && incoming.status == .needsAttention {
            return .dropRedundant
        }
        return .deferAlert
    }
}

/// Suppressed Claude hook events that carry no alert. Encoded in `AgentEvent.rawOutput` so no model change is needed.
public enum ClaudeHeartbeatKind: String, Sendable {
    case preToolUse = "vela:heartbeat:pretooluse"
    case subagentStop = "vela:heartbeat:subagentstop"
    case informational = "vela:informational"
    case sessionEnd = "vela:sessionend"

    public var marker: String { rawValue }
}

public enum HeartbeatPolicy {
    /// How long after a session finished a stray heartbeat is ignored instead of reviving it.
    public static let reviveGrace: TimeInterval = 30

    public static func kind(of event: AgentEvent) -> ClaudeHeartbeatKind? {
        guard event.adapterId == "claude-code", event.suppressAlert, let raw = event.rawOutput else { return nil }
        return ClaudeHeartbeatKind(rawValue: raw)
    }

    /// Whether a heartbeat may overwrite `existing`. Never changes a session to done and never raises an alert.
    public static func shouldApply(_ kind: ClaudeHeartbeatKind, existing: AgentEvent?, now: Date = Date()) -> Bool {
        switch kind {
        case .informational, .sessionEnd:
            return false
        case .subagentStop:
            return existing?.status == .working
        case .preToolUse:
            guard let existing else { return true }
            switch existing.status {
            case .working: return true
            case .needsAttention: return !ApprovalAlertGuard.isPending(existing, now: now)
            case .done, .error, .idle: return now.timeIntervalSince(existing.timestamp) > reviveGrace
            }
        }
    }
}

public enum SessionNaming {
    public static func projectName(of event: AgentEvent) -> String? {
        guard let ws = event.workspacePath, !ws.isEmpty else { return nil }
        let name = URL(fileURLWithPath: ws).lastPathComponent
        return name.isEmpty ? nil : name
    }

    public static func shortId(_ sessionId: String) -> String {
        let raw = sessionId.split(separator: ":", maxSplits: 1).last.map(String.init) ?? sessionId
        return String(raw.prefix(4))
    }

    /// Appends "· abcd" to the project name inside a default "<verb> in <project>" title.
    public static func disambiguated(_ event: AgentEvent) -> AgentEvent {
        guard let name = projectName(of: event), event.title.hasSuffix(" in \(name)") else { return event }
        return event.withTitle(event.title + " · \(shortId(event.sessionId))")
    }
}

extension AgentEvent {
    public func withTitle(_ title: String) -> AgentEvent {
        AgentEvent(
            id: id, sessionId: sessionId, adapterId: adapterId, sourceName: sourceName, status: status,
            title: title, message: message, rawOutput: rawOutput, commandPreview: commandPreview,
            appBundleIds: appBundleIds, actionURL: actionURL, priority: priority, timestamp: timestamp,
            startedAt: startedAt, tokenUsage: tokenUsage, summarizedByAI: summarizedByAI,
            approvalId: approvalId, parentSessionId: parentSessionId, isSubagent: isSubagent,
            suppressAlert: suppressAlert, workspacePath: workspacePath, transcriptPath: transcriptPath
        )
    }
}
