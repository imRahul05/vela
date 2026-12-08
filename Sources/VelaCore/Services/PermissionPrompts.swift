@preconcurrency import AVFoundation
import Foundation
import Speech

/// macOS answers permission prompts on a background TCC queue. A completion closure created inside
/// `@MainActor` code inherits main-actor isolation, and Swift 6 traps (`dispatch_assert_queue_fail`) the moment
/// macOS calls it. These helpers are `nonisolated`, so their closures never carry an actor and can't crash.
public enum PermissionPrompts {
    public nonisolated static func requestMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                AVCaptureDevice.requestAccess(for: .audio) { granted in cont.resume(returning: granted) }
            }
        default: return false
        }
    }

    public nonisolated static func requestSpeech() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        guard current == .notDetermined else { return current }
        return await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in cont.resume(returning: status) }
        }
    }
}

/// Live state of the system-audio tap, readable at `GET /diagnostics/meeting-audio` so a silent capture can be
/// explained (permission vs. wrong stream vs. nothing playing) without guessing.
public struct SystemAudioDiagnostics: Codable, Sendable {
    public var tapCreated = false
    public var deviceStarted = false
    public var lastError: String?
    public var tapFormat: String?
    public var outputDeviceUID: String?
    public var deviceInputStreams = 0
    public var callbackStreams = 0
    public var tapStreamIndex = 0
    public var buffers = 0
    public var nonSilentBuffers = 0
    public var peak: Float = 0
    public var outputPlaying = false
    public var updatedAt: Date?

    private static let lock = NSLock()
    nonisolated(unsafe) private static var current = SystemAudioDiagnostics()

    public static func snapshot() -> SystemAudioDiagnostics {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    static func update(_ change: (inout SystemAudioDiagnostics) -> Void) {
        lock.lock(); defer { lock.unlock() }
        change(&current)
        current.updatedAt = Date()
    }

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        current = SystemAudioDiagnostics()
        current.updatedAt = Date()
    }
}
