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
        evaluate()
        scheduleNextCheck()
    }

    /// Sleeps until the earliest moment the user could cross the away threshold (idle time only grows
    /// without input), instead of polling every 5s. While away, polls every 5s to notice the return.
    private func scheduleNextCheck() {
        timer?.invalidate()
        let delay: TimeInterval = isAway
            ? 5
            : max(5, awayThresholdSeconds - currentIdleSeconds())
        let t = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.onStateChange != nil else { return }
                self.evaluate()
                self.scheduleNextCheck()
            }
        }
        t.tolerance = max(2, delay * 0.25)
        timer = t
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        onStateChange = nil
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
