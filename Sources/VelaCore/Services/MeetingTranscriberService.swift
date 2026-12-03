import AppKit
@preconcurrency import AVFoundation
import CoreAudio
import CoreGraphics
import CoreMedia
import Foundation
import OSLog
@preconcurrency import ScreenCaptureKit
@preconcurrency import Speech

public enum MeetingNoteTemplate: String, Codable, Sendable, CaseIterable, Identifiable {
    case general = "General"
    case standup = "Standup"
    case oneOnOne = "1:1"
    case interview = "Interview"

    public var id: String { rawValue }

    public var aiGuidance: String {
        switch self {
        case .general:
            return "Summarize key topics, clear decisions, and concrete owner-assigned action items."
        case .standup:
            return "Structure the summary around Yesterday's progress, Today's priorities, and Blockers; list blockers/unblock steps as action items."
        case .oneOnOne:
            return "Capture feedback, career/project alignment, mutual commitments, and follow-up items for the next 1:1."
        case .interview:
            return "Summarize candidate strengths, areas of concern or open questions, technical signals, and hiring next steps."
        }
    }
}

public enum MeetingSpeaker: String, Codable, Sendable {
    case you = "You"
    case meeting = "Meeting"
}

public struct MeetingTranscriptSegment: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let speaker: MeetingSpeaker
    /// Diarization cluster label ("Speaker 2"); stays stable so user names can be re-applied after re-clustering.
    public var speakerLabel: String?
    /// User-chosen name for the cluster (renaming "Speaker 2" to "Dana").
    public var speakerName: String?
    /// Handle into the diarizer's per-utterance store, used by the end-of-meeting re-clustering pass.
    public var utteranceID: Int?
    public let text: String
    public let timestamp: Date
    public var isHighlighted: Bool

    public init(
        id: UUID = UUID(),
        speaker: MeetingSpeaker,
        speakerLabel: String? = nil,
        speakerName: String? = nil,
        utteranceID: Int? = nil,
        text: String,
        timestamp: Date = Date(),
        isHighlighted: Bool = false
    ) {
        self.id = id
        self.speaker = speaker
        self.speakerLabel = speakerLabel
        self.speakerName = speakerName
        self.utteranceID = utteranceID
        self.text = text
        self.timestamp = timestamp
        self.isHighlighted = isHighlighted
    }

    public var displaySpeaker: String {
        if let name = speakerName, !name.isEmpty { return name }
        if let label = speakerLabel, !label.isEmpty {
            return label
        }
        return speaker.rawValue
    }
}

public struct DetectedMeeting: Sendable, Equatable {
    public let appName: String
    public let sourceDetail: String
    public let detectedAt: Date

    public init(appName: String, sourceDetail: String, detectedAt: Date = Date()) {
        self.appName = appName
        self.sourceDetail = sourceDetail
        self.detectedAt = detectedAt
    }
}

public struct MeetingSummaryResult: Sendable, Equatable {
    public let title: String
    public let summary: String
    public let decisions: [String]
    public let actionItems: [String]

    public init(title: String, summary: String, decisions: [String], actionItems: [String]) {
        self.title = title
        self.summary = summary
        self.decisions = decisions
        self.actionItems = actionItems
    }
}

public struct SavedMeetingNote: Sendable, Equatable {
    public let title: String
    public let meetingApp: String
    public let summary: String
    public let decisions: [String]
    public let actionItems: [String]
    public let savedToAppleNotes: Bool
    public let appleNotesError: String?
    public let backupFileURL: URL?
    public let markdownBody: String

    public init(
        title: String,
        meetingApp: String,
        summary: String,
        decisions: [String],
        actionItems: [String],
        savedToAppleNotes: Bool,
        appleNotesError: String?,
        backupFileURL: URL?,
        markdownBody: String
    ) {
        self.title = title
        self.meetingApp = meetingApp
        self.summary = summary
        self.decisions = decisions
        self.actionItems = actionItems
        self.savedToAppleNotes = savedToAppleNotes
        self.appleNotesError = appleNotesError
        self.backupFileURL = backupFileURL
        self.markdownBody = markdownBody
    }
}

public struct MeetingDraftCheckpoint: Codable, Sendable, Equatable {
    public let meetingApp: String
    public let startedAt: Date
    public let segments: [MeetingTranscriptSegment]
    /// Calendar-derived title and attendees; absent in checkpoints written before 1.10.3.
    public let meetingTitle: String?
    public let participants: [String]?

    public init(
        meetingApp: String,
        startedAt: Date,
        segments: [MeetingTranscriptSegment],
        meetingTitle: String? = nil,
        participants: [String]? = nil
    ) {
        self.meetingApp = meetingApp
        self.startedAt = startedAt
        self.segments = segments
        self.meetingTitle = meetingTitle
        self.participants = participants
    }
}

/// 100% native, zero-bloat macOS Meeting Transcriber.
/// - Detects Zoom, Google Meet, Microsoft Teams, FaceTime, and Slack Huddles.
/// - Captures your Mic (`AVAudioEngine`) + remote System Audio (`ScreenCaptureKit`) with zero virtual drivers.
/// - Auto-rotates Apple Speech Recognition tasks every ~50s so 1-hour+ meetings run uninterrupted.
/// - Runs on-device Apple Speech Recognition (`SFSpeechRecognizer`) and saves structured notes directly into Apple Notes.
public final class MeetingTranscriberService: NSObject, @unchecked Sendable {
    public typealias TranscriptCallback = @Sendable (MeetingSpeaker, String, SpeakerTag?, Bool) -> Void
    public typealias StatusCallback = @Sendable (String) -> Void
    public typealias AudioLevelCallback = @Sendable (MeetingSpeaker, Double) -> Void
    public typealias SystemAudioHealthCallback = @Sendable (SystemAudioHealth) -> Void

    public static let defaultCheckpointURL: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Vela/meetings/active-checkpoint.json")
    }()

    private let audioQueue = DispatchQueue(label: "com.local.vela.meeting-audio", qos: .userInitiated)
    private let requestLock = NSLock()
    private let diarizer = SpeakerDiarizationService()
    private var diarizationEnabled: Bool = false
    private var recognizer: SFSpeechRecognizer?
    private var preferOnDeviceRecognition: Bool = true
    private var didFallbackFromOnDevice: Bool = false
    private var isActivelyRecording: Bool = false
    private var rotationTask: Task<Void, Never>?
    private var silenceMonitorTask: Task<Void, Never>?
    private var lastSystemSpeechAt: TimeInterval = 0

    private var audioEngine: AVAudioEngine?
    private var micRequest: SFSpeechAudioBufferRecognitionRequest?
    private var micTask: SFSpeechRecognitionTask?

    private var scStream: SCStream?
    private var systemTap: SystemAudioTap?
    private var systemRequest: SFSpeechAudioBufferRecognitionRequest?
    private var systemTask: SFSpeechRecognitionTask?
    private var streamOutput: SystemAudioStreamOutput?
    private var systemStartedAt: TimeInterval = 0
    private var lastReportedHealth: SystemAudioHealth = .notStarted
    private let signalState = SystemSignalState()

    private var onTranscript: TranscriptCallback?
    private var onStatus: StatusCallback?
    private var onAudioLevel: AudioLevelCallback?
    private var onSystemAudioHealth: SystemAudioHealthCallback?
    /// Recently finished remote lines, used to recognise speaker bleed in the mic stream.
    private var recentSystemTexts: [(text: String, at: TimeInterval)] = []
    private var lastMicText: String = ""
    private var lastSystemText: String = ""
    private var lastLevelEmitTime: TimeInterval = 0

    public override init() {
        super.init()
    }

    /// End-of-meeting pass: `utteranceID -> "Speaker N"` for consistent relabelling of earlier lines.
    public func reclusterSpeakers() -> [Int: String] {
        diarizer.recluster()
    }

    // MARK: - Crash-Safe Mid-Meeting Checkpointing

    public static func saveActiveCheckpoint(_ checkpoint: MeetingDraftCheckpoint, to url: URL = defaultCheckpointURL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(checkpoint) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public static func loadActiveCheckpoint(from url: URL = defaultCheckpointURL) -> MeetingDraftCheckpoint? {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(MeetingDraftCheckpoint.self, from: data),
              !decoded.segments.isEmpty else {
            return nil
        }
        return decoded
    }

    public static func clearActiveCheckpoint(at url: URL = defaultCheckpointURL) {
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Meeting Auto-Detection

    /// Checks running meeting apps, active browser tabs, and CoreAudio microphone state (0% CPU when not polled).
    public func detectActiveMeeting(browserURLs: [String]) -> DetectedMeeting? {
        let runningBundles = Set(
            NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() }
        )
        let micActive = Self.isAnyAudioInputRunning()
        return Self.detectMeetingFromContext(
            runningBundleIds: runningBundles,
            browserURLs: browserURLs,
            isMicActive: micActive
        )
    }

    public static func detectMeetingFromContext(
        runningBundleIds: Set<String>,
        browserURLs: [String],
        isMicActive: Bool
    ) -> DetectedMeeting? {
        // 1. Check browser meeting URLs (Google Meet, Zoom web, Teams web, Discord, Around, Gather)
        for rawURL in browserURLs {
            let lower = rawURL.lowercased()
            if lower.contains("meet.google.com/") && !lower.hasSuffix("meet.google.com/") {
                return DetectedMeeting(appName: "Google Meet", sourceDetail: "Browser tab")
            }
            if lower.contains("zoom.us/j/") || lower.contains("zoom.us/wc/") {
                return DetectedMeeting(appName: "Zoom (Web)", sourceDetail: "Browser tab")
            }
            if lower.contains("teams.microsoft.com") && (lower.contains("meetup") || lower.contains("calling")) {
                return DetectedMeeting(appName: "Microsoft Teams", sourceDetail: "Browser tab")
            }
        }

        // 2. Native desktop meeting apps (only trigger when microphone is actively engaged so idle apps don't spam)
        guard isMicActive else { return nil }
        let nativeApps: [(bundleId: String, name: String)] = [
            ("us.zoom.xos", "Zoom"),
            ("com.microsoft.teams2", "Microsoft Teams"),
            ("com.microsoft.teams", "Microsoft Teams"),
            ("com.apple.facetime", "FaceTime"),
            ("com.tinyspeck.slackmacgap", "Slack Huddle"),
            ("com.cisco.webexmeetingsapp", "Webex")
        ]
        for app in nativeApps where runningBundleIds.contains(app.bundleId) {
            return DetectedMeeting(appName: app.name, sourceDetail: "Microphone active")
        }
        return nil
    }

    /// Queries CoreAudio to see if any audio input device (microphone) is actively running.
    public static func isAnyAudioInputRunning() -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return false
        }
        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: deviceCount)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &devices) == noErr else {
            return false
        }

        for device in devices {
            // Confirm device has input streams
            var streamAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &streamAddr, 0, nil, &streamSize) == noErr,
                  streamSize > 0 else {
                continue
            }

            var runningAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var isRunning: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(device, &runningAddr, 0, nil, &runningSize, &isRunning) == noErr,
               isRunning != 0 {
                return true
            }
        }
        return false
    }

    // MARK: - Dual-Stream Recording & On-Device Transcription

    public func startRecording(
        enableDiarization: Bool = false,
        onTranscript: @escaping TranscriptCallback,
        onStatus: @escaping StatusCallback,
        onAudioLevel: AudioLevelCallback? = nil,
        onSystemAudioHealth: SystemAudioHealthCallback? = nil
    ) async -> (started: Bool, systemAudioActive: Bool) {
        stopRecording()
        self.diarizationEnabled = enableDiarization
        self.diarizer.reset()
        self.onTranscript = onTranscript
        self.onStatus = onStatus
        self.onAudioLevel = onAudioLevel
        self.onSystemAudioHealth = onSystemAudioHealth
        self.lastReportedHealth = .notStarted
        self.recentSystemTexts = []
        self.signalState.reset()
        self.lastMicText = ""
        self.lastSystemText = ""
        self.lastSystemSpeechAt = 0
        self.preferOnDeviceRecognition = true
        self.didFallbackFromOnDevice = false

        // 1. Request Speech Recognition permission
        let speechStatus = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else {
            onStatus("Enable Speech Recognition for Vela in System Settings → Privacy & Security.")
            return (false, false)
        }

        // 2. Request Microphone permission
        let micGranted = await withCheckedContinuation { cont in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                cont.resume(returning: granted)
            }
        }
        guard micGranted else {
            onStatus("Enable Microphone access for Vela in System Settings → Privacy & Security.")
            return (false, false)
        }

        // Prefer current locale if available, otherwise fall back to en-US
        let chosenRecognizer: SFSpeechRecognizer?
        if let local = SFSpeechRecognizer(locale: Locale.current), local.isAvailable {
            chosenRecognizer = local
        } else if let enUS = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), enUS.isAvailable {
            chosenRecognizer = enUS
        } else {
            chosenRecognizer = nil
        }

        guard let recognizer = chosenRecognizer else {
            onStatus("Apple Speech Recognizer is temporarily unavailable.")
            return (false, false)
        }
        self.recognizer = recognizer
        self.isActivelyRecording = true

        // 3. Start Microphone stream (You)
        let micStarted = startMicrophoneRecognition(recognizer: recognizer)
        guard micStarted else {
            self.isActivelyRecording = false
            onStatus("Could not start microphone audio capture.")
            return (false, false)
        }

        // 4. Start System Audio stream (Meeting) via a Core Audio process tap. Mic-only is never silent:
        // the health callback drives a visible banner when remote voices are not being captured.
        let systemStarted = await startSystemAudioRecognition(recognizer: recognizer)
        startRecognitionRotationLoop()
        if systemStarted {
            startSilenceTurnSplitterLoop()
        }

        onStatus(MeetingCaptureStatus.statusMessage(
            health: systemStarted ? .starting : lastReportedHealth,
            diarization: enableDiarization
        ))
        return (true, systemStarted)
    }

    /// Re-opens system audio capture mid-meeting (after the user fixed a permission) without touching the mic.
    public func restartSystemAudio() async -> Bool {
        guard isActivelyRecording, let recognizer else { return false }
        await stopSystemCapture()
        let started = await startSystemAudioRecognition(recognizer: recognizer)
        if started { startSilenceTurnSplitterLoop() }
        return started
    }

    private var systemSourceActive: Bool { systemTap != nil || scStream != nil }

    private func stopSystemCapture() async {
        systemTap?.stop()
        systemTap = nil
        if let stream = scStream {
            try? await stream.stopCapture()
        }
        scStream = nil
        requestLock.withLock {
            systemRequest?.endAudio()
            systemTask?.cancel()
            systemRequest = nil
            systemTask = nil
            streamOutput?.updateRequest(nil)
        }
        streamOutput = nil
    }

    private func reportHealth(_ health: SystemAudioHealth) {
        guard health != lastReportedHealth else { return }
        lastReportedHealth = health
        switch health {
        case .flowing: Self.recordSystemAudio(granted: true)
        case .silentWhilePlaying, .blockedOrStale:
            Self.recordSystemAudio(granted: false)
            Self.log.notice("System audio blocked: zero-only buffers after grace period (denied or stale grant for this build); health=\(String(describing: health), privacy: .public)")
        default: break
        }
        onSystemAudioHealth?(health)
        if case .remoteVoicesMissing = MeetingCaptureStatus.banner(isRecording: true, health: health) {
            onStatus?(MeetingCaptureStatus.statusMessage(health: health, diarization: diarizationEnabled))
        }
    }

    private static let log = Logger(subsystem: "com.local.vela", category: "meeting-audio")

    private static func recordSystemAudio(granted: Bool) {
        MeetingPermissions.recordSystemAudio(granted: granted)
    }

    private func evaluateSystemHealth() {
        guard systemSourceActive, systemStartedAt > 0, lastReportedHealth != .flowing else { return }
        let snapshot = signalState.snapshot()
        let health = SystemAudioHealthEvaluator.evaluate(
            elapsed: Date().timeIntervalSinceReferenceDate - systemStartedAt,
            buffersReceived: snapshot.buffers,
            everNonSilent: snapshot.everNonSilent,
            outputPlaying: SystemAudioTap.isDefaultOutputPlaying()
        )
        reportHealth(health)
    }

    /// Gracefully ends audio capture and waits briefly so Apple Speech flushes the final spoken words before teardown.
    public func finishRecordingGracefully() async {
        isActivelyRecording = false
        rotationTask?.cancel()
        rotationTask = nil
        silenceMonitorTask?.cancel()
        silenceMonitorTask = nil

        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil

        systemTap?.stop()
        systemTap = nil
        if let stream = scStream {
            try? await stream.stopCapture()
        }
        scStream = nil

        requestLock.withLock {
            micRequest?.endAudio()
            systemRequest?.endAudio()
            streamOutput?.updateRequest(nil)
        }

        // Give Apple Speech 400ms to deliver final words before cancelling tasks
        try? await Task.sleep(nanoseconds: 400_000_000)

        let (finalMic, finalSys): (String, String) = requestLock.withLock {
            let m = lastMicText
            let s = lastSystemText
            lastMicText = ""
            lastSystemText = ""
            micTask?.cancel()
            micTask = nil
            micRequest = nil
            systemTask?.cancel()
            systemTask = nil
            systemRequest = nil
            return (m, s)
        }

        if !finalMic.isEmpty { onTranscript?(.you, finalMic, nil, true) }
        if !finalSys.isEmpty {
            let label: SpeakerTag? = diarizationEnabled ? diarizer.identifyCurrentSpeaker() : nil
            onTranscript?(.meeting, finalSys, label, true)
        }

        streamOutput = nil
        recognizer = nil
        onAudioLevel?(.you, 0)
        onAudioLevel?(.meeting, 0)
    }

    public func stopRecording() {
        isActivelyRecording = false
        rotationTask?.cancel()
        rotationTask = nil
        silenceMonitorTask?.cancel()
        silenceMonitorTask = nil

        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil

        requestLock.lock()
        micRequest?.endAudio()
        micRequest = nil
        micTask?.cancel()
        micTask = nil

        systemRequest?.endAudio()
        systemRequest = nil
        systemTask?.cancel()
        systemTask = nil
        streamOutput?.updateRequest(nil)
        requestLock.unlock()

        // Synchronous so quitting the app never leaves a tap or aggregate device behind.
        systemTap?.stop()
        systemTap = nil
        if let stream = scStream {
            Task { try? await stream.stopCapture() }
        }
        scStream = nil
        streamOutput = nil
        systemStartedAt = 0
        recognizer = nil
        onAudioLevel?(.you, 0)
        onAudioLevel?(.meeting, 0)
    }

    /// Seamlessly rotates SFSpeechRecognitionTask every 50 seconds so 1-hour+ meetings never hit Apple's ~60s task limit.
    private func startRecognitionRotationLoop() {
        rotationTask?.cancel()
        rotationTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000_000)
                guard !Task.isCancelled, let self, self.isActivelyRecording else { break }
                self.rotateRecognitionRequests()
            }
        }
    }

    /// Splits remote `Meeting` speech into clean timestamped turns whenever there is a ~2s silence pause.
    private func startSilenceTurnSplitterLoop() {
        silenceMonitorTask?.cancel()
        silenceMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard !Task.isCancelled, let self, self.isActivelyRecording else { break }
                self.flushSystemTurnIfSilent()
                self.evaluateSystemHealth()
            }
        }
    }

    private func flushSystemTurnIfSilent() {
        guard isActivelyRecording, let recognizer else { return }
        let now = Date().timeIntervalSinceReferenceDate
        requestLock.lock()
        let shouldFlush = !lastSystemText.isEmpty && lastSystemSpeechAt > 0 && (now - lastSystemSpeechAt) >= 2.0
        guard shouldFlush, systemSourceActive, let output = streamOutput else {
            requestLock.unlock()
            return
        }
        let flushed = lastSystemText
        recentSystemTexts.append((flushed, now))
        lastSystemText = ""
        lastSystemSpeechAt = 0
        systemRequest?.endAudio()
        systemTask?.cancel()
        let freshSys = makeSpeechRequest(recognizer: recognizer)
        systemRequest = freshSys
        output.updateRequest(freshSys)
        systemTask = makeRecognitionTask(recognizer: recognizer, request: freshSys, speaker: .meeting)
        requestLock.unlock()

        let speakerLabel: SpeakerTag? = diarizationEnabled ? diarizer.identifyCurrentSpeaker() : nil
        onTranscript?(.meeting, flushed, speakerLabel, true)
    }

    private func rotateRecognitionRequests() {
        guard isActivelyRecording, let recognizer else { return }
        requestLock.lock()
        var flushedMic: String?
        var flushedSys: String?

        // Flush & rotate Mic recognizer without stopping AVAudioEngine
        if audioEngine != nil {
            if !lastMicText.isEmpty {
                flushedMic = lastMicText
                lastMicText = ""
            }
            micRequest?.endAudio()
            micTask?.cancel()
            let freshMic = makeSpeechRequest(recognizer: recognizer)
            micRequest = freshMic
            micTask = makeRecognitionTask(recognizer: recognizer, request: freshMic, speaker: .you)
        }

        // Flush & rotate System Audio recognizer without stopping the capture source
        if systemSourceActive, let output = streamOutput {
            if !lastSystemText.isEmpty {
                flushedSys = lastSystemText
                recentSystemTexts.append((lastSystemText, Date().timeIntervalSinceReferenceDate))
                lastSystemText = ""
                lastSystemSpeechAt = 0
            }
            systemRequest?.endAudio()
            systemTask?.cancel()
            let freshSys = makeSpeechRequest(recognizer: recognizer)
            systemRequest = freshSys
            output.updateRequest(freshSys)
            systemTask = makeRecognitionTask(recognizer: recognizer, request: freshSys, speaker: .meeting)
        }
        requestLock.unlock()

        if let flushedMic {
            onTranscript?(.you, flushedMic, nil, true)
        }
        if let flushedSys {
            let label: SpeakerTag? = diarizationEnabled ? diarizer.identifyCurrentSpeaker() : nil
            onTranscript?(.meeting, flushedSys, label, true)
        }
    }

    private func makeSpeechRequest(recognizer: SFSpeechRecognizer) -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if preferOnDeviceRecognition && recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        return request
    }

    /// Energy-gated echo check: while the system stream has voice activity, mic text that resembles the
    /// concurrent remote transcript is treated as speaker bleed (lower overlap bar than the text-only filter).
    private func isMicEchoOfSystem(_ micText: String) -> Bool {
        let now = Date().timeIntervalSinceReferenceDate
        let candidates: [String] = requestLock.withLock {
            recentSystemTexts.removeAll { now - $0.at > 6 }
            return recentSystemTexts.map(\.text) + (lastSystemText.isEmpty ? [] : [lastSystemText])
        }
        guard !candidates.isEmpty else { return false }
        return MeetingEchoGate.shouldSuppressMicText(
            micText,
            concurrentSystemTexts: candidates,
            systemVoiceActive: signalState.voiceActive(at: now)
        )
    }

    private func makeRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        speaker: MeetingSpeaker
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let result {
                let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty, !(speaker == .you && self.isMicEchoOfSystem(text)) {
                    self.requestLock.lock()
                    if speaker == .you {
                        self.lastMicText = result.isFinal ? "" : text
                    } else {
                        if result.isFinal { self.recentSystemTexts.append((text, Date().timeIntervalSinceReferenceDate)) }
                        self.lastSystemText = result.isFinal ? "" : text
                        self.lastSystemSpeechAt = result.isFinal ? 0 : Date().timeIntervalSinceReferenceDate
                    }
                    self.requestLock.unlock()
                    let label = (speaker == .meeting && result.isFinal && self.diarizationEnabled)
                        ? self.diarizer.identifyCurrentSpeaker()
                        : nil
                    self.onTranscript?(speaker, text, label, result.isFinal)
                }
            }
            // If offline on-device model failed (e.g. locale asset not downloaded yet), retry cleanly with Apple Speech fallback!
            if let error, self.isActivelyRecording {
                let nsErr = error as NSError
                // Ignore benign cancellation errors when rotating/stopping
                guard nsErr.code != 216 && nsErr.code != 209 else { return }
                if self.preferOnDeviceRecognition && !self.didFallbackFromOnDevice {
                    self.didFallbackFromOnDevice = true
                    self.preferOnDeviceRecognition = false
                    self.onStatus?("Switched to Apple Speech Recognition (offline locale model not downloaded)…")
                    self.rotateRecognitionRequests()
                }
            }
        }
    }

    private func startMicrophoneRecognition(recognizer: SFSpeechRecognizer) -> Bool {
        let engine = AVAudioEngine()
        let request = makeSpeechRequest(recognizer: recognizer)

        let inputNode = engine.inputNode
        // IMPORTANT: Do NOT call `inputNode.setVoiceProcessingEnabled(true)` here!
        // On macOS, enabling Apple's VoiceProcessingIO (VPIO) AudioUnit on a passive transcriber:
        //   1. Automatically ducks all other app/speaker audio (Google Meet, Zoom, Teams) via VPIO ducking.
        //   2. Competes with the meeting app's own WebRTC AEC/AGC on the shared mic, degrading outgoing voice quality
        //      and forcing Bluetooth/AirPods into degraded HFP/SCO mode.
        // Keeping AVAudioEngine in pure passive read-only HAL tap mode preserves 100% untouched call audio,
        // while Vela's software echo-bleed filter (`isLikelyEchoBleed`) handles laptop speaker bleed cleanly.
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0 && format.channelCount > 0 else { return false }

        requestLock.lock()
        self.micRequest = request
        requestLock.unlock()

        // Append synchronously inside tap before CoreAudio recycles the PCM buffer!
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.requestLock.lock()
            let activeReq = self.micRequest
            self.requestLock.unlock()
            activeReq?.append(buffer)

            // Emit throttled RMS level (~12 fps) for live audio meter
            let now = Date().timeIntervalSinceReferenceDate
            if now - self.lastLevelEmitTime >= 0.08 {
                self.lastLevelEmitTime = now
                let level = Self.computeRMSLevel(from: buffer)
                self.onAudioLevel?(.you, level)
            }
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            return false
        }

        self.audioEngine = engine
        self.micTask = makeRecognitionTask(recognizer: recognizer, request: request, speaker: .you)
        return true
    }

    static func computeRMS(from buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }
        var sumSquares: Float = 0
        for i in 0..<frameCount {
            let sample = channelData[i]
            sumSquares += sample * sample
        }
        return sqrt(sumSquares / Float(frameCount))
    }

    static func computeRMSLevel(from buffer: AVAudioPCMBuffer) -> Double {
        // Normalize typical speech RMS (0.005..0.15) into 0.0..1.0
        min(1.0, max(0.0, Double(computeRMS(from: buffer)) * 8.0))
    }

    private func startSystemAudioRecognition(recognizer: SFSpeechRecognizer) async -> Bool {
        signalState.reset()
        let request = makeSpeechRequest(recognizer: recognizer)
        let output = makeSystemOutput(request: request)

        // Primary path: Core Audio process tap. First start triggers macOS's "System Audio Recording" prompt.
        let tap = SystemAudioTap { [output] buffer in output.ingest(buffer) }
        do {
            try tap.start()
            adoptSystemSource(output: output, request: request, recognizer: recognizer)
            self.systemTap = tap
            return true
        } catch {
            tap.stop()
        }

        // Fallback only when the tap API itself fails: ScreenCaptureKit, which needs Screen Recording.
        // Preflight never prompts; the user's explicit "Grant" click calls CGRequestScreenCaptureAccess().
        guard CGPreflightScreenCaptureAccess() else {
            reportHealth(.unavailable(needsScreenCapture: true))
            return false
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let display = content.displays.first else {
                reportHealth(.unavailable(needsScreenCapture: false))
                return false
            }

            let excludedApps = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])

            let config = SCStreamConfiguration()
            config.capturesAudio = true
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 48_000
            config.channelCount = 2
            // Minimal video frame size (audio-only capture still requires valid non-zero dimensions on macOS)
            config.width = 2
            config.height = 2
            config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

            let stream = SCStream(filter: filter, configuration: config, delegate: nil)
            try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: audioQueue)
            try await stream.startCapture()

            self.scStream = stream
            adoptSystemSource(output: output, request: request, recognizer: recognizer)
            return true
        } catch {
            reportHealth(.unavailable(needsScreenCapture: false))
            return false
        }
    }

    private func makeSystemOutput(request: SFSpeechAudioBufferRecognitionRequest) -> SystemAudioStreamOutput {
        SystemAudioStreamOutput(
            request: request,
            signal: signalState,
            onPCMBuffer: { [weak self] pcmBuffer in
                guard let self, self.diarizationEnabled else { return }
                self.diarizer.ingestAudioBuffer(pcmBuffer)
            },
            onLevel: { [weak self] level in
                self?.onAudioLevel?(.meeting, level)
            }
        )
    }

    private func adoptSystemSource(
        output: SystemAudioStreamOutput,
        request: SFSpeechAudioBufferRecognitionRequest,
        recognizer: SFSpeechRecognizer
    ) {
        streamOutput = output
        systemRequest = request
        systemTask = makeRecognitionTask(recognizer: recognizer, request: request, speaker: .meeting)
        systemStartedAt = Date().timeIntervalSinceReferenceDate
        reportHealth(.starting)
    }

    // MARK: - Apple Notes Export & Local Markdown Backup

    public func saveMeetingNote(
        summaryResult: MeetingSummaryResult,
        meetingApp: String,
        date: Date = Date(),
        segments: [MeetingTranscriptSegment],
        participants: [String] = [],
        folderName: String = "Vela Meetings"
    ) async -> SavedMeetingNote {
        let html = Self.formatAppleNotesHTML(
            title: summaryResult.title,
            meetingApp: meetingApp,
            date: date,
            summary: summaryResult.summary,
            decisions: summaryResult.decisions,
            actionItems: summaryResult.actionItems,
            segments: segments,
            participants: participants
        )
        let markdown = Self.formatMarkdownNote(
            title: summaryResult.title,
            meetingApp: meetingApp,
            date: date,
            summary: summaryResult.summary,
            decisions: summaryResult.decisions,
            actionItems: summaryResult.actionItems,
            segments: segments,
            participants: participants
        )

        // 1. Always write a local Markdown backup in ~/Library/Application Support/Vela/meetings/
        let backupURL = Self.writeLocalBackup(title: summaryResult.title, date: date, markdown: markdown)

        // 2. Save directly to Apple Notes via osascript
        let notesResult = await Self.createAppleNote(folderName: folderName, htmlBody: html)

        return SavedMeetingNote(
            title: summaryResult.title,
            meetingApp: meetingApp,
            summary: summaryResult.summary,
            decisions: summaryResult.decisions,
            actionItems: summaryResult.actionItems,
            savedToAppleNotes: notesResult.ok,
            appleNotesError: notesResult.error,
            backupFileURL: backupURL,
            markdownBody: markdown
        )
    }

    /// Detects when laptop speakers leaked a remote `Meeting` sentence into the user's mic (`You`) within a 3s window.
    public static func isLikelyEchoBleed(
        youText: String,
        recentMeetingSegments: [MeetingTranscriptSegment],
        now: Date = Date()
    ) -> Bool {
        let youWords = normalizedWordSet(youText)
        guard youWords.count >= 3 else { return false }

        for seg in recentMeetingSegments.reversed().prefix(4) where seg.speaker == .meeting {
            guard abs(now.timeIntervalSince(seg.timestamp)) <= 3.5 else { continue }
            let meetWords = normalizedWordSet(seg.text)
            guard !meetWords.isEmpty else { continue }
            let overlap = youWords.intersection(meetWords).count
            let ratio = Double(overlap) / Double(youWords.count)
            if ratio >= 0.72 {
                return true
            }
        }
        return false
    }

    static func wordSet(_ text: String) -> Set<String> { normalizedWordSet(text) }

    private static func normalizedWordSet(_ text: String) -> Set<String> {
        let cleaned = text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
        return Set(cleaned.filter { $0.count >= 2 })
    }

    public static func formatAppleNotesHTML(
        title: String,
        meetingApp: String,
        date: Date,
        summary: String,
        decisions: [String],
        actionItems: [String],
        segments: [MeetingTranscriptSegment],
        participants: [String] = []
    ) -> String {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        let dateStr = escapeHTML(df.string(from: date))

        var html = "<h1>\(escapeHTML(title))</h1>"
        html += "<p style='color:#666;'><b>Source:</b> \(escapeHTML(meetingApp)) · <b>Date:</b> \(dateStr) · <i>Captured on-device by Vela</i></p>"
        if let line = MeetingMetadataFormatter.participantsLine(participants) {
            html += "<p style='color:#666;'><b>Participants:</b> \(escapeHTML(line))</p>"
        }
        html += "<h2>Summary</h2><p>\(escapeHTML(summary))</p>"

        if !decisions.isEmpty {
            html += "<h2>Key Decisions</h2><ul>"
            for d in decisions { html += "<li>\(escapeHTML(d))</li>" }
            html += "</ul>"
        }

        if !actionItems.isEmpty {
            html += "<h2>Action Items</h2><ul>"
            for a in actionItems { html += "<li>☐ \(escapeHTML(a))</li>" }
            html += "</ul>"
        }

        if !segments.isEmpty {
            html += "<h2>Transcript</h2>"
            let tf = DateFormatter()
            tf.dateFormat = "HH:mm"
            for seg in segments {
                let star = seg.isHighlighted ? "⭐ " : ""
                html += "<p>\(star)<b>\(escapeHTML(seg.displaySpeaker))</b> [\(tf.string(from: seg.timestamp))]: \(escapeHTML(seg.text))</p>"
            }
        }
        return html
    }

    public static func formatMarkdownNote(
        title: String,
        meetingApp: String,
        date: Date,
        summary: String,
        decisions: [String],
        actionItems: [String],
        segments: [MeetingTranscriptSegment],
        participants: [String] = []
    ) -> String {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short

        var md = "# \(title)\n\n"
        md += "- **Source:** \(meetingApp)\n"
        md += "- **Date:** \(df.string(from: date))\n"
        if let line = MeetingMetadataFormatter.participantsLine(participants) {
            md += "- **Participants:** \(line)\n"
        }
        md += "\n"
        md += "## Summary\n\(summary)\n\n"
        if !decisions.isEmpty {
            md += "## Key Decisions\n" + decisions.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
        }
        if !actionItems.isEmpty {
            md += "## Action Items\n" + actionItems.map { "- [ ] \($0)" }.joined(separator: "\n") + "\n\n"
        }
        if !segments.isEmpty {
            md += "## Transcript\n" + segments.map {
                let star = $0.isHighlighted ? "⭐ " : ""
                return "\(star)**\($0.displaySpeaker):** \($0.text)"
            }.joined(separator: "\n\n") + "\n"
        }
        return md
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func writeLocalBackup(title: String, date: Date, markdown: String) -> URL? {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("Vela/meetings", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd-HHmm"
        let slug = title
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let filename = "\(df.string(from: date))-\(slug.isEmpty ? "meeting" : String(slug.prefix(40))).md"
        let url = dir.appendingPathComponent(filename)
        try? markdown.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static func createAppleNote(folderName: String, htmlBody: String) async -> (ok: Bool, error: String?) {
        await Task.detached(priority: .utility) {
            let script = """
            on run argv
                set targetFolder to item 1 of argv
                set noteBody to item 2 of argv
                tell application "Notes"
                    if not (exists folder targetFolder) then
                        make new folder with properties {name:targetFolder}
                    end if
                    make new note at folder targetFolder with properties {body:noteBody}
                end tell
            end run
            """
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", script, folderName, htmlBody]
            let errPipe = Pipe()
            proc.standardError = errPipe
            proc.standardOutput = FileHandle.nullDevice
            do {
                try proc.run()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                if proc.terminationStatus == 0 {
                    return (true, nil)
                }
                let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (false, errMsg?.isEmpty == false ? errMsg : "Apple Notes automation denied.")
            } catch {
                return (false, error.localizedDescription)
            }
        }.value
    }
}

/// Thread-safe counters shared by the audio queue and the monitor loop: buffer count, whether any real
/// audio has arrived, and system-stream voice activity for echo gating.
private final class SystemSignalState: @unchecked Sendable {
    private let lock = NSLock()
    private var buffers = 0
    private var everNonSilent = false
    private var voice = SystemVoiceActivity()

    func reset() {
        lock.withLock {
            buffers = 0
            everNonSilent = false
            voice = SystemVoiceActivity()
        }
    }

    func ingest(rms: Float, at time: TimeInterval) {
        lock.withLock {
            buffers += 1
            if rms > 0.00005 { everNonSilent = true }
            voice.ingest(rms: rms, at: time)
        }
    }

    func snapshot() -> (buffers: Int, everNonSilent: Bool) {
        lock.withLock { (buffers, everNonSilent) }
    }

    func voiceActive(at time: TimeInterval) -> Bool {
        lock.withLock { voice.isActive(at: time) }
    }
}

/// Receives system audio from either the Core Audio tap (`ingest`) or the ScreenCaptureKit fallback (`SCStreamOutput`).
private final class SystemAudioStreamOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private let signal: SystemSignalState
    private let onPCMBuffer: @Sendable (AVAudioPCMBuffer) -> Void
    private let onLevel: @Sendable (Double) -> Void
    private var lastLevelEmitTime: TimeInterval = 0

    init(
        request: SFSpeechAudioBufferRecognitionRequest,
        signal: SystemSignalState,
        onPCMBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
        onLevel: @escaping @Sendable (Double) -> Void
    ) {
        self.request = request
        self.signal = signal
        self.onPCMBuffer = onPCMBuffer
        self.onLevel = onLevel
    }

    func updateRequest(_ newRequest: SFSpeechAudioBufferRecognitionRequest?) {
        lock.withLock {
            self.request = newRequest
        }
    }

    func ingest(_ pcmBuffer: AVAudioPCMBuffer) {
        let now = Date().timeIntervalSinceReferenceDate
        signal.ingest(rms: MeetingTranscriberService.computeRMS(from: pcmBuffer), at: now)
        guard let activeRequest = lock.withLock({ self.request }) else { return }
        activeRequest.append(pcmBuffer)
        onPCMBuffer(pcmBuffer)
        if now - lastLevelEmitTime >= 0.08 {
            lastLevelEmitTime = now
            onLevel(MeetingTranscriberService.computeRMSLevel(from: pcmBuffer))
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        // Convert ScreenCaptureKit CMSampleBuffer into a clean AVAudioPCMBuffer so SFSpeechRecognizer never silently drops frames
        if let pcmBuffer = Self.makePCMBuffer(from: sampleBuffer) {
            ingest(pcmBuffer)
        } else if let activeRequest = lock.withLock({ self.request }) {
            activeRequest.appendAudioSampleBuffer(sampleBuffer)
        }
    }

    private static func makePCMBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return nil
        }
        var asbd = asbdPtr.pointee
        guard let audioFormat = AVAudioFormat(streamDescription: &asbd) else { return nil }

        let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numSamples > 0,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: AVAudioFrameCount(numSamples)) else {
            return nil
        }
        pcmBuffer.frameLength = AVAudioFrameCount(numSamples)

        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(numSamples),
            into: pcmBuffer.mutableAudioBufferList
        )
        return status == noErr ? pcmBuffer : nil
    }
}

extension MeetingTranscriberService {
    /// Exports meeting action items directly into Apple Reminders (`Vela Meetings` list) via native `osascript`.
    public static func exportActionItemsToAppleReminders(
        meetingTitle: String,
        items: [String]
    ) async -> (createdCount: Int, error: String?) {
        let cleanedItems = items
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleanedItems.isEmpty else {
            return (0, "No action items found in this meeting.")
        }

        func escapeAS(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: " ")
        }

        let safeTitle = escapeAS(meetingTitle)
        let makeLines = cleanedItems.map { item in
            let safeName = escapeAS(item)
            return "make new reminder with properties {name:\"\(safeName)\", body:\"From Vela Meeting: \(safeTitle)\"} at end of targetList"
        }.joined(separator: "\n        ")

        let script = """
        tell application "Reminders"
            if not (exists list "Vela Meetings") then
                make new list with properties {name:"Vela Meetings"}
            end if
            set targetList to list "Vela Meetings"
            \(makeLines)
        end tell
        """

        return await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-"]
            let inPipe = Pipe()
            let errPipe = Pipe()
            proc.standardInput = inPipe
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = errPipe
            do {
                try proc.run()
                inPipe.fileHandleForWriting.write(Data(script.utf8))
                try? inPipe.fileHandleForWriting.close()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                if proc.terminationStatus == 0 {
                    return (cleanedItems.count, nil)
                }
                let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (0, errText?.isEmpty == false ? errText : "Reminders automation permission denied.")
            } catch {
                return (0, error.localizedDescription)
            }
        }.value
    }
}
