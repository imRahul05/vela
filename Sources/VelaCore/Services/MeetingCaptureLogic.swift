import Foundation

// Pure, testable decision logic for the Meeting Transcriber: system-audio health, banners,
// echo gating, and calendar event matching/formatting. No system calls in this file.

// MARK: - System audio health

public enum SystemAudioHealth: Sendable, Equatable {
    /// Recording has not started (or system capture was never attempted).
    case notStarted
    /// Capture just started; not enough time has passed to judge.
    case starting
    /// Real (non-silent) audio has been received at least once.
    case flowing
    /// Buffers arrive but are exact zeros and the output device is not (yet) reported as playing. After the grace
    /// period this is treated as a denied or stale grant, because macOS delivers zeros instead of an error.
    case blockedOrStale
    /// Buffers arrive but are all zeros while the output device is playing: the signature of denied permission.
    case silentWhilePlaying
    /// The tap is running but no buffers have arrived.
    case noData
    /// Capture could not start. `needsScreenCapture` is true when the ScreenCaptureKit fallback lacks permission.
    case unavailable(needsScreenCapture: Bool)
}

public enum SystemAudioHealthEvaluator {
    public static let gracePeriod: TimeInterval = 5

    public static func evaluate(
        elapsed: TimeInterval,
        buffersReceived: Int,
        everNonSilent: Bool,
        outputPlaying: Bool,
        gracePeriod: TimeInterval = SystemAudioHealthEvaluator.gracePeriod
    ) -> SystemAudioHealth {
        if everNonSilent { return .flowing }
        if elapsed < gracePeriod { return .starting }
        if buffersReceived == 0 { return .noData }
        // Zero-only buffers for the whole grace period are the signature of a denied or stale grant even when the
        // "output is playing" probe disagrees (it can miss the device actually in use).
        return outputPlaying ? .silentWhilePlaying : .blockedOrStale
    }

    /// True for health values that mean the permission is blocked (denied, or granted to an older Vela build).
    public static func isBlocked(_ health: SystemAudioHealth) -> Bool {
        switch health {
        case .silentWhilePlaying, .blockedOrStale: return true
        default: return false
        }
    }
}

public enum SystemAudioProbeOutcome: Sendable, Equatable {
    case granted, denied, inconclusive
}

/// Classifies a standalone tap probe (the "Grant" / "Reset & ask again" actions).
public enum SystemAudioProbeClassifier {
    public static let zeroBufferDenyAfter: TimeInterval = 5

    public static func classify(buffers: Int, nonSilent: Bool, elapsed: TimeInterval, outputPlaying: Bool) -> SystemAudioProbeOutcome {
        if nonSilent { return .granted }
        guard buffers > 0 else { return .inconclusive }
        if elapsed >= zeroBufferDenyAfter { return .denied }
        return outputPlaying && elapsed >= 1.5 ? .denied : .inconclusive
    }
}

/// `tccutil reset` invocation for a stale permission (run as a Process, never through a shell).
public enum TCCReset {
    public static let executable = "/usr/bin/tccutil"
    public static let explanation = "macOS keeps the old permission after updates, so Vela asks again."

    public static func arguments(service: String, bundleID: String) -> [String] {
        ["reset", service, bundleID]
    }
}

public enum MeetingCaptureBanner: Sendable, Equatable {
    case none
    /// Remote voices are not being captured. `needsScreenCapture` means the fallback path needs Screen Recording.
    case remoteVoicesMissing(needsScreenCapture: Bool)
}

public enum MeetingCaptureStatus {
    public static let bannerText = "Remote voices aren't being captured"

    public static func banner(isRecording: Bool, health: SystemAudioHealth) -> MeetingCaptureBanner {
        guard isRecording else { return .none }
        switch health {
        case .silentWhilePlaying, .blockedOrStale, .noData: return .remoteVoicesMissing(needsScreenCapture: false)
        case .unavailable(let needsScreen): return .remoteVoicesMissing(needsScreenCapture: needsScreen)
        case .notStarted, .starting, .flowing: return .none
        }
    }

    public static func statusMessage(health: SystemAudioHealth, diarization: Bool) -> String {
        switch banner(isRecording: true, health: health) {
        case .remoteVoicesMissing:
            return "Mic active, but remote voices aren't being captured. Allow Vela under System Audio Recording."
        case .none:
            return diarization
                ? "Listening: You (Mic) + Multi-Speaker System Audio…"
                : "Listening: You (Mic) + Meeting (System Audio)…"
        }
    }
}

// MARK: - Echo gating

/// Tracks whether the system-audio stream has voice activity, using an adaptive noise floor so quiet and
/// loud setups both work. Feed it the RMS (0...1) of each system buffer.
public struct SystemVoiceActivity: Sendable, Equatable {
    public static let window: TimeInterval = 0.3
    public private(set) var noiseFloor: Float = 0.002
    public private(set) var lastActiveAt: TimeInterval?

    public init() {}

    public var threshold: Float { max(0.004, noiseFloor * 3) }

    public mutating func ingest(rms: Float, at time: TimeInterval) {
        if rms > threshold {
            lastActiveAt = time
        } else {
            // Slowly follow the ambient floor while nobody is talking.
            noiseFloor += (rms - noiseFloor) * 0.05
        }
    }

    public func isActive(at time: TimeInterval) -> Bool {
        guard let last = lastActiveAt else { return false }
        return time - last <= Self.window && time >= last
    }
}

public enum MeetingEchoGate {
    /// Overlap needed to treat mic text as the speakers' echo when the system stream is silent (matches the legacy filter).
    public static let quietThreshold = 0.72
    /// Lower bar while the system stream has voice activity in the same window.
    public static let activeThreshold = 0.45

    public static func shouldSuppressMicText(
        _ micText: String,
        concurrentSystemTexts: [String],
        systemVoiceActive: Bool
    ) -> Bool {
        let mic = MeetingTranscriberService.wordSet(micText)
        guard mic.count >= 3 else { return false }
        let threshold = systemVoiceActive ? activeThreshold : quietThreshold
        for text in concurrentSystemTexts {
            let sys = MeetingTranscriberService.wordSet(text)
            guard !sys.isEmpty else { continue }
            let ratio = Double(mic.intersection(sys).count) / Double(mic.count)
            if ratio >= threshold { return true }
        }
        return false
    }
}

// MARK: - Calendar matching & formatting

public struct MeetingAttendee: Sendable, Equatable {
    public var name: String?
    public var email: String?
    public var isResource: Bool

    public init(name: String?, email: String? = nil, isResource: Bool = false) {
        self.name = name
        self.email = email
        self.isResource = isResource
    }
}

public struct MeetingCalendarEvent: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let start: Date
    public let end: Date
    public let isAllDay: Bool
    public let attendees: [MeetingAttendee]

    public init(id: String, title: String, start: Date, end: Date, isAllDay: Bool = false, attendees: [MeetingAttendee] = []) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.attendees = attendees
    }
}

public enum MeetingEventMatcher {
    public static let matchWindow: TimeInterval = 10 * 60
    public static let upNextHorizon: TimeInterval = 60 * 60

    /// The timed event overlapping `[now - window, now + window]` whose start is closest to `now`.
    public static func match(
        _ events: [MeetingCalendarEvent],
        at now: Date,
        window: TimeInterval = matchWindow
    ) -> MeetingCalendarEvent? {
        let lo = now.addingTimeInterval(-window)
        let hi = now.addingTimeInterval(window)
        return events
            .filter { !$0.isAllDay && $0.start <= hi && $0.end >= lo }
            .min { abs($0.start.timeIntervalSince(now)) < abs($1.start.timeIntervalSince(now)) }
    }

    /// The soonest timed event that starts after `now` and within the horizon.
    public static func upNext(
        _ events: [MeetingCalendarEvent],
        at now: Date,
        horizon: TimeInterval = upNextHorizon
    ) -> MeetingCalendarEvent? {
        events
            .filter { !$0.isAllDay && $0.start > now && $0.start.timeIntervalSince(now) <= horizon }
            .min { $0.start < $1.start }
    }

    /// The next moment the up-next answer can change: an event entering the horizon, starting, or ending after `now`.
    public static func nextBoundary(
        _ events: [MeetingCalendarEvent],
        after now: Date,
        horizon: TimeInterval = upNextHorizon
    ) -> Date? {
        events
            .filter { !$0.isAllDay }
            .flatMap { [$0.start.addingTimeInterval(-horizon), $0.start, $0.end] }
            .filter { $0 > now }
            .min()
    }

    public static func upNextLabel(_ event: MeetingCalendarEvent, now: Date) -> String {
        let minutes = max(0, Int((event.start.timeIntervalSince(now) / 60).rounded(.up)))
        let when = minutes == 0 ? "now" : "in \(minutes) min"
        return "Up next: \(event.title) \(when)"
    }
}

public enum MeetingMetadataFormatter {
    /// Display names for the participant list: people only, deduplicated, blank names fall back to the email local part.
    public static func participantNames(_ attendees: [MeetingAttendee]) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        for attendee in attendees where !attendee.isResource {
            let trimmed = attendee.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let fallback = attendee.email?.split(separator: "@").first.map(String.init) ?? ""
            let name = trimmed.isEmpty ? fallback : trimmed
            guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { continue }
            names.append(name)
        }
        return names
    }

    /// Calendar title wins over the AI-generated one when present.
    public static func noteTitle(calendarTitle: String?, generatedTitle: String) -> String {
        let cal = calendarTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return cal.isEmpty ? generatedTitle : cal
    }

    public static func participantsLine(_ participants: [String]) -> String? {
        participants.isEmpty ? nil : participants.joined(separator: ", ")
    }
}
