import Foundation

// Pure, testable decision logic for the Meeting Transcriber: system-audio health, banners,
// monotonic SpeechAnalyzer sample clock, acoustic + word-timestamp echo gating, and calendar matching.
// No system calls in this file.

// MARK: - Monotonic SpeechAnalyzer Sample Clock

/// Places converted PCM buffers onto `SpeechAnalyzer`'s sample timeline without overlap.
///
/// `SpeechAnalyzer` terminates permanently if a buffer's `CMTime` starts before the previous buffer ended.
/// Converting millisecond wall timestamps directly into frames causes 1-2 sample overlaps due to rounding and
/// resampler jitter (e.g. 48 kHz -> 16 kHz produces 170.67-sample chunks). `SpeechClock` places contiguous buffers
/// flush back-to-back and only jumps forward on real gaps (> 50 ms, such as a pause or device switch).
public struct SpeechClock: Sendable, Equatable {
    public let rate: Double
    public private(set) var nextFrame: Int64?

    public init(rate: Double = 16_000) {
        self.rate = rate
    }

    public mutating func reset() {
        nextFrame = nil
    }

    public mutating func place(atMs ms: Double, frames: Int) -> Int64 {
        let clampedMs = max(0, ms)
        var at = Int64((clampedMs * rate / 1000.0).rounded())
        if let n = nextFrame, at < n + Int64(rate / 20.0) {
            at = n
        }
        nextFrame = at + Int64(max(0, frames))
        return at
    }
}

// MARK: - Timed Speech Runs & Acoustic Speaker-Echo Detection

public struct TimedTranscriptWord: Sendable, Equatable {
    public let text: String
    public let startMs: Double
    public let endMs: Double

    public init(text: String, startMs: Double, endMs: Double) {
        self.text = text
        self.startMs = startMs
        self.endMs = endMs
    }
}

public struct TimedTranscriptSegment: Sendable, Equatable {
    public let text: String
    public let startMs: Double
    public let endMs: Double
    public let words: [TimedTranscriptWord]

    public init(text: String, startMs: Double, endMs: Double, words: [TimedTranscriptWord] = []) {
        self.text = text
        self.startMs = startMs
        self.endMs = endMs
        self.words = words
    }
}

/// Compares 20 ms RMS loudness envelopes of `.meeting` (speakers) and `.you` (mic) on the shared meeting clock
/// to detect whether remote audio is acoustically leaking into the microphone (laptop speakers vs headphones),
/// and distinguishes quiet speaker bleed from loud direct user speech (barge-in).
public struct AcousticEchoTracker: Sendable {
    public static let blockMs: Double = 20.0
    public static let windowBlocks: Int = 80       // 1.6 s correlation window
    public static let maxLagBlocks: Int = 18       // 0...360 ms acoustic + buffer lag
    public static let ringBlocks: Int = 1_500      // 30 s rolling envelope history per track

    private var meEnv = [Float](repeating: 0, count: ringBlocks)
    private var themEnv = [Float](repeating: 0, count: ringBlocks)
    private var latestMe: Int = -1
    private var latestThem: Int = -1
    private var nextWindowEnd: Int = windowBlocks

    public private(set) var activeWindows: Int = 0
    public private(set) var correlatedWindows: Int = 0
    private var bleedRatios: [Float] = []

    public init() {}

    public mutating func reset() {
        meEnv = [Float](repeating: 0, count: Self.ringBlocks)
        themEnv = [Float](repeating: 0, count: Self.ringBlocks)
        latestMe = -1
        latestThem = -1
        nextWindowEnd = Self.windowBlocks
        activeWindows = 0
        correlatedWindows = 0
        bleedRatios.removeAll(keepingCapacity: true)
    }

    public mutating func ingest(isMic: Bool, rms: Float, startMs: Double, durationMs: Double) {
        guard startMs >= 0, durationMs > 0 else { return }
        let first = Int(floor(startMs / Self.blockMs))
        let last = max(first, Int(floor((startMs + durationMs) / Self.blockMs)))

        if isMic {
            if first > latestMe + 1 {
                let clearFrom = max(latestMe + 1, first - Self.ringBlocks)
                for idx in clearFrom..<first where idx >= 0 {
                    meEnv[idx % Self.ringBlocks] = 0
                }
            }
            for idx in first...last where idx >= 0 {
                meEnv[idx % Self.ringBlocks] = rms
                if idx > latestMe { latestMe = idx }
            }
        } else {
            if first > latestThem + 1 {
                let clearFrom = max(latestThem + 1, first - Self.ringBlocks)
                for idx in clearFrom..<first where idx >= 0 {
                    themEnv[idx % Self.ringBlocks] = 0
                }
            }
            for idx in first...last where idx >= 0 {
                themEnv[idx % Self.ringBlocks] = rms
                if idx > latestThem { latestThem = idx }
            }
        }

        while true {
            let ready = latestThem >= nextWindowEnd - 1 && latestMe >= nextWindowEnd + Self.maxLagBlocks - 1
            if ready {
                evaluateWindow(from: nextWindowEnd - Self.windowBlocks, to: nextWindowEnd)
                nextWindowEnd += Self.windowBlocks / 2
                continue
            }
            if latestThem > nextWindowEnd + Self.windowBlocks * 2 {
                nextWindowEnd += Self.windowBlocks
                continue
            }
            break
        }
    }

    /// True when the microphone envelope repeatedly correlates with speaker output (i.e. no headphones).
    public var hasSpeakerEcho: Bool {
        guard correlatedWindows >= 2 else { return false }
        let rate = Double(correlatedWindows) / Double(max(1, activeWindows))
        return rate >= 0.35
    }

    public var typicalBleedRatio: Float {
        guard !bleedRatios.isEmpty else { return 0.25 }
        let sorted = bleedRatios.sorted()
        return sorted[sorted.count / 2]
    }

    /// Evaluates a mic utterance's span: whether remote audio was playing around it, and whether the user's mic
    /// signal was significantly louder than speaker bleed (direct user speech / barge-in).
    public func spanAssessment(startMs: Double, endMs: Double) -> (themActive: Bool, userLouderThanBleed: Bool) {
        let loThem = max(0, Int(floor((startMs - 300.0) / Self.blockMs)))
        let hiThem = max(loThem, Int(ceil((endMs + 100.0) / Self.blockMs)))
        var themSum: Float = 0
        var themMax: Float = 0
        var themCount = 0
        for idx in loThem...hiThem {
            if let v = valueAt(isMic: false, index: idx) {
                themSum += v
                themMax = max(themMax, v)
                themCount += 1
            }
        }
        let meanThem = themCount > 0 ? themSum / Float(themCount) : 0
        let themActive = themMax >= 0.005 || meanThem >= 0.003

        let loMe = max(0, Int(floor(startMs / Self.blockMs)))
        let hiMe = max(loMe, Int(ceil(endMs / Self.blockMs)))
        var meSum: Float = 0
        var meCount = 0
        for idx in loMe...hiMe {
            if let v = valueAt(isMic: true, index: idx) {
                meSum += v
                meCount += 1
            }
        }
        let meanMe = meCount > 0 ? meSum / Float(meCount) : 0
        let expectedBleed = max(0.008, meanThem * typicalBleedRatio)
        let userLouder = hasSpeakerEcho && meanThem > 0.002 && meanMe > max(0.045, expectedBleed * 2.8)
        return (themActive, userLouder)
    }

    private func valueAt(isMic: Bool, index: Int) -> Float? {
        let latest = isMic ? latestMe : latestThem
        guard index >= 0, index <= latest, index > latest - Self.ringBlocks else { return nil }
        return isMic ? meEnv[index % Self.ringBlocks] : themEnv[index % Self.ringBlocks]
    }

    private mutating func evaluateWindow(from: Int, to: Int) {
        let count = to - from
        guard count >= 16 else { return }
        var them = [Float]()
        them.reserveCapacity(count)
        for idx in from..<to {
            them.append(valueAt(isMic: false, index: idx) ?? 0)
        }
        let meanThem = them.reduce(0, +) / Float(count)
        guard meanThem >= 0.0035 else { return }

        var bestCorr: Float = -1
        var bestMeanMe: Float = 0
        for lag in 0...Self.maxLagBlocks {
            var me = [Float]()
            me.reserveCapacity(count)
            for idx in from..<to {
                me.append(valueAt(isMic: true, index: idx + lag) ?? 0)
            }
            let meanMe = me.reduce(0, +) / Float(count)
            guard meanMe >= 0.0005 else { continue }
            let corr = Self.pearson(them, me, meanA: meanThem, meanB: meanMe)
            if corr > bestCorr {
                bestCorr = corr
                bestMeanMe = meanMe
            }
        }

        guard bestMeanMe >= 0.0005 else { return }
        activeWindows += 1
        if bestCorr >= 0.58 {
            correlatedWindows += 1
            let ratio = bestMeanMe / max(0.001, meanThem)
            bleedRatios.append(ratio)
            if bleedRatios.count > 40 {
                bleedRatios.removeFirst(bleedRatios.count - 40)
            }
        }
    }

    private static func pearson(_ a: [Float], _ b: [Float], meanA: Float, meanB: Float) -> Float {
        var num: Float = 0
        var denA: Float = 0
        var denB: Float = 0
        for i in 0..<min(a.count, b.count) {
            let da = a[i] - meanA
            let db = b[i] - meanB
            num += da * db
            denA += da * da
            denB += db * db
        }
        let denom = sqrt(denA * denB)
        guard denom > 1e-9 else { return 0 }
        return num / denom
    }
}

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

    /// Short conversational replies that belong to the user even when spoken over remote audio.
    public static let ackTokens: Set<String> = [
        "yeah", "yes", "yep", "yup", "no", "nope", "right", "okay", "ok", "sure",
        "exactly", "true", "agreed", "fine", "great", "good", "thanks", "thank",
        "you", "please", "sorry", "absolutely", "definitely", "indeed", "correct",
        "cool", "perfect", "hi", "hello", "bye", "alright", "got", "it", "makes", "sense"
    ]

    public static let fillerTokens: Set<String> = [
        "um", "umm", "uh", "uhh", "hm", "hmm", "mm", "mhm", "uhhuh", "erm", "ah", "oh", "eh", "huh"
    ]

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

    /// Lowercased alphanumeric word tokens for multiset and word-timestamp speaker-bleed matching.
    public static func tokenize(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// Share of `a`'s tokens present in `b` (counted with multiplicity, modeled on Yogurt's `echo.ts`).
    public static func tokenShare(of a: [String], in b: [String]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var counts: [String: Int] = [:]
        for w in b { counts[w, default: 0] += 1 }
        var shared = 0
        for w in a {
            if let remaining = counts[w], remaining > 0 {
                shared += 1
                counts[w] = remaining - 1
            }
        }
        return Double(shared) / Double(a.count)
    }

    /// Filters a microphone (`.you`) transcript using word timestamps (`SpeechTranscriber` `.audioTimeRange`)
    /// and acoustic echo context, returning `nil` when the utterance is pure speaker bleed, or stripping
    /// echoed leading/trailing remote words while preserving the user's real spoken words.
    public static func filterMicTranscript(
        micText: String,
        micStartMs: Double,
        micEndMs: Double,
        micWords: [TimedTranscriptWord] = [],
        remoteSegments: [TimedTranscriptSegment],
        speakerEchoDetected: Bool,
        themActiveInSpan: Bool,
        userLouderThanBleed: Bool = false
    ) -> String? {
        let trimmed = micText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Remote segments within the acoustic speaker-to-mic propagation + SpeechAnalyzer window (-350 ms ... +1800 ms)
        let nearSegments = remoteSegments.filter { seg in
            micStartMs <= seg.endMs + 1_800.0 && micEndMs >= seg.startMs - 350.0
        }
        guard !nearSegments.isEmpty else { return trimmed }

        let initialTokens = tokenize(trimmed)
        guard !initialTokens.isEmpty else { return nil }

        // 1. Immediate verbatim copy guard (catches the very first sentence on laptop speakers before the
        //    1.6 s envelope correlator has accumulated 2 active windows, unless user spoke much louder than bleed).
        if !userLouderThanBleed, initialTokens.count >= 5 {
            let joinedNearTokens = nearSegments.flatMap { tokenize($0.text) }
            for seg in nearSegments {
                let segTokens = tokenize(seg.text)
                if segTokens.count >= 4 && tokenShare(of: initialTokens, in: segTokens) >= 0.80 {
                    return nil
                }
            }
            if nearSegments.count > 1 && tokenShare(of: initialTokens, in: joinedNearTokens) >= 0.82 {
                return nil
            }
        }

        // 2. With headphones on (no speaker correlation and no remote activity in span), never strip user speech.
        guard speakerEchoDetected || themActiveInSpan else {
            return trimmed
        }

        // 3. Word-timestamp edge bleed stripping: when a remote sentence's tail leaks into the start of the
        //    user's reply on laptop speakers (or vice-versa), strip the echoed edge words and keep the reply.
        var workingText = trimmed
        if !userLouderThanBleed, micWords.count >= 3 {
            let remoteWords = nearSegments.flatMap(\.words)
            if !remoteWords.isEmpty {
                func matchesRemoteWord(_ mw: TimedTranscriptWord) -> Bool {
                    let mToks = tokenize(mw.text)
                    guard !mToks.isEmpty else { return true }
                    return mToks.allSatisfy { tok in
                        remoteWords.contains { rw in
                            mw.startMs >= rw.startMs - 250.0
                                && mw.startMs <= rw.endMs + 1_600.0
                                && tokenize(rw.text).contains(tok)
                        }
                    }
                }

                var leadDrop = 0
                while leadDrop < micWords.count && matchesRemoteWord(micWords[leadDrop]) {
                    leadDrop += 1
                }
                var tailKeepEnd = micWords.count
                while tailKeepEnd > leadDrop && matchesRemoteWord(micWords[tailKeepEnd - 1]) {
                    tailKeepEnd -= 1
                }

                let droppedLead = leadDrop >= 2 ? leadDrop : 0
                let droppedTail = (micWords.count - tailKeepEnd) >= 2 ? (micWords.count - tailKeepEnd) : 0
                if droppedLead > 0 || droppedTail > 0 {
                    let surviving = micWords[droppedLead..<(micWords.count - droppedTail)]
                    if surviving.isEmpty {
                        return nil
                    }
                    workingText = surviving.map(\.text).joined(separator: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        let tokens = tokenize(workingText)
        guard !tokens.isEmpty else { return nil }

        // Pure non-verbal filler picked up while the remote side is talking
        if tokens.allSatisfy({ fillerTokens.contains($0) }) && themActiveInSpan {
            return nil
        }

        // Short human acknowledgements ("yeah", "okay", "sure", "makes sense", "got it") stay on `You`
        if tokens.count <= 2 && tokens.allSatisfy({ ackTokens.contains($0) }) {
            return workingText
        }

        if userLouderThanBleed {
            return workingText
        }

        // 4. Utterance-level overlap check (modeled on Yogurt's length-tiered `echoMatch`)
        if tokens.count < 3 {
            let tightNear = nearSegments.filter { micStartMs <= $0.endMs + 450.0 && micEndMs >= $0.startMs - 250.0 }
            let allInTightRemote = tightNear.contains { seg in
                let rt = Set(tokenize(seg.text))
                return tokens.allSatisfy { rt.contains($0) }
            }
            return (speakerEchoDetected && allInTightRemote) ? nil : workingText
        }

        let singleMax = nearSegments
            .map { tokenShare(of: tokens, in: tokenize($0.text)) }
            .max() ?? 0
        let joinedShare = nearSegments.count > 1
            ? tokenShare(of: tokens, in: nearSegments.flatMap { tokenize($0.text) })
            : singleMax

        let requiredSingle: Double
        if tokens.count >= 8 {
            requiredSingle = speakerEchoDetected ? 0.58 : 0.72
        } else if tokens.count >= 6 {
            requiredSingle = speakerEchoDetected ? 0.68 : 0.78
        } else {
            requiredSingle = speakerEchoDetected ? 0.75 : 0.88
        }

        if singleMax >= requiredSingle {
            return nil
        }
        if tokens.count >= 6 && joinedShare >= max(0.68, requiredSingle) {
            return nil
        }

        return workingText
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
