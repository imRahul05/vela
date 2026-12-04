import AppKit
import AudioToolbox
@preconcurrency import AVFoundation
import CoreAudio
import CoreGraphics
import CoreMedia
import Darwin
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
/// - Captures your Mic (`AVAudioEngine`, passive HAL tap with hardware sample-rate sync) + remote System Audio
///   (`SystemAudioTap` CoreAudio process tap downmixed to non-interleaved mono, with `ScreenCaptureKit` fallback).
/// - Runs two independent macOS 26 Neural `SpeechAnalyzer` + `SpeechTranscriber` streams (`You` + `Meeting`)
///   on a shared monotonic `mach_absolute_time` clock so both tracks transcribe simultaneously without colliding
///   in legacy `SFSpeechRecognizer`, with acoustic + word-timestamp speaker-echo stripping on laptop speakers.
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
    private var usingNeuralSpeechAnalyzer: Bool = false
    private var rotationTask: Task<Void, Never>?
    private var healthMonitorTask: Task<Void, Never>?
    private var localeDownloadTask: Task<Void, Never>?
    private var lastSystemSpeechAt: TimeInterval = 0

    private var hostClock = MeetingHostClock()
    private let echoCoordinator = MeetingEchoCoordinator()

    // Dual macOS 26 Neural SpeechAnalyzer sessions (independent per track — never collide)
    private var youSpeechSession: MeetingTrackSpeechSession?
    private var meetingSpeechSession: MeetingTrackSpeechSession?

    // Microphone capture & hot-swap observers
    private var audioEngine: AVAudioEngine?
    private var micGeneration: Int = 0
    private var micConfigObserver: NSObjectProtocol?
    private var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?
    private var micRebuildWorkItem: DispatchWorkItem?
    private var micRequest: SFSpeechAudioBufferRecognitionRequest?
    private var micTask: SFSpeechRecognitionTask?

    // System audio capture & hot-swap rebuild
    private var scStream: SCStream?
    private var systemTap: SystemAudioTap?
    private var systemRebuildWorkItem: DispatchWorkItem?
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
    /// Recently finished remote lines, used by the legacy SFSpeechRecognizer fallback echo filter.
    private var recentSystemTexts: [(text: String, at: TimeInterval)] = []
    private var lastMicText: String = ""
    private var lastSystemText: String = ""
    private var lastMicLevelEmitTime: TimeInterval = 0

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
            var streamAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioObjectPropertyScopeInput,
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
        self.echoCoordinator.reset()
        self.hostClock = MeetingHostClock()
        self.lastMicText = ""
        self.lastSystemText = ""
        self.lastSystemSpeechAt = 0
        self.preferOnDeviceRecognition = true
        self.didFallbackFromOnDevice = false
        self.usingNeuralSpeechAnalyzer = false

        // 1. Request Speech Recognition permission
        let speechStatus = await PermissionPrompts.requestSpeech()
        guard speechStatus == .authorized else {
            onStatus("Enable Speech Recognition for Vela in System Settings → Privacy & Security.")
            return (false, false)
        }

        // 2. Request Microphone permission
        let micGranted = await PermissionPrompts.requestMicrophone()
        guard micGranted else {
            onStatus("Enable Microphone access for Vela in System Settings → Privacy & Security.")
            return (false, false)
        }

        // 3. Prefer dual macOS 26 Neural SpeechAnalyzer + SpeechTranscriber (zero daemon collision, word timestamps)
        let localeResolution = await Self.resolveNeuralLocale()
        if let downloadable = localeResolution.downloadable {
            scheduleBackgroundLocaleInstall(downloadable, upgradeWhenReady: localeResolution.installed == nil)
        }

        var startedNeural = false
        if let neuralLocale = localeResolution.installed {
            startedNeural = await startDualNeuralSessions(locale: neuralLocale)
        }

        if !startedNeural {
            let chosenRecognizer: SFSpeechRecognizer?
            if let local = SFSpeechRecognizer(locale: Locale.current), local.isAvailable {
                chosenRecognizer = local
            } else if let enUS = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), enUS.isAvailable {
                chosenRecognizer = enUS
            } else {
                chosenRecognizer = nil
            }
            guard let fallbackRecognizer = chosenRecognizer else {
                onStatus("Apple Speech Recognizer is temporarily unavailable.")
                return (false, false)
            }
            self.recognizer = fallbackRecognizer
        }

        self.usingNeuralSpeechAnalyzer = startedNeural
        self.isActivelyRecording = true

        // 4. Start Microphone capture (`You`)
        let micStarted = startMicrophoneCapture()
        guard micStarted else {
            stopRecording()
            onStatus("Could not start microphone audio capture.")
            return (false, false)
        }
        installDefaultInputDeviceObserver()

        // 5. Start System Audio capture (`Meeting`) via CoreAudio process tap (with ScreenCaptureKit fallback)
        let systemStarted = await startSystemAudioCapture(resetSignalState: true)

        if !startedNeural {
            startRecognitionRotationLoop()
        }
        if systemStarted {
            startSystemHealthAndTurnMonitorLoop()
        }

        onStatus(MeetingCaptureStatus.statusMessage(
            health: systemStarted ? .starting : lastReportedHealth,
            diarization: enableDiarization
        ))
        return (true, systemStarted)
    }

    /// Re-opens system audio capture mid-meeting (after the user fixed a permission) without touching the mic.
    public func restartSystemAudio() async -> Bool {
        guard isActivelyRecording else { return false }
        await stopSystemCaptureOnly()
        let started = await startSystemAudioCapture(resetSignalState: true)
        if started { startSystemHealthAndTurnMonitorLoop() }
        return started
    }

    private var systemSourceActive: Bool { systemTap != nil || scStream != nil }

    // MARK: - Dual macOS 26 Neural SpeechAnalyzer Lifecycle

    private func startDualNeuralSessions(locale: Locale) async -> Bool {
        let youSession = MeetingTrackSpeechSession(speaker: .you, locale: locale) { [weak self] segment, isFinal in
            self?.handleNeuralTranscript(speaker: .you, segment: segment, isFinal: isFinal)
        }
        let meetingSession = MeetingTrackSpeechSession(speaker: .meeting, locale: locale) { [weak self] segment, isFinal in
            self?.handleNeuralTranscript(speaker: .meeting, segment: segment, isFinal: isFinal)
        }

        let youOK = await youSession.start()
        let meetingOK = await meetingSession.start()
        guard youOK && meetingOK else {
            youSession.cancel()
            meetingSession.cancel()
            return false
        }

        requestLock.withLock {
            self.youSpeechSession = youSession
            self.meetingSpeechSession = meetingSession
        }
        Self.log.info("Started dual macOS 26 SpeechAnalyzer streams for locale \(locale.identifier(.bcp47), privacy: .public)")
        return true
    }

    private func scheduleBackgroundLocaleInstall(_ locale: Locale, upgradeWhenReady: Bool) {
        guard localeDownloadTask == nil else { return }
        localeDownloadTask = Task.detached(priority: .utility) { [weak self] in
            let transcriber = SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults],
                attributeOptions: [.audioTimeRange]
            )
            if let req = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try? await req.downloadAndInstall()
            }
            _ = try? await AssetInventory.reserve(locale: locale)
            guard upgradeWhenReady, let self else { return }
            let installedNow = await SpeechTranscriber.installedLocales.contains {
                $0.identifier(.bcp47).lowercased() == locale.identifier(.bcp47).lowercased()
            }
            if installedNow {
                await self.upgradeActiveRecordingToNeural(locale: locale)
            }
        }
    }

    private func upgradeActiveRecordingToNeural(locale: Locale) async {
        guard isActivelyRecording, !usingNeuralSpeechAnalyzer else { return }
        guard await startDualNeuralSessions(locale: locale) else { return }
        rotationTask?.cancel()
        rotationTask = nil
        requestLock.withLock {
            self.usingNeuralSpeechAnalyzer = true
            self.micRequest?.endAudio()
            self.micTask?.cancel()
            self.micRequest = nil
            self.micTask = nil
            self.systemRequest?.endAudio()
            self.systemTask?.cancel()
            self.systemRequest = nil
            self.systemTask = nil
            self.streamOutput?.updateSpeechTargets(legacyRequest: nil, neuralSession: self.meetingSpeechSession)
        }
    }

    private func handleNeuralTranscript(
        speaker: MeetingSpeaker,
        segment: TimedTranscriptSegment,
        isFinal: Bool
    ) {
        guard isActivelyRecording else { return }
        let rawText = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawText.isEmpty else { return }

        if speaker == .meeting {
            echoCoordinator.recordRemoteSegment(segment, isFinal: isFinal)
            let now = Date().timeIntervalSinceReferenceDate
            requestLock.withLock {
                if isFinal {
                    recentSystemTexts.append((rawText, now))
                    if recentSystemTexts.count > 16 {
                        recentSystemTexts.removeFirst(recentSystemTexts.count - 16)
                    }
                    lastSystemText = ""
                    lastSystemSpeechAt = 0
                } else {
                    lastSystemText = rawText
                    lastSystemSpeechAt = now
                }
            }
            let speakerTag: SpeakerTag? = (isFinal && diarizationEnabled)
                ? diarizer.identifyCurrentSpeaker()
                : nil
            onTranscript?(.meeting, rawText, speakerTag, isFinal)
        } else {
            let now = Date().timeIntervalSinceReferenceDate
            let voiceActive = signalState.voiceActive(at: now)
            guard let cleanText = echoCoordinator.filterMicSegment(segment, systemVoiceActive: voiceActive) else {
                // If an earlier 1-2 word partial flashed before speaker bleed was clear, clear the live row
                let hadLivePartial: Bool = requestLock.withLock {
                    guard !isFinal, !lastMicText.isEmpty else { return false }
                    lastMicText = ""
                    return true
                }
                if hadLivePartial {
                    onTranscript?(.you, "", nil, false)
                }
                return
            }

            requestLock.withLock {
                lastMicText = isFinal ? "" : cleanText
            }
            onTranscript?(.you, cleanText, nil, isFinal)
        }
    }

    /// Matches Yogurt's `speechLocale`: exact BCP-47 tag first, then language+region, then language (so an `en-IN`
    /// Mac immediately uses an already-installed `en-US` Neural Engine asset without waiting on any download).
    private nonisolated static func resolveNeuralLocale() async -> (installed: Locale?, downloadable: Locale?) {
        guard SpeechTranscriber.isAvailable else { return (nil, nil) }
        let installed = await SpeechTranscriber.installedLocales
        let supported = await SpeechTranscriber.supportedLocales
        let preferredIDs = [Locale.current.identifier(.bcp47), "en-US"]

        var matchedInstalled: Locale?
        for id in preferredIDs {
            if let hit = matchSpeechLocale(id, in: installed) {
                matchedInstalled = hit
                break
            }
        }

        var downloadable: Locale?
        for id in preferredIDs {
            if let sup = matchSpeechLocale(id, in: supported),
               !installed.contains(where: { $0.identifier(.bcp47).lowercased() == sup.identifier(.bcp47).lowercased() }) {
                downloadable = sup
                break
            }
        }
        return (matchedInstalled, downloadable)
    }

    private nonisolated static func matchSpeechLocale(_ wanted: String, in locales: [Locale]) -> Locale? {
        let target = Locale(identifier: wanted)
        let ordered = locales.sorted { $0.identifier(.bcp47) < $1.identifier(.bcp47) }
        if let exact = ordered.first(where: { $0.identifier(.bcp47).lowercased() == target.identifier(.bcp47).lowercased() }) {
            return exact
        }
        guard let language = target.language.languageCode?.identifier else { return nil }
        if let region = target.language.region?.identifier,
           let regional = ordered.first(where: {
               $0.language.languageCode?.identifier == language && $0.language.region?.identifier == region
           }) {
            return regional
        }
        return ordered.first { $0.language.languageCode?.identifier == language }
    }

    // MARK: - Teardown & Graceful Finish

    private func stopSystemCaptureOnly() async {
        systemRebuildWorkItem?.cancel()
        systemRebuildWorkItem = nil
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
            streamOutput?.updateSpeechTargets(legacyRequest: nil, neuralSession: nil)
        }
        streamOutput = nil
    }

    private func reportHealth(_ health: SystemAudioHealth) {
        guard health != lastReportedHealth else { return }
        lastReportedHealth = health
        switch health {
        case .flowing:
            Self.recordSystemAudio(granted: true)
        case .silentWhilePlaying, .blockedOrStale:
            Self.recordSystemAudio(granted: false)
            Self.log.notice("System audio blocked: zero-only buffers after grace period; health=\(String(describing: health), privacy: .public)")
        default:
            break
        }
        onSystemAudioHealth?(health)
        if case .remoteVoicesMissing = MeetingCaptureStatus.banner(isRecording: true, health: health) {
            onStatus?(MeetingCaptureStatus.statusMessage(health: health, diarization: diarizationEnabled))
        } else if health == .flowing {
            onStatus?(MeetingCaptureStatus.statusMessage(health: .flowing, diarization: diarizationEnabled))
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

    /// Gracefully ends audio capture and flushes both SpeechAnalyzer / SFSpeechRecognizer streams before teardown.
    public func finishRecordingGracefully() async {
        isActivelyRecording = false
        rotationTask?.cancel()
        rotationTask = nil
        healthMonitorTask?.cancel()
        healthMonitorTask = nil
        localeDownloadTask?.cancel()
        localeDownloadTask = nil
        micRebuildWorkItem?.cancel()
        micRebuildWorkItem = nil
        systemRebuildWorkItem?.cancel()
        systemRebuildWorkItem = nil

        removeMicObservers()
        teardownMicEngine()

        systemTap?.stop()
        systemTap = nil
        if let stream = scStream {
            try? await stream.stopCapture()
        }
        scStream = nil

        let (youNeural, meetingNeural): (MeetingTrackSpeechSession?, MeetingTrackSpeechSession?) = requestLock.withLock {
            micRequest?.endAudio()
            systemRequest?.endAudio()
            streamOutput?.updateSpeechTargets(legacyRequest: nil, neuralSession: nil)
            let yn = youSpeechSession
            let mn = meetingSpeechSession
            youSpeechSession = nil
            meetingSpeechSession = nil
            return (yn, mn)
        }

        if youNeural != nil || meetingNeural != nil {
            async let finishYou: Void = { await youNeural?.finish() }()
            async let finishMeet: Void = { await meetingNeural?.finish() }()
            _ = await (finishYou, finishMeet)
        } else {
            try? await Task.sleep(nanoseconds: 350_000_000)
        }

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

        if !finalMic.isEmpty {
            onTranscript?(.you, finalMic, nil, true)
        }
        if !finalSys.isEmpty {
            let label: SpeakerTag? = diarizationEnabled ? diarizer.identifyCurrentSpeaker() : nil
            onTranscript?(.meeting, finalSys, label, true)
        }

        streamOutput = nil
        recognizer = nil
        usingNeuralSpeechAnalyzer = false
        onAudioLevel?(.you, 0)
        onAudioLevel?(.meeting, 0)
    }

    public func stopRecording() {
        isActivelyRecording = false
        rotationTask?.cancel()
        rotationTask = nil
        healthMonitorTask?.cancel()
        healthMonitorTask = nil
        localeDownloadTask?.cancel()
        localeDownloadTask = nil
        micRebuildWorkItem?.cancel()
        micRebuildWorkItem = nil
        systemRebuildWorkItem?.cancel()
        systemRebuildWorkItem = nil

        removeMicObservers()
        teardownMicEngine()

        requestLock.lock()
        let yn = youSpeechSession
        let mn = meetingSpeechSession
        youSpeechSession = nil
        meetingSpeechSession = nil

        micRequest?.endAudio()
        micRequest = nil
        micTask?.cancel()
        micTask = nil

        systemRequest?.endAudio()
        systemRequest = nil
        systemTask?.cancel()
        systemTask = nil
        streamOutput?.updateSpeechTargets(legacyRequest: nil, neuralSession: nil)
        requestLock.unlock()

        yn?.cancel()
        mn?.cancel()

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
        usingNeuralSpeechAnalyzer = false
        onAudioLevel?(.you, 0)
        onAudioLevel?(.meeting, 0)
    }

    // MARK: - Legacy Fallback Rotation & Health Monitor

    private func startRecognitionRotationLoop() {
        rotationTask?.cancel()
        rotationTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000_000)
                guard !Task.isCancelled, let self, self.isActivelyRecording, !self.usingNeuralSpeechAnalyzer else { break }
                self.rotateLegacyRecognitionRequests()
            }
        }
    }

    private func startSystemHealthAndTurnMonitorLoop() {
        healthMonitorTask?.cancel()
        healthMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard !Task.isCancelled, let self, self.isActivelyRecording else { break }
                if !self.usingNeuralSpeechAnalyzer {
                    self.flushLegacySystemTurnIfSilent()
                }
                self.evaluateSystemHealth()
            }
        }
    }

    private func flushLegacySystemTurnIfSilent() {
        guard isActivelyRecording, !usingNeuralSpeechAnalyzer, let recognizer else { return }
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
        output.updateSpeechTargets(legacyRequest: freshSys, neuralSession: nil)
        systemTask = makeRecognitionTask(recognizer: recognizer, request: freshSys, speaker: .meeting)
        requestLock.unlock()

        let speakerLabel: SpeakerTag? = diarizationEnabled ? diarizer.identifyCurrentSpeaker() : nil
        onTranscript?(.meeting, flushed, speakerLabel, true)
    }

    private func rotateLegacyRecognitionRequests() {
        guard isActivelyRecording, !usingNeuralSpeechAnalyzer, let recognizer else { return }
        requestLock.lock()
        var flushedMic: String?
        var flushedSys: String?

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
            output.updateSpeechTargets(legacyRequest: freshSys, neuralSession: nil)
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
            if let error, self.isActivelyRecording, !self.usingNeuralSpeechAnalyzer {
                let nsErr = error as NSError
                guard nsErr.code != 216 && nsErr.code != 209 else { return }
                if self.preferOnDeviceRecognition && !self.didFallbackFromOnDevice {
                    self.didFallbackFromOnDevice = true
                    self.preferOnDeviceRecognition = false
                    self.onStatus?("Switched to Apple Speech Recognition (offline locale model not downloaded)…")
                    self.rotateLegacyRecognitionRequests()
                }
            }
        }
    }

    // MARK: - Microphone Capture (Passive HAL Tap + Hardware Rate Sync + Hot-Swap Rebuild)

    private func startMicrophoneCapture() -> Bool {
        teardownMicEngine()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        // Do NOT enable VoiceProcessingIO (`setVoiceProcessingEnabled(true)`): on macOS it ducks Zoom / Meet audio
        // and forces Bluetooth headsets into degraded SCO mode. Speaker echo is stripped via `MeetingEchoCoordinator`.
        if let au = inputNode.audioUnit {
            Self.matchInputUnitSampleRate(au)
        }

        let hwFormat = inputNode.inputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0 && hwFormat.channelCount > 0 else { return false }

        var legacyReq: SFSpeechAudioBufferRecognitionRequest?
        requestLock.lock()
        micGeneration += 1
        let generation = micGeneration
        let isNeural = usingNeuralSpeechAnalyzer
        let activeRecognizer = recognizer
        if !isNeural, let activeRecognizer {
            let req = makeSpeechRequest(recognizer: activeRecognizer)
            self.micRequest = req
            legacyReq = req
        }
        requestLock.unlock()

        let clock = self.hostClock
        Self.installNonisolatedMicTap(on: inputNode, sampleRate: hwFormat.sampleRate) { [weak self] monoBuffer, hostTime in
            guard let self else { return }
            let ms = clock.ms(for: hostTime)
            self.ingestMicMonoBuffer(monoBuffer, atMs: ms, generation: generation)
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            return false
        }

        self.audioEngine = engine
        if let legacyReq, let activeRecognizer {
            requestLock.withLock {
                self.micTask = makeRecognitionTask(recognizer: activeRecognizer, request: legacyReq, speaker: .you)
            }
        }

        if micConfigObserver == nil {
            micConfigObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: nil,
                queue: nil
            ) { [weak self] notification in
                guard let self, (notification.object as? AVAudioEngine) === self.audioEngine else { return }
                self.scheduleMicRebuild()
            }
        }
        return true
    }

    private func ingestMicMonoBuffer(_ monoBuffer: AVAudioPCMBuffer, atMs ms: Double, generation: Int) {
        let (neural, legacyReq, valid): (MeetingTrackSpeechSession?, SFSpeechAudioBufferRecognitionRequest?, Bool) = requestLock.withLock {
            guard isActivelyRecording, generation == micGeneration else { return (nil, nil, false) }
            return (youSpeechSession, micRequest, true)
        }
        guard valid else { return }

        let rms = MeetingAudioBufferMath.computeRMS(from: monoBuffer)
        let durationMs = Double(monoBuffer.frameLength) / monoBuffer.format.sampleRate * 1000.0
        echoCoordinator.ingestEnvelope(isMic: true, rms: rms, startMs: ms, durationMs: durationMs)

        if let neural {
            neural.feed(monoBuffer, atMs: ms)
        } else {
            legacyReq?.append(monoBuffer)
        }

        let now = Date().timeIntervalSinceReferenceDate
        if now - lastMicLevelEmitTime >= 0.08 {
            lastMicLevelEmitTime = now
            onAudioLevel?(.you, Self.normalizeRMSLevel(rms))
        }
    }

    private func scheduleMicRebuild() {
        audioQueue.async { [weak self] in
            guard let self, self.isActivelyRecording else { return }
            self.micRebuildWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.isActivelyRecording else { return }
                _ = self.startMicrophoneCapture()
            }
            self.micRebuildWorkItem = item
            self.audioQueue.asyncAfter(deadline: .now() + 0.3, execute: item)
        }
    }

    private func installDefaultInputDeviceObserver() {
        guard defaultInputListenerBlock == nil else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleMicRebuild()
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, audioQueue, block) == noErr {
            defaultInputListenerBlock = block
        }
    }

    private func removeMicObservers() {
        if let obs = micConfigObserver {
            NotificationCenter.default.removeObserver(obs)
            micConfigObserver = nil
        }
        if let block = defaultInputListenerBlock {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, audioQueue, block)
            defaultInputListenerBlock = nil
        }
    }

    private func teardownMicEngine() {
        requestLock.withLock { micGeneration += 1 }
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }
    }

    /// Aligns the input AudioUnit's client sample rate with the hardware input rate so interfaces at 44.1 / 96 kHz
    /// or Bluetooth headsets at 16 kHz never fail `engine.start()` with `-10868`.
    private nonisolated static func matchInputUnitSampleRate(_ au: AudioUnit) {
        var hw = AudioStreamBasicDescription()
        var client = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioUnitGetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hw, &size) == noErr,
              hw.mSampleRate > 0 else { return }
        size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioUnitGetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &client, &size) == noErr,
              client.mSampleRate != hw.mSampleRate else { return }
        client.mSampleRate = hw.mSampleRate
        _ = AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &client, size)
    }

    /// Strictly `nonisolated` tap installer with `format: nil` so switching headsets never crashes on format mismatch
    /// or Swift 6 `@MainActor` queue assertions.
    private nonisolated static func installNonisolatedMicTap(
        on inputNode: AVAudioInputNode,
        sampleRate: Double,
        handler: @escaping @Sendable (AVAudioPCMBuffer, UInt64?) -> Void
    ) {
        let bufferSize = AVAudioFrameCount(max(512, Int(sampleRate / 10.0)))
        inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: nil) { buffer, time in
            guard let mono = MeetingAudioBufferMath.toNonInterleavedMono(buffer, firstChannelOnly: true) else { return }
            let hostTime: UInt64? = time.isHostTimeValid ? time.hostTime : nil
            handler(mono, hostTime)
        }
    }

    static func computeRMS(from buffer: AVAudioPCMBuffer) -> Float {
        MeetingAudioBufferMath.computeRMS(from: buffer)
    }

    static func computeRMSLevel(from buffer: AVAudioPCMBuffer) -> Double {
        normalizeRMSLevel(computeRMS(from: buffer))
    }

    private static func normalizeRMSLevel(_ rms: Float) -> Double {
        min(1.0, max(0.0, Double(rms) * 8.0))
    }

    // MARK: - System Audio Capture (CoreAudio Tap + Mid-Call Rebuild + ScreenCaptureKit Fallback)

    private func startSystemAudioCapture(resetSignalState: Bool) async -> Bool {
        if resetSignalState {
            signalState.reset()
        }

        let (neuralSession, activeRecognizer, isNeural): (MeetingTrackSpeechSession?, SFSpeechRecognizer?, Bool) = requestLock.withLock {
            (meetingSpeechSession, recognizer, usingNeuralSpeechAnalyzer)
        }

        let legacyRequest: SFSpeechAudioBufferRecognitionRequest? = (!isNeural && activeRecognizer != nil)
            ? makeSpeechRequest(recognizer: activeRecognizer!)
            : nil

        let output = makeSystemOutput(legacyRequest: legacyRequest, neuralSession: neuralSession)

        // Primary path: Core Audio process tap (`SystemAudioTap` outputs owned non-interleaved Float32 mono buffers).
        let tap = SystemAudioTap(
            onConfigurationChanged: { [weak self] in
                self?.scheduleSystemTapRebuild()
            },
            onBuffer: { [output] monoBuffer, hostTime in
                output.ingest(monoBuffer, hostTime: hostTime)
            }
        )
        do {
            try tap.start()
            adoptSystemSource(output: output, legacyRequest: legacyRequest, recognizer: activeRecognizer, resetClock: resetSignalState)
            self.systemTap = tap
            return true
        } catch {
            tap.stop()
        }

        // Fallback only when the tap API itself fails: ScreenCaptureKit, which needs Screen Recording.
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
            config.width = 2
            config.height = 2
            config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

            let stream = SCStream(filter: filter, configuration: config, delegate: nil)
            try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: audioQueue)
            try await stream.startCapture()

            self.scStream = stream
            adoptSystemSource(output: output, legacyRequest: legacyRequest, recognizer: activeRecognizer, resetClock: resetSignalState)
            return true
        } catch {
            reportHealth(.unavailable(needsScreenCapture: false))
            return false
        }
    }

    /// Rebuilds the CoreAudio tap seamlessly when the user switches between MacBook speakers and earphones/AirPods
    /// or when Bluetooth hands-free toggles between 48 kHz and 16 kHz mid-call.
    private func scheduleSystemTapRebuild() {
        audioQueue.async { [weak self] in
            guard let self, self.isActivelyRecording else { return }
            self.systemRebuildWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.isActivelyRecording, let output = self.streamOutput else { return }
                self.systemTap?.stop()
                self.systemTap = nil
                let freshTap = SystemAudioTap(
                    onConfigurationChanged: { [weak self] in
                        self?.scheduleSystemTapRebuild()
                    },
                    onBuffer: { [output] monoBuffer, hostTime in
                        output.ingest(monoBuffer, hostTime: hostTime)
                    }
                )
                do {
                    try freshTap.start()
                    self.systemTap = freshTap
                } catch {
                    freshTap.stop()
                }
            }
            self.systemRebuildWorkItem = item
            self.audioQueue.asyncAfter(deadline: .now() + 0.3, execute: item)
        }
    }

    private func makeSystemOutput(
        legacyRequest: SFSpeechAudioBufferRecognitionRequest?,
        neuralSession: MeetingTrackSpeechSession?
    ) -> SystemAudioStreamOutput {
        let clock = self.hostClock
        let echo = self.echoCoordinator
        return SystemAudioStreamOutput(
            legacyRequest: legacyRequest,
            neuralSession: neuralSession,
            hostClock: clock,
            signal: signalState,
            onEnvelope: { rms, startMs, durationMs in
                echo.ingestEnvelope(isMic: false, rms: rms, startMs: startMs, durationMs: durationMs)
            },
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
        legacyRequest: SFSpeechAudioBufferRecognitionRequest?,
        recognizer: SFSpeechRecognizer?,
        resetClock: Bool
    ) {
        requestLock.withLock {
            streamOutput = output
            systemRequest = legacyRequest
            if let legacyRequest, let recognizer {
                systemTask = makeRecognitionTask(recognizer: recognizer, request: legacyRequest, speaker: .meeting)
            }
        }
        if resetClock {
            systemStartedAt = Date().timeIntervalSinceReferenceDate
            reportHealth(.starting)
        }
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

        let backupURL = Self.writeLocalBackup(title: summaryResult.title, date: date, markdown: markdown)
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

    /// Detects when laptop speakers leaked a remote `Meeting` sentence into the user's mic (`You`) within a 3.5s window.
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

// MARK: - Shared Monotonic Host Clock & Thread-Safe Echo Coordinator

private struct MeetingHostClock: Sendable {
    private static let msPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000.0
    }()

    let startedHost: UInt64

    init(startedHost: UInt64 = mach_absolute_time()) {
        self.startedHost = startedHost
    }

    func ms(for hostTime: UInt64?) -> Double {
        let tick = hostTime ?? mach_absolute_time()
        guard tick >= startedHost else { return 0 }
        return Double(tick - startedHost) * Self.msPerTick
    }
}

private final class MeetingEchoCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var tracker = AcousticEchoTracker()
    private var committedRemote: [TimedTranscriptSegment] = []
    private var volatileRemote: TimedTranscriptSegment?

    func reset() {
        lock.withLock {
            tracker.reset()
            committedRemote.removeAll(keepingCapacity: true)
            volatileRemote = nil
        }
    }

    func ingestEnvelope(isMic: Bool, rms: Float, startMs: Double, durationMs: Double) {
        lock.withLock {
            tracker.ingest(isMic: isMic, rms: rms, startMs: startMs, durationMs: durationMs)
        }
    }

    func recordRemoteSegment(_ segment: TimedTranscriptSegment, isFinal: Bool) {
        lock.withLock {
            if isFinal {
                volatileRemote = nil
                committedRemote.append(segment)
                let cutoff = segment.endMs - 16_000.0
                committedRemote.removeAll { $0.endMs < cutoff }
            } else {
                volatileRemote = segment
            }
        }
    }

    func filterMicSegment(_ micSegment: TimedTranscriptSegment, systemVoiceActive: Bool) -> String? {
        let (remotes, hasEcho, span): ([TimedTranscriptSegment], Bool, (themActive: Bool, userLouderThanBleed: Bool)) = lock.withLock {
            let cutoff = micSegment.startMs - 14_000.0
            committedRemote.removeAll { $0.endMs < cutoff }
            let all = committedRemote + (volatileRemote.map { [$0] } ?? [])
            let echo = tracker.hasSpeakerEcho
            let assessment = tracker.spanAssessment(startMs: micSegment.startMs, endMs: micSegment.endMs)
            return (all, echo, assessment)
        }

        return MeetingEchoGate.filterMicTranscript(
            micText: micSegment.text,
            micStartMs: micSegment.startMs,
            micEndMs: micSegment.endMs,
            micWords: micSegment.words,
            remoteSegments: remotes,
            speakerEchoDetected: hasEcho || systemVoiceActive,
            themActiveInSpan: span.themActive || systemVoiceActive,
            userLouderThanBleed: span.userLouderThanBleed
        )
    }
}

// MARK: - Per-Track macOS 26 Neural SpeechAnalyzer Session (Modeled on Yogurt's `LiveSpeech`)

private final class MeetingTrackSpeechSession: @unchecked Sendable {
    static let maxRestarts = 5
    private static let mono16Format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!

    private let speaker: MeetingSpeaker
    private let locale: Locale
    private let onSegment: @Sendable (TimedTranscriptSegment, Bool) -> Void

    private let lock = NSLock()
    private var analyzer: SpeechAnalyzer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzerFormat: AVAudioFormat?
    private var toMono16Converter: AVAudioConverter?
    private var sourceSampleRate: Double = 0
    private var toAnalyzerConverter: AVAudioConverter?
    private var clock = SpeechClock(rate: 16_000)
    private var resultsTask: Task<Void, Never>?
    private var started = false
    private var finishing = false
    private var restarts = 0

    init(
        speaker: MeetingSpeaker,
        locale: Locale,
        onSegment: @escaping @Sendable (TimedTranscriptSegment, Bool) -> Void
    ) {
        self.speaker = speaker
        self.locale = locale
        self.onSegment = onSegment
    }

    func start() async -> Bool {
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: [.audioTimeRange]
        )
        let newAnalyzer = SpeechAnalyzer(modules: [transcriber])
        guard let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            return false
        }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let callback = self.onSegment

        let readerTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard !Task.isCancelled else { break }
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    let startMs = CMTimeGetSeconds(result.range.start) * 1000.0
                    let endMs = CMTimeGetSeconds(CMTimeRangeGetEnd(result.range)) * 1000.0
                    var words: [TimedTranscriptWord] = []
                    for run in result.text.runs {
                        guard let tr = run.audioTimeRange else { continue }
                        let w = String(result.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !w.isEmpty else { continue }
                        words.append(TimedTranscriptWord(
                            text: w,
                            startMs: CMTimeGetSeconds(tr.start) * 1000.0,
                            endMs: CMTimeGetSeconds(CMTimeRangeGetEnd(tr)) * 1000.0
                        ))
                    }
                    callback(TimedTranscriptSegment(text: text, startMs: startMs, endMs: endMs, words: words), result.isFinal)
                }
            } catch {
                await self?.restartAfterUnexpectedStop()
            }
        }

        do {
            try await newAnalyzer.prepareToAnalyze(in: bestFormat)
            try await newAnalyzer.start(inputSequence: stream)
        } catch {
            continuation.finish()
            readerTask.cancel()
            return false
        }

        let cancelledMeanwhile: Bool = lock.withLock {
            if finishing { return true }
            self.analyzer = newAnalyzer
            self.inputContinuation = continuation
            self.analyzerFormat = bestFormat
            self.toAnalyzerConverter = (bestFormat == Self.mono16Format)
                ? nil
                : AVAudioConverter(from: Self.mono16Format, to: bestFormat)
            self.clock = SpeechClock(rate: bestFormat.sampleRate)
            self.resultsTask = readerTask
            self.started = true
            return false
        }

        if cancelledMeanwhile {
            continuation.finish()
            readerTask.cancel()
            await newAnalyzer.cancelAndFinishNow()
            return false
        }
        return true
    }

    private func restartAfterUnexpectedStop() async {
        let shouldRestart: Bool = lock.withLock {
            guard !finishing, restarts < Self.maxRestarts else { return false }
            restarts += 1
            started = false
            inputContinuation?.finish()
            inputContinuation = nil
            return true
        }
        guard shouldRestart else { return }
        _ = await start()
    }

    /// Feeds an owned non-interleaved Float32 1-channel mono PCM buffer at meeting timestamp `ms`.
    func feed(_ monoBuffer: AVAudioPCMBuffer, atMs ms: Double) {
        lock.withLock {
            guard started, !finishing, let targetFormat = analyzerFormat, monoBuffer.frameLength > 0 else { return }

            let pcm16: AVAudioPCMBuffer
            if monoBuffer.format.sampleRate == 16_000
                && monoBuffer.format.commonFormat == .pcmFormatFloat32
                && monoBuffer.format.channelCount == 1
                && !monoBuffer.format.isInterleaved {
                pcm16 = monoBuffer
            } else {
                if monoBuffer.format.sampleRate != sourceSampleRate || toMono16Converter == nil {
                    sourceSampleRate = monoBuffer.format.sampleRate
                    toMono16Converter = AVAudioConverter(from: monoBuffer.format, to: Self.mono16Format)
                }
                guard let conv16 = toMono16Converter,
                      let converted16 = Self.convertBuffer(conv16, monoBuffer) else {
                    return
                }
                pcm16 = converted16
            }

            let finalBuffer: AVAudioPCMBuffer
            if targetFormat.sampleRate == 16_000
                && targetFormat.commonFormat == .pcmFormatFloat32
                && targetFormat.channelCount == 1
                && !targetFormat.isInterleaved {
                finalBuffer = pcm16
            } else {
                guard let convTarget = toAnalyzerConverter,
                      let convertedTarget = Self.convertBuffer(convTarget, pcm16) else {
                    return
                }
                finalBuffer = convertedTarget
            }

            guard finalBuffer.frameLength > 0 else { return }
            let startFrame = clock.place(atMs: ms, frames: Int(finalBuffer.frameLength))
            let startTime = CMTime(value: startFrame, timescale: CMTimeScale(targetFormat.sampleRate))
            inputContinuation?.yield(AnalyzerInput(buffer: finalBuffer, bufferStartTime: startTime))
        }
    }

    func finish() async {
        let (cont, an, task): (AsyncStream<AnalyzerInput>.Continuation?, SpeechAnalyzer?, Task<Void, Never>?) = lock.withLock {
            finishing = true
            started = false
            let c = inputContinuation
            let a = analyzer
            let t = resultsTask
            inputContinuation = nil
            analyzer = nil
            resultsTask = nil
            return (c, a, t)
        }
        cont?.finish()
        try? await an?.finalizeAndFinishThroughEndOfInput()
        try? await Task.sleep(nanoseconds: 120_000_000)
        task?.cancel()
    }

    func cancel() {
        let (cont, an, task): (AsyncStream<AnalyzerInput>.Continuation?, SpeechAnalyzer?, Task<Void, Never>?) = lock.withLock {
            finishing = true
            started = false
            let c = inputContinuation
            let a = analyzer
            let t = resultsTask
            inputContinuation = nil
            analyzer = nil
            resultsTask = nil
            return (c, a, t)
        }
        cont?.finish()
        task?.cancel()
        if let an {
            Task.detached(priority: .utility) {
                await an.cancelAndFinishNow()
            }
        }
    }

    private static func convertBuffer(_ converter: AVAudioConverter, _ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let ratio = converter.outputFormat.sampleRate / max(1.0, input.format.sampleRate)
        let capacity = AVAudioFrameCount(Double(input.frameLength) * ratio) + 256
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else {
            return nil
        }
        final class OnceBox: @unchecked Sendable {
            var supplied = false
            let buffer: AVAudioPCMBuffer
            init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        }
        let box = OnceBox(input)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if box.supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            box.supplied = true
            outStatus.pointee = .haveData
            return box.buffer
        }
        guard status != .error, output.frameLength > 0 else { return nil }
        return output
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

/// Receives system audio from either `SystemAudioTap` (`ingest`) or the `ScreenCaptureKit` fallback (`SCStreamOutput`),
/// guaranteeing non-interleaved Float32 mono buffers for SpeechAnalyzer, SFSpeechRecognizer, diarization, and level meters.
private final class SystemAudioStreamOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var legacyRequest: SFSpeechAudioBufferRecognitionRequest?
    private var neuralSession: MeetingTrackSpeechSession?
    private let hostClock: MeetingHostClock
    private let signal: SystemSignalState
    private let onEnvelope: @Sendable (Float, Double, Double) -> Void
    private let onPCMBuffer: @Sendable (AVAudioPCMBuffer) -> Void
    private let onLevel: @Sendable (Double) -> Void
    private var lastLevelEmitTime: TimeInterval = 0

    init(
        legacyRequest: SFSpeechAudioBufferRecognitionRequest?,
        neuralSession: MeetingTrackSpeechSession?,
        hostClock: MeetingHostClock,
        signal: SystemSignalState,
        onEnvelope: @escaping @Sendable (Float, Double, Double) -> Void,
        onPCMBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
        onLevel: @escaping @Sendable (Double) -> Void
    ) {
        self.legacyRequest = legacyRequest
        self.neuralSession = neuralSession
        self.hostClock = hostClock
        self.signal = signal
        self.onEnvelope = onEnvelope
        self.onPCMBuffer = onPCMBuffer
        self.onLevel = onLevel
    }

    func updateSpeechTargets(
        legacyRequest: SFSpeechAudioBufferRecognitionRequest?,
        neuralSession: MeetingTrackSpeechSession?
    ) {
        lock.withLock {
            self.legacyRequest = legacyRequest
            self.neuralSession = neuralSession
        }
    }

    func ingest(_ pcmBuffer: AVAudioPCMBuffer, hostTime: UInt64? = nil) {
        guard let mono = (!pcmBuffer.format.isInterleaved
            && pcmBuffer.format.channelCount == 1
            && pcmBuffer.format.commonFormat == .pcmFormatFloat32)
            ? pcmBuffer
            : MeetingAudioBufferMath.toNonInterleavedMono(pcmBuffer, firstChannelOnly: false) else {
            return
        }

        let now = Date().timeIntervalSinceReferenceDate
        let rms = MeetingAudioBufferMath.computeRMS(from: mono)
        signal.ingest(rms: rms, at: now)

        let ms = hostClock.ms(for: hostTime)
        let durationMs = Double(mono.frameLength) / mono.format.sampleRate * 1000.0
        onEnvelope(rms, ms, durationMs)

        let (activeNeural, activeLegacy) = lock.withLock { (self.neuralSession, self.legacyRequest) }
        if let activeNeural {
            activeNeural.feed(mono, atMs: ms)
        } else {
            activeLegacy?.append(mono)
        }

        onPCMBuffer(mono)
        if now - lastLevelEmitTime >= 0.08 {
            lastLevelEmitTime = now
            onLevel(MeetingTranscriberService.computeRMSLevel(from: mono))
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let hostTime: UInt64? = pts.isValid ? AudioConvertNanosToHostTime(UInt64(max(0, CMTimeGetSeconds(pts)) * 1_000_000_000)) : nil
        if let pcmBuffer = Self.makeMonoPCMBuffer(from: sampleBuffer) {
            ingest(pcmBuffer, hostTime: hostTime)
        }
    }

    private static func makeMonoPCMBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return nil
        }
        var asbd = asbdPtr.pointee
        guard let audioFormat = AVAudioFormat(streamDescription: &asbd) else { return nil }

        let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numSamples > 0,
              let rawBuffer = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: AVAudioFrameCount(numSamples)) else {
            return nil
        }
        rawBuffer.frameLength = AVAudioFrameCount(numSamples)

        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(numSamples),
            into: rawBuffer.mutableAudioBufferList
        )
        guard status == noErr else { return nil }
        return MeetingAudioBufferMath.toNonInterleavedMono(rawBuffer, firstChannelOnly: false)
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
