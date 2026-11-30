import Foundation

/// Where music shows while collapsed: widening the notch with wings, or a separate circle beside it.
public enum NowPlayingStyle: String, Sendable, CaseIterable, Identifiable {
    case inNotch, bubble
    public var id: String { rawValue }
}

/// Pure layout/visibility rules for the separate music bubble (kept out of the views so they are testable).
public enum NowPlayingBubbleRules {
    public static let diameter: Double = 30
    public static let gap: Double = 8

    /// Distance from the panel's centre line to the bubble's centre, given the notch's current visible width.
    public static func centerOffset(notchWidth: Double, onRight: Bool) -> Double {
        let magnitude = notchWidth / 2 + gap + diameter / 2
        return onRight ? magnitude : -magnitude
    }

    /// True when the bubble sits entirely inside a panel of `panelWidth` next to a notch of `notchWidth`.
    public static func fits(notchWidth: Double, panelWidth: Double) -> Bool {
        notchWidth / 2 + gap + diameter <= panelWidth / 2
    }

    /// Bubble coexists with agent badges and timers; it yields only to dictation and charging drop-downs,
    /// the 30 s paused rule, the expanded hub, and (when it would not fit) an approval/compact alert.
    public static func isVisible(
        installed: Bool, hasInfo: Bool, dictationActive: Bool, chargingDropDown: Bool,
        pausedLongerThanGrace: Bool, isCollapsed: Bool, isCompactAlert: Bool, fitsBesideNotch: Bool
    ) -> Bool {
        guard installed, hasInfo, !dictationActive, !chargingDropDown, !pausedLongerThanGrace else { return false }
        if isCollapsed { return true }
        return isCompactAlert && fitsBesideNotch
    }
}
