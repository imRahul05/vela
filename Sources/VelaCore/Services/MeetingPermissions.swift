import AppKit
@preconcurrency import AVFoundation
import CoreGraphics
import EventKit
import Foundation
import Observation
@preconcurrency import Speech

public enum MeetingPermissionKind: String, CaseIterable, Sendable, Identifiable {
    case microphone
    case speech
    case systemAudio
    case calendar

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .microphone: return "Microphone"
        case .speech: return "Speech Recognition"
        case .systemAudio: return "System Audio Recording"
        case .calendar: return "Calendar"
        }
    }

    public var detail: String {
        switch self {
        case .microphone: return "Hears you. Used only while recording."
        case .speech: return "On-device transcription. Audio never leaves your Mac."
        case .systemAudio: return "Hears the other people on the call."
        case .calendar: return "Optional. Names the note and lists attendees (read-only, local)."
        }
    }

    /// Recording cannot start without these; Calendar only enriches notes.
    public var isRequired: Bool { self != .calendar }
}

public enum MeetingPermissionState: Sendable, Equatable {
    case granted
    case notDetermined
    case denied
    case restricted

    public var isGranted: Bool { self == .granted }
}

/// Pure mappings from system authorization values to `MeetingPermissionState`, plus deep links.
public enum MeetingPermissionMapping {
    public static func state(microphone status: AVAuthorizationStatus) -> MeetingPermissionState {
        switch status {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    public static func state(speech status: SFSpeechRecognizerAuthorizationStatus) -> MeetingPermissionState {
        switch status {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    /// Reading events needs full access; write-only access is treated as denied.
    public static func state(calendar status: EKAuthorizationStatus) -> MeetingPermissionState {
        switch status {
        case .fullAccess: return .granted
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied, .writeOnly: return .denied
        @unknown default: return .denied
        }
    }

    /// System audio has no public status API; this is the last result a tap probe or recording observed.
    public static let systemAudioDefaultsKey = "vela.meeting.systemAudio.lastKnown"

    public static func state(systemAudioLastKnown value: String?) -> MeetingPermissionState {
        switch value {
        case "granted": return .granted
        case "denied": return .denied
        default: return .notDetermined
        }
    }

    public static func settingsURL(for kind: MeetingPermissionKind) -> URL {
        let anchor: String
        switch kind {
        case .microphone: anchor = "Privacy_Microphone"
        case .speech: anchor = "Privacy_SpeechRecognition"
        case .systemAudio: anchor = "Privacy_AudioCapture"
        case .calendar: anchor = "Privacy_Calendars"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }

    /// Fallback pane for the ScreenCaptureKit path.
    public static let screenCaptureSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    /// First required permission that is not granted, in request order (mic, speech, system audio).
    public static func firstMissingRequired(_ states: [MeetingPermissionKind: MeetingPermissionState]) -> MeetingPermissionKind? {
        MeetingPermissionKind.allCases.first { $0.isRequired && states[$0]?.isGranted != true }
    }

    /// Mic and speech block recording; system audio degrades to mic-only with a visible banner.
    public static func canStartRecording(_ states: [MeetingPermissionKind: MeetingPermissionState]) -> Bool {
        states[.microphone]?.isGranted == true && states[.speech]?.isGranted == true
    }
}

@MainActor
@Observable
public final class MeetingPermissions {
    public private(set) var states: [MeetingPermissionKind: MeetingPermissionState] = [:]
    public private(set) var isProbingSystemAudio = false

    @ObservationIgnored private static let calendarPromptedKey = "vela.meeting.calendar.prompted"

    public init() { refresh() }

    public func state(_ kind: MeetingPermissionKind) -> MeetingPermissionState {
        states[kind] ?? .notDetermined
    }

    /// True when any required permission is missing (drives the Meetings checklist).
    public var needsAttention: Bool {
        MeetingPermissionMapping.firstMissingRequired(states) != nil
    }

    public func refresh() {
        states = [
            .microphone: MeetingPermissionMapping.state(microphone: AVCaptureDevice.authorizationStatus(for: .audio)),
            .speech: MeetingPermissionMapping.state(speech: SFSpeechRecognizer.authorizationStatus()),
            .systemAudio: MeetingPermissionMapping.state(systemAudioLastKnown: UserDefaults.standard.string(forKey: MeetingPermissionMapping.systemAudioDefaultsKey)),
            .calendar: MeetingPermissionMapping.state(calendar: EKEventStore.authorizationStatus(for: .event))
        ]
    }

    /// Recorded by recordings and probes, from any thread.
    public nonisolated static func recordSystemAudio(granted: Bool) {
        UserDefaults.standard.set(granted ? "granted" : "denied", forKey: MeetingPermissionMapping.systemAudioDefaultsKey)
    }

    // MARK: Requests

    public func request(_ kind: MeetingPermissionKind) async {
        switch kind {
        case .microphone:
            if state(.microphone) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            } else if !state(.microphone).isGranted {
                openSettings(.microphone)
            }
        case .speech:
            if state(.speech) == .notDetermined {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    SFSpeechRecognizer.requestAuthorization { _ in cont.resume() }
                }
            } else if !state(.speech).isGranted {
                openSettings(.speech)
            }
        case .systemAudio:
            await probeSystemAudio()
            if state(.systemAudio) == .denied { openSettings(.systemAudio) }
        case .calendar:
            if state(.calendar) == .notDetermined {
                _ = try? await EKEventStore().requestFullAccessToEvents()
            } else if !state(.calendar).isGranted {
                openSettings(.calendar)
            }
            UserDefaults.standard.set(true, forKey: Self.calendarPromptedKey)
        }
        refresh()
    }

    /// Requests, in order: microphone, speech, system audio, then Calendar (optional, asked once).
    /// Returns whether recording can start (microphone and speech granted).
    public func requestForRecording() async -> Bool {
        refresh()
        for kind in [MeetingPermissionKind.microphone, .speech] where state(kind) == .notDetermined {
            await request(kind)
        }
        guard MeetingPermissionMapping.canStartRecording(states) else { return false }
        if state(.systemAudio) != .granted { await probeSystemAudio() }
        if state(.calendar) == .notDetermined, !UserDefaults.standard.bool(forKey: Self.calendarPromptedKey) {
            await request(.calendar)
        }
        refresh()
        return true
    }

    public func openSettings(_ kind: MeetingPermissionKind) {
        NSWorkspace.shared.open(MeetingPermissionMapping.settingsURL(for: kind))
    }

    /// Explicit user action for the ScreenCaptureKit fallback: this is the call that makes macOS prompt.
    public func requestScreenCaptureFallback() {
        if !CGRequestScreenCaptureAccess() {
            NSWorkspace.shared.open(MeetingPermissionMapping.screenCaptureSettingsURL)
        }
    }

    // MARK: System audio probe

    /// Opens a tap for ~1.5 s, which makes macOS show its System Audio Recording prompt on first use.
    /// Granted if real audio arrives; denied if buffers are all zeros while output is playing; otherwise unknown.
    public func probeSystemAudio() async {
        guard !isProbingSystemAudio else { return }
        isProbingSystemAudio = true
        defer { isProbingSystemAudio = false }
        let result = await Task.detached(priority: .userInitiated) { Self.runProbe() }.value
        switch result {
        case .granted: Self.recordSystemAudio(granted: true)
        case .denied: Self.recordSystemAudio(granted: false)
        case .inconclusive: break
        }
        refresh()
    }

    private enum ProbeResult { case granted, denied, inconclusive }

    private nonisolated static func runProbe() -> ProbeResult {
        let tracker = ProbeTracker()
        let tap = SystemAudioTap { buffer in tracker.record(buffer) }
        do { try tap.start() } catch { return .inconclusive }
        defer { tap.stop() }
        var playing = false
        for _ in 0..<15 {
            Thread.sleep(forTimeInterval: 0.1)
            playing = playing || SystemAudioTap.isDefaultOutputPlaying()
        }
        let snapshot = tracker.snapshot()
        if snapshot.nonSilent { return .granted }
        return snapshot.buffers > 0 && playing ? .denied : .inconclusive
    }
}

private final class ProbeTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var buffers = 0
    private var nonSilent = false

    func record(_ buffer: AVAudioPCMBuffer) {
        let loud = MeetingTranscriberService.computeRMSLevel(from: buffer) > 0
        lock.withLock {
            buffers += 1
            if loud { nonSilent = true }
        }
    }

    func snapshot() -> (buffers: Int, nonSilent: Bool) {
        lock.withLock { (buffers, nonSilent) }
    }
}
