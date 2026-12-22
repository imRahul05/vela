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

/// Pure placement and keyboard rules of the menu bar panel.
public enum MenuLayout {
    /// Under the icon with left edges aligned, pushed back inside the screen.
    public static func origin(anchor: CGRect, size: CGSize, screen: CGRect) -> CGPoint {
        CGPoint(x: max(screen.minX + 8, min(anchor.minX, screen.maxX - size.width - 8)),
                y: max(screen.minY + 8, min(anchor.minY, screen.maxY) - 4 - size.height))
    }

    /// Up and down wrap around; with nothing selected, down picks the first row and up the last.
    public static func step(_ index: Int?, by delta: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        return ((index ?? (delta > 0 ? -1 : count)) + delta + count) % count
    }

    /// A key press written the way the menu shows shortcuts, such as ⌃⌥Space.
    public static func shortcut(_ key: String, control: Bool, option: Bool, shift: Bool, command: Bool) -> String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "")
            + (key == " " ? "Space" : key.uppercased())
    }
}

/// The line under "Vela" at the top of the menu bar menu.
public enum MenuStatusLine {
    public static func text(doNotDisturb: Bool, working: Int, needsYou: Int, connected: Bool) -> String {
        if doNotDisturb { return "Alerts paused" }
        let parts = [
            working > 0 ? "\(working) \(working == 1 ? "agent" : "agents") working" : nil,
            needsYou > 0 ? "\(needsYou) \(needsYou == 1 ? "needs" : "need") you" : nil
        ].compactMap { $0 }
        if !parts.isEmpty { return parts.joined(separator: " · ") }
        return connected ? "All quiet" : "No agents connected"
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

/// The most relevant status for the hover peek on the collapsed notch, split for the two wings:
/// `leading` sits left of the camera (what), `trailing` sits right of it (state / when).
public struct HoverPeek: Equatable, Sendable {
    public let leading: String
    public let trailing: String

    public init(leading: String, trailing: String) {
        self.leading = leading
        self.trailing = trailing
    }

    /// Single-line form for VoiceOver and displays without a camera notch.
    public var line: String { trailing.isEmpty ? leading : "\(leading) · \(trailing)" }

    public static func make(
        pendingApprovalSource: String?,
        workingAgent: (name: String, startedAt: Date?)?,
        nowPlaying: (title: String, artist: String?)?,
        lastEvent: (source: String, title: String, at: Date)? = nil,
        idle: (leading: String, trailing: String)? = nil,
        now: Date = Date()
    ) -> HoverPeek? {
        if let src = pendingApprovalSource { return HoverPeek(leading: src, trailing: "needs approval") }
        if let agent = workingAgent {
            let elapsed = agent.startedAt.map { " · " + ElapsedFormat.compact(now.timeIntervalSince($0)) } ?? ""
            return HoverPeek(leading: agent.name, trailing: "working" + elapsed)
        }
        if let music = nowPlaying, !music.title.isEmpty {
            return HoverPeek(leading: music.title, trailing: music.artist ?? "Now playing")
        }
        // Quiet notch: still answer the hover with the latest activity, or a calm idle line.
        if let last = lastEvent {
            return HoverPeek(leading: last.title,
                             trailing: "\(last.source) · \(ElapsedFormat.compact(now.timeIntervalSince(last.at))) ago")
        }
        return idle.map { HoverPeek(leading: $0.leading, trailing: $0.trailing) }
    }
}
