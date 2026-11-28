import CoreGraphics
import Foundation

/// Lightweight idle monitor using CoreGraphics input timestamps.
/// Runs zero work unless Away Mode is enabled.
@MainActor
public final class IdleMonitor {
    public var awayThresholdSeconds: TimeInterval = 60
    public private(set) var isAway: Bool = false

    private var timer: Timer?
    private var onStateChange: ((Bool) -> Void)?

    public init() {}

    public func start(onStateChange: @escaping (Bool) -> Void) {
        stop()
        self.onStateChange = onStateChange
        // Low-frequency 5s check for minimal battery/CPU impact
        let newTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.evaluate()
            }
        }
        newTimer.tolerance = 2.0
        self.timer = newTimer
        evaluate()
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        isAway = false
    }

    public func currentIdleSeconds() -> TimeInterval {
        let anyInput = CGEventType(rawValue: ~0) ?? .mouseMoved
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }

    private func evaluate() {
        let awayNow = currentIdleSeconds() >= awayThresholdSeconds
        if awayNow != isAway {
            isAway = awayNow
            onStateChange?(awayNow)
        }
    }
}
