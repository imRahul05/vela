import Foundation

/// Minute-granularity elapsed label ("<1m", "3m", "1h 05m") so rows only need a 30 s refresh.
public enum ElapsedFormat {
    public static func compact(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let minutes = total / 60
        if minutes < 1 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        let rem = minutes % 60
        return "\(minutes / 60)h " + (rem < 10 ? "0" : "") + "\(rem)m"
    }
}

/// Decides the start of the current agent turn so the elapsed timer neither resets on every event
/// nor when an approval pause (`needsAttention`) resumes work.
public enum TurnTiming {
    public static func resolvedStart(existing: AgentEvent?, incoming: AgentEvent) -> Date? {
        guard incoming.status == .working || incoming.status == .needsAttention else { return incoming.startedAt }
        if let existing, existing.status == .working || existing.status == .needsAttention,
           let original = existing.startedAt {
            return original
        }
        return incoming.startedAt
    }
}

/// Per-session alert snooze (non-approval alerts only; an Allow/Deny prompt is never suppressed).
public struct AlertSnooze: Sendable {
    public static let defaultDuration: TimeInterval = 10 * 60
    private var until: [String: Date] = [:]

    public init() {}

    public mutating func snooze(_ sessionId: String, for duration: TimeInterval = AlertSnooze.defaultDuration, now: Date = Date()) {
        until[sessionId] = now.addingTimeInterval(duration)
    }

    public mutating func clear(_ sessionId: String) { until.removeValue(forKey: sessionId) }

    public func isSnoozed(_ sessionId: String, now: Date = Date()) -> Bool {
        guard let end = until[sessionId] else { return false }
        return end > now
    }

    /// Drops expired entries so the table never grows unbounded.
    public mutating func prune(now: Date = Date()) {
        until = until.filter { $0.value > now }
    }
}

/// Collapses consecutive same-session, same-title events into one row with a repeat count.
public struct GroupedEvent: Identifiable, Sendable {
    public let event: AgentEvent
    public let count: Int
    public var id: UUID { event.id }
    public init(event: AgentEvent, count: Int) { self.event = event; self.count = count }
}

public enum EventGrouping {
    /// Input is newest-first; the newest event of a run represents the group.
    public static func group(_ events: [AgentEvent]) -> [GroupedEvent] {
        var out: [GroupedEvent] = []
        for event in events {
            if let last = out.last, last.event.sessionId == event.sessionId, last.event.title == event.title {
                out[out.count - 1] = GroupedEvent(event: last.event, count: last.count + 1)
            } else {
                out.append(GroupedEvent(event: event, count: 1))
            }
        }
        return out
    }
}

public extension ApprovalAlertGuard {
    /// The notice left behind when an approval window closed ("Approval expired — answer in the terminal").
    static func isExpiredNotice(_ event: AgentEvent?) -> Bool {
        guard let event else { return false }
        return event.approvalId == nil && event.title.hasPrefix("Approval expired")
    }

    /// An approval still carrying Allow/Deny whose broker window already closed.
    static func isStaleApproval(_ event: AgentEvent?, now: Date = Date()) -> Bool {
        guard let event, event.approvalId != nil else { return false }
        return !isPending(event, now: now)
    }
}

/// The single most relevant line for the hover peek on the collapsed notch.
public enum HoverPeek {
    public static func line(
        pendingApprovalSource: String?,
        workingAgent: (name: String, startedAt: Date?)?,
        nowPlaying: String?,
        lastEvent: (source: String, title: String, at: Date)? = nil,
        idleLine: String? = nil,
        now: Date = Date()
    ) -> String? {
        if let src = pendingApprovalSource { return "\(src) needs approval" }
        if let agent = workingAgent {
            if let start = agent.startedAt {
                return "\(agent.name) working · \(ElapsedFormat.compact(now.timeIntervalSince(start)))"
            }
            return "\(agent.name) working"
        }
        if let nowPlaying, !nowPlaying.isEmpty { return nowPlaying }
        // Quiet notch: still answer the hover with the latest activity, or a calm idle line.
        if let last = lastEvent {
            return "\(last.source) · \(last.title) · \(ElapsedFormat.compact(now.timeIntervalSince(last.at))) ago"
        }
        return idleLine
    }
}
