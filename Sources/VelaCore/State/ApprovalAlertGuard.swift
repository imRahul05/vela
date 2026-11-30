import Foundation

/// Pure rule deciding what happens to an incoming alert while an agent permission
/// request (Allow/Deny) is still waiting for the user.
///
/// Claude Code fires a `Notification` hook ("Claude is waiting for your input") at the same
/// moment as `PermissionRequest`. Without this guard that second event replaces the approval
/// prompt in the notch and the user loses Allow/Deny.
public enum ApprovalAlertGuard {
    /// The hook (`curl --max-time 58`) and broker (55s) give up around here; after that an
    /// approval is no longer actionable even if its UI state was never cleaned up.
    public static let pendingWindow: TimeInterval = 58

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
