import AppKit
import ApplicationServices
@preconcurrency import AVFoundation
import Carbon
import Foundation
import Speech

public enum DictationEngineKind: String, Sendable, Equatable {
    case neuralSpeech = "Neural Speech"
    case legacyDictation = "macOS Dictation"
}

public enum DictationPhase: Equatable, Sendable {
    case idle
    case listening(engine: DictationEngineKind)
    case polishing
    case inserted(preview: String, autoPasted: Bool)
    case error(String)

    public var isActive: Bool {
        switch self {
        case .idle: return false
        default: return true
        }
    }
}

/// Privacy-first, 100% on-device Universal Voice Dictation engine for macOS.
/// - Automatically prefers Apple's macOS 26 Neural `SpeechAnalyzer` + `SpeechTranscriber` when installed
///   (and queues background model download via `AssetInventory` when supported), with instant seamless
///   fallback to `SFSpeechRecognizer` so dictation always works with zero wait.
/// - Uses a passive `AVAudioEngine` mic tap (NO VPIO) so it never ducks music/meetings.
/// - Injects transcribed text directly into the currently focused macOS app via Accessibility `⌘V`
///   with automatic clipboard preservation, or falls back to clipboard copy if Accessibility isn't granted.
@MainActor
public final class UniversalDictationService {
    public private(set) var activeEngine: DictationEngineKind = .legacyDictation
    public private(set) var isListening: Bool = false

    private var audioEngine: AVAudioEngine?
    private var legacyRequest: SFSpeechAudioBufferRecognitionRequest?
    private var legacyTask: SFSpeechRecognitionTask?

    private var neuralAnalyzer: SpeechAnalyzer?
    private var neuralInputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var neuralResultsTask: Task<Void, Never>?
    private var modelDownloadTask: Task<Void, Never>?

    private var committedSegments: [String] = []
    private var liveVolatileText: String = ""
    private var latestLegacyText: String = ""

    private var onTranscriptUpdate: ((String) -> Void)?
    private var onAudioLevelUpdate: ((Double) -> Void)?

    public init() {}

    public nonisolated static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    public nonisolated static func requestAccessibilityPermissionPrompt() {
        let key = "AXTrustedCheckOptionPrompt"
        let opts = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    public var currentTranscript: String {
        let joined: String
        if activeEngine == .neuralSpeech {
            let parts = committedSegments + (liveVolatileText.isEmpty ? [] : [liveVolatileText])
            joined = parts.joined(separator: " ")
        } else {
            joined = latestLegacyText
        }
        return Self.normalizeSpaces(joined)
    }

    /// Starts live mic capture using macOS 26 Neural Speech if installed, else seamless legacy Dictation fallback.
    public func startListening(
        onTranscript: @escaping @MainActor (String) -> Void,
        onAudioLevel: @escaping @MainActor (Double) -> Void
    ) async throws -> DictationEngineKind {
        await stopAudioCaptureOnly()

        let micGranted = await Self.requestMicrophonePermission()
        guard micGranted else {
            throw DictationError.microphonePermissionDenied
        }

        let speechAuthorized = await Self.requestSpeechPermission()
        guard speechAuthorized else {
            throw DictationError.speechPermissionDenied
        }

        self.onTranscriptUpdate = onTranscript
        self.onAudioLevelUpdate = onAudioLevel
        self.committedSegments = []
        self.liveVolatileText = ""
        self.latestLegacyText = ""

        if await tryStartNeuralSpeech() {
            self.activeEngine = .neuralSpeech
            self.isListening = true
            return .neuralSpeech
        }

        try startLegacySpeech()
        self.activeEngine = .legacyDictation
        self.isListening = true
        return .legacyDictation
    }

    /// Finalizes capture and returns the full transcribed string.
    public func stopAndFinalize() async -> String {
        guard isListening else { return currentTranscript }
        isListening = false

        stopMicEngine()

        if activeEngine == .neuralSpeech {
            neuralInputContinuation?.finish()
            neuralInputContinuation = nil
            if let analyzer = neuralAnalyzer {
                try? await analyzer.finalizeAndFinishThroughEndOfInput()
            }
            // Brief grace wait for final result emission
            try? await Task.sleep(nanoseconds: 140_000_000)
            neuralResultsTask?.cancel()
            neuralResultsTask = nil
            neuralAnalyzer = nil
        } else {
            legacyRequest?.endAudio()
            try? await Task.sleep(nanoseconds: 220_000_000)
            legacyTask?.finish()
            legacyTask = nil
            legacyRequest = nil
        }

        onAudioLevelUpdate?(0)
        return currentTranscript
    }

    public func cancel() async {
        isListening = false
        await stopAudioCaptureOnly()
        committedSegments = []
        liveVolatileText = ""
        latestLegacyText = ""
        onAudioLevelUpdate?(0)
    }

    /// Inserts `text` into whichever macOS app currently has focus (Notes, WhatsApp, Antigravity, Claude Code, etc.).
    /// Returns `true` if auto-pasted via Accessibility `⌘V`, or `false` if copied to clipboard as graceful fallback.
    @discardableResult
    public func insertIntoFocusedApp(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let pasteboard = NSPasteboard.general
        guard Self.hasAccessibilityPermission else {
            pasteboard.clearContents()
            pasteboard.setString(trimmed, forType: .string)
            return false
        }

        // Keep everything that was copied (an image or a file as well as text) and put it back afterwards.
        // Both writes are marked transient, so clipboard managers, Vela's own included, skip them.
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        let previous: [NSPasteboardItem] = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        pasteboard.clearContents()
        pasteboard.setString(trimmed, forType: .string)
        pasteboard.setData(Data(), forType: transient)
        let ownChange = pasteboard.changeCount

        // Synthesize native ⌘V into the focused app without stealing focus
        guard let source = CGEventSource(stateID: .hidSystemState),
              let vDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let vUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
            return false
        }
        vDown.flags = .maskCommand
        vUp.flags = .maskCommand
        vDown.post(tap: .cgAnnotatedSessionEventTap)
        vUp.post(tap: .cgAnnotatedSessionEventTap)

        // Restore the user's previous clipboard contents cleanly after the target app reads pasteboard
        if !previous.isEmpty {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(280))
                guard pasteboard.changeCount == ownChange else { return } // something else was copied meanwhile
                pasteboard.clearContents()
                previous.first?.setData(Data(), forType: transient)
                pasteboard.writeObjects(previous)
            }
        }
        return true
    }

    public nonisolated static func normalizeSpaces(_ text: String) -> String {
        text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    // MARK: - macOS 26 Neural Speech Engine (SpeechAnalyzer + SpeechTranscriber)

    private func tryStartNeuralSpeech() async -> Bool {
        guard SpeechTranscriber.isAvailable else { return false }

        var targetLocale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current)
        if targetLocale == nil {
            targetLocale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US"))
        }
        guard let locale = targetLocale else { return false }

        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        let status = await AssetInventory.status(forModules: [transcriber])

        switch status {
        case .installed:
            break
        case .supported:
            // Kick off background download for future sessions without blocking the user right now
            if modelDownloadTask == nil {
                modelDownloadTask = Task.detached(priority: .utility) {
                    if let req = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                        try? await req.downloadAndInstall()
                    }
                }
            }
            return false
        case .downloading, .unsupported:
            return false
        @unknown default:
            return false
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0 else { return false }

        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber],
            considering: inputFormat
        ) else {
            return false
        }

        let converter = AVAudioConverter(from: inputFormat, to: analyzerFormat)
        var capturedContinuation: AsyncStream<AnalyzerInput>.Continuation?
        let inputSequence = AsyncStream<AnalyzerInput> { continuation in
            capturedContinuation = continuation
        }
        guard let continuation = capturedContinuation else { return false }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        do {
            try await analyzer.prepareToAnalyze(in: analyzerFormat)
            try await analyzer.start(inputSequence: inputSequence)
        } catch {
            continuation.finish()
            return false
        }

        self.neuralAnalyzer = analyzer
        self.neuralInputContinuation = continuation

        self.neuralResultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard !Task.isCancelled else { break }
                    let piece = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    let isFinal = result.isFinal
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        if isFinal {
                            if !piece.isEmpty {
                                self.committedSegments.append(piece)
                            }
                            self.liveVolatileText = ""
                        } else {
                            self.liveVolatileText = piece
                        }
                        self.onTranscriptUpdate?(self.currentTranscript)
                    }
                }
            } catch {
                // Stream ended or cancelled cleanly
            }
        }

        Self.installNeuralTap(
            on: inputNode,
            inputFormat: inputFormat,
            analyzerFormat: analyzerFormat,
            converter: converter,
            continuation: continuation
        ) { [weak self] level in
            Task { @MainActor [weak self] in
                self?.onAudioLevelUpdate?(level)
            }
        }

        do {
            engine.prepare()
            try engine.start()
            self.audioEngine = engine
            return true
        } catch {
            inputNode.removeTap(onBus: 0)
            continuation.finish()
            neuralResultsTask?.cancel()
            neuralResultsTask = nil
            neuralAnalyzer = nil
            neuralInputContinuation = nil
            return false
        }
    }

    // MARK: - Automatic Legacy Fallback (SFSpeechRecognizer)

    private func startLegacySpeech() throws {
        let recognizer = SFSpeechRecognizer(locale: Locale.current)
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        guard let recognizer, recognizer.isAvailable else {
            throw DictationError.recognizerUnavailable
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        request.contextualStrings = [
            "Vela", "Antigravity", "Claude", "Claude Code", "Codex", "OpenCode",
            "Next.js", "TypeScript", "SwiftUI", "Vercel", "GitHub", "PR", "CI",
            "ngl", "tbh", "imo", "fr", "localhost"
        ]

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0 else {
            throw DictationError.audioInputUnavailable
        }

        Self.installLegacyTap(
            on: inputNode,
            inputFormat: inputFormat,
            request: request
        ) { [weak self] level in
            Task { @MainActor [weak self] in
                self?.onAudioLevelUpdate?(level)
            }
        }

        engine.prepare()
        try engine.start()

        self.audioEngine = engine
        self.legacyRequest = request
        self.legacyTask = Self.startLegacyRecognitionTask(
            recognizer: recognizer,
            request: request
        ) { [weak self] text in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.latestLegacyText = text
                self.onTranscriptUpdate?(self.currentTranscript)
            }
        }
    }

    // MARK: - Helpers

    private func stopAudioCaptureOnly() async {
        stopMicEngine()
        neuralInputContinuation?.finish()
        neuralInputContinuation = nil
        neuralResultsTask?.cancel()
        neuralResultsTask = nil
        if let analyzer = neuralAnalyzer {
            await analyzer.cancelAndFinishNow()
            neuralAnalyzer = nil
        }
        legacyRequest?.endAudio()
        legacyTask?.cancel()
        legacyTask = nil
        legacyRequest = nil
    }

    private func stopMicEngine() {
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }
    }

    /// Nonisolated so TCC's background XPC callback never triggers a Swift 6 MainActor assertion crash.
    private nonisolated static func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { cont in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    cont.resume(returning: granted)
                }
            }
        default:
            return false
        }
    }

    /// Nonisolated so TCC's background callback never triggers a Swift 6 MainActor assertion crash.
    private nonisolated static func requestSpeechPermission() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { cont in
                SFSpeechRecognizer.requestAuthorization { status in
                    cont.resume(returning: status == .authorized)
                }
            }
        default:
            return false
        }
    }

    /// Nonisolated tap installer so AVAudioEngine's realtime audio callback is never MainActor-asserted.
    private nonisolated static func installNeuralTap(
        on inputNode: AVAudioInputNode,
        inputFormat: AVAudioFormat,
        analyzerFormat: AVAudioFormat,
        converter: AVAudioConverter?,
        continuation: AsyncStream<AnalyzerInput>.Continuation,
        onLevel: @escaping @Sendable (Double) -> Void
    ) {
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { buffer, _ in
            let level = Self.computeRMSLevel(buffer: buffer)
            onLevel(level)
            if let converted = Self.convert(buffer: buffer, using: converter, to: analyzerFormat) {
                continuation.yield(AnalyzerInput(buffer: converted))
            } else if inputFormat == analyzerFormat {
                continuation.yield(AnalyzerInput(buffer: buffer))
            }
        }
    }

    private nonisolated static func installLegacyTap(
        on inputNode: AVAudioInputNode,
        inputFormat: AVAudioFormat,
        request: SFSpeechAudioBufferRecognitionRequest,
        onLevel: @escaping @Sendable (Double) -> Void
    ) {
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
            request.append(buffer)
            let level = Self.computeRMSLevel(buffer: buffer)
            onLevel(level)
        }
    }

    private nonisolated static func startLegacyRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onText: @escaping @Sendable (String) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, _ in
            guard let result else { return }
            onText(result.bestTranscription.formattedString)
        }
    }

    private nonisolated static func computeRMSLevel(buffer: AVAudioPCMBuffer) -> Double {
        guard let channelData = buffer.floatChannelData else { return 0 }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }
        let samples = channelData[0]
        var sum: Float = 0
        for i in 0..<frameCount {
            let s = samples[i]
            sum += s * s
        }
        let rms = sqrt(sum / Float(frameCount))
        return min(1.0, max(0.0, Double(rms) * 8.5))
    }

    private nonisolated static func convert(
        buffer: AVAudioPCMBuffer,
        using converter: AVAudioConverter?,
        to targetFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        guard let converter else { return nil }
        let ratio = targetFormat.sampleRate / max(1, buffer.format.sampleRate)
        let capacity = AVAudioFrameCount(max(1, ceil(Double(buffer.frameLength) * ratio)))
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            return nil
        }
        nonisolated(unsafe) var provided = false
        var error: NSError?
        converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard error == nil, outBuffer.frameLength > 0 else { return nil }
        return outBuffer
    }
}

public enum DictationError: LocalizedError, Sendable {
    case microphonePermissionDenied
    case speechPermissionDenied
    case recognizerUnavailable
    case audioInputUnavailable

    public var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "Enable Microphone access for Vela in System Settings."
        case .speechPermissionDenied:
            return "Enable Speech Recognition for Vela in System Settings."
        case .recognizerUnavailable:
            return "Speech recognition is temporarily unavailable."
        case .audioInputUnavailable:
            return "No active microphone input detected."
        }
    }
}
