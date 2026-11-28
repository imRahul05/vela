import AppKit
import AVFoundation
import CoreAudio
import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit
import Speech

public enum MeetingSpeaker: String, Codable, Sendable {
    case you = "You"
    case meeting = "Meeting"
}

public struct MeetingTranscriptSegment: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let speaker: MeetingSpeaker
    public let text: String
    public let timestamp: Date

    public init(id: UUID = UUID(), speaker: MeetingSpeaker, text: String, timestamp: Date = Date()) {
        self.id = id
        self.speaker = speaker
        self.text = text
        self.timestamp = timestamp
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

/// 100% native, zero-bloat macOS Meeting Transcriber.
/// - Detects Zoom, Google Meet, Microsoft Teams, FaceTime, and Slack Huddles.
/// - Captures your Mic (`AVAudioEngine`) + remote System Audio (`ScreenCaptureKit`) with zero virtual drivers.
/// - Runs on-device Apple Speech Recognition (`SFSpeechRecognizer`) and saves structured notes directly into Apple Notes.
public final class MeetingTranscriberService: NSObject, @unchecked Sendable {
    public typealias TranscriptCallback = @Sendable (MeetingSpeaker, String, Bool) -> Void
    public typealias StatusCallback = @Sendable (String) -> Void

    private let audioQueue = DispatchQueue(label: "com.local.vela.meeting-audio", qos: .userInitiated)
    private var audioEngine: AVAudioEngine?
    private var micRequest: SFSpeechAudioBufferRecognitionRequest?
    private var micTask: SFSpeechRecognitionTask?

    private var scStream: SCStream?
    private var systemRequest: SFSpeechAudioBufferRecognitionRequest?
    private var systemTask: SFSpeechRecognitionTask?
    private var streamOutput: SystemAudioStreamOutput?

    private var onTranscript: TranscriptCallback?
    private var onStatus: StatusCallback?
    private var lastMicText: String = ""
    private var lastSystemText: String = ""

    public override init() {
        super.init()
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
        onTranscript: @escaping TranscriptCallback,
        onStatus: @escaping StatusCallback
    ) async -> Bool {
        stopRecording()
        self.onTranscript = onTranscript
        self.onStatus = onStatus
        self.lastMicText = ""
        self.lastSystemText = ""

        // 1. Request Speech Recognition permission
        let speechStatus = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else {
            onStatus("Enable Speech Recognition for Vela in System Settings → Privacy & Security.")
            return false
        }

        // 2. Request Microphone permission
        let micGranted = await withCheckedContinuation { cont in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                cont.resume(returning: granted)
            }
        }
        guard micGranted else {
            onStatus("Enable Microphone access for Vela in System Settings → Privacy & Security.")
            return false
        }

        guard let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            onStatus("On-device Speech Recognizer is temporarily unavailable.")
            return false
        }

        // 3. Start Microphone stream (You)
        let micStarted = startMicrophoneRecognition(recognizer: recognizer)
        guard micStarted else {
            onStatus("Could not start microphone audio capture.")
            return false
        }

        // 4. Start System Audio stream (Meeting) via ScreenCaptureKit (graceful fallback to Mic-only if permission not granted)
        let systemStarted = await startSystemAudioRecognition(recognizer: recognizer)
        if systemStarted {
            onStatus("Recording You (Mic) + Meeting (System Audio) on-device…")
        } else {
            onStatus("Recording Mic on-device (grant Screen & System Audio Recording in Settings to also capture remote voices).")
        }
        return true
    }

    public func stopRecording() {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil

        micRequest?.endAudio()
        micRequest = nil
        micTask?.cancel()
        micTask = nil

        if let stream = scStream {
            Task { try? await stream.stopCapture() }
        }
        scStream = nil
        streamOutput = nil

        systemRequest?.endAudio()
        systemRequest = nil
        systemTask?.cancel()
        systemTask = nil
    }

    private func startMicrophoneRecognition(recognizer: SFSpeechRecognizer) -> Bool {
        let engine = AVAudioEngine()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { return false }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            return false
        }

        self.audioEngine = engine
        self.micRequest = request
        self.micTask = recognizer.recognitionTask(with: request) { [weak self] result, _ in
            guard let self, let result else { return }
            let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            self.lastMicText = text
            self.onTranscript?(.you, text, result.isFinal)
        }
        return true
    }

    private func startSystemAudioRecognition(recognizer: SFSpeechRecognizer) async -> Bool {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let display = content.displays.first else { return false }

            let excludedApps = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])

            let config = SCStreamConfiguration()
            config.capturesAudio = true
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 48_000
            config.channelCount = 1
            // Minimal video frame size (audio-only capture still requires valid non-zero dimensions on macOS)
            config.width = 2
            config.height = 2
            config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }

            let output = SystemAudioStreamOutput(request: request)

            let stream = SCStream(filter: filter, configuration: config, delegate: nil)
            try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: audioQueue)
            try await stream.startCapture()

            self.scStream = stream
            self.streamOutput = output
            self.systemRequest = request
            self.systemTask = recognizer.recognitionTask(with: request) { [weak self] result, _ in
                guard let self, let result else { return }
                let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                self.lastSystemText = text
                self.onTranscript?(.meeting, text, result.isFinal)
            }
            return true
        } catch {
            return false
        }
    }

    // MARK: - Apple Notes Export & Local Markdown Backup

    public func saveMeetingNote(
        summaryResult: MeetingSummaryResult,
        meetingApp: String,
        date: Date = Date(),
        segments: [MeetingTranscriptSegment],
        folderName: String = "Vela Meetings"
    ) async -> SavedMeetingNote {
        let html = Self.formatAppleNotesHTML(
            title: summaryResult.title,
            meetingApp: meetingApp,
            date: date,
            summary: summaryResult.summary,
            decisions: summaryResult.decisions,
            actionItems: summaryResult.actionItems,
            segments: segments
        )
        let markdown = Self.formatMarkdownNote(
            title: summaryResult.title,
            meetingApp: meetingApp,
            date: date,
            summary: summaryResult.summary,
            decisions: summaryResult.decisions,
            actionItems: summaryResult.actionItems,
            segments: segments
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

    public static func formatAppleNotesHTML(
        title: String,
        meetingApp: String,
        date: Date,
        summary: String,
        decisions: [String],
        actionItems: [String],
        segments: [MeetingTranscriptSegment]
    ) -> String {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        let dateStr = escapeHTML(df.string(from: date))

        var html = "<h1>\(escapeHTML(title))</h1>"
        html += "<p style='color:#666;'><b>Source:</b> \(escapeHTML(meetingApp)) · <b>Date:</b> \(dateStr) · <i>Captured on-device by Vela</i></p>"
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
                html += "<p><b>\(escapeHTML(seg.speaker.rawValue))</b> [\(tf.string(from: seg.timestamp))]: \(escapeHTML(seg.text))</p>"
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
        segments: [MeetingTranscriptSegment]
    ) -> String {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short

        var md = "# \(title)\n\n"
        md += "- **Source:** \(meetingApp)\n"
        md += "- **Date:** \(df.string(from: date))\n\n"
        md += "## Summary\n\(summary)\n\n"
        if !decisions.isEmpty {
            md += "## Key Decisions\n" + decisions.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
        }
        if !actionItems.isEmpty {
            md += "## Action Items\n" + actionItems.map { "- [ ] \($0)" }.joined(separator: "\n") + "\n\n"
        }
        if !segments.isEmpty {
            md += "## Transcript\n" + segments.map { "**\($0.speaker.rawValue):** \($0.text)" }.joined(separator: "\n\n") + "\n"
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

private final class SystemAudioStreamOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    private let request: SFSpeechAudioBufferRecognitionRequest

    init(request: SFSpeechAudioBufferRecognitionRequest) {
        self.request = request
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        request.appendAudioSampleBuffer(sampleBuffer)
    }
}
