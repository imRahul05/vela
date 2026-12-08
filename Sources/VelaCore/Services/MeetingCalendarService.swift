import EventKit
import Foundation

/// Read-only EventKit access for the Meeting Transcriber. No store exists until Calendar access is granted,
/// and the change observer only lives while the Meetings tab is visible.
@MainActor
public final class MeetingCalendarService {
    private var eventStore: EKEventStore?
    private var changeObserver: NSObjectProtocol?

    public init() {}

    public var isAuthorized: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    /// Events in the range mapped to value types. Empty when access is not granted.
    public func events(from start: Date, to end: Date) -> [MeetingCalendarEvent] {
        guard isAuthorized else { return [] }
        let store = eventStore ?? EKEventStore()
        eventStore = store
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).map { event in
            MeetingCalendarEvent(
                id: event.eventIdentifier ?? UUID().uuidString,
                title: event.title ?? "",
                start: event.startDate,
                end: event.endDate,
                isAllDay: event.isAllDay,
                attendees: (event.attendees ?? []).map { participant in
                    let url = participant.url.absoluteString
                    return MeetingAttendee(
                        name: participant.name,
                        email: url.hasPrefix("mailto:") ? String(url.dropFirst("mailto:".count)) : nil,
                        isResource: participant.participantType == .resource || participant.participantType == .room
                    )
                }
            )
        }
    }

    /// Events from the ±10 min match window through the next day (covers match and up-next).
    public func relevantEvents(around now: Date) -> [MeetingCalendarEvent] {
        events(
            from: now.addingTimeInterval(-MeetingEventMatcher.matchWindow),
            to: now.addingTimeInterval(24 * 3600)
        )
    }

    public func currentMeeting(at now: Date = Date()) -> MeetingCalendarEvent? {
        MeetingEventMatcher.match(relevantEvents(around: now), at: now)
    }

    public func startObserving(_ onChange: @escaping @MainActor () -> Void) {
        stopObserving()
        guard isAuthorized else { return }
        let store = eventStore ?? EKEventStore()
        eventStore = store
        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { _ in
            MainActor.assumeIsolated { onChange() }
        }
    }

    public func stopObserving() {
        if let changeObserver { NotificationCenter.default.removeObserver(changeObserver) }
        changeObserver = nil
    }
}
