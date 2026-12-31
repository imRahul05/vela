import Foundation

/// Pure layout, trigger-key, and action mapping logic for the `vela-trackpad` opt-in plugin.
/// Coordinates follow Apple MultitouchSupport normalized space: `x` in `0...1` (left→right), `y` in `0...1` (bottom→top).
public enum TrackpadControlLogic {
    public static let triggerKeyDefaultsKey = "vela.trackpad.triggerKey"
    public static let hudEnabledDefaultsKey = "vela.trackpad.hudEnabled"

    public enum TriggerKey: String, CaseIterable, Sendable, Identifiable {
        case rightOption = "rightOption"
        case rightCommand = "rightCommand"
        case controlOption = "controlOption"
        case fnKey = "fnKey"

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .rightOption: return "Right ⌥"
            case .rightCommand: return "Right ⌘"
            case .controlOption: return "⌃⌥"
            case .fnKey: return "fn / Globe"
            }
        }
    }

    public enum TopButton: String, CaseIterable, Sendable, Equatable {
        case previous, playPause, next

        public var title: String {
            switch self {
            case .previous: return "Previous"
            case .playPause: return "Play/Pause"
            case .next: return "Next"
            }
        }

        public var sfSymbol: String {
            switch self {
            case .previous: return "backward.fill"
            case .playPause: return "playpause.fill"
            case .next: return "forward.fill"
            }
        }
    }

    public enum Action: String, CaseIterable, Sendable, Equatable {
        case missionControl
        case toggleVelaHub
        case lockScreen
        case muteAudio
        case playPause
        case previousTrack
        case nextTrack

        public var title: String {
            switch self {
            case .missionControl: return "Mission Control"
            case .toggleVelaHub: return "Toggle Vela Hub"
            case .lockScreen: return "Lock Screen"
            case .muteAudio: return "Mute Audio"
            case .playPause: return "Play / Pause"
            case .previousTrack: return "Previous Track"
            case .nextTrack: return "Next Track"
            }
        }
    }

    public enum Zone: Sendable, Equatable {
        /// Left edge vertical brightness slider (`0...1` bottom to top).
        case leftEdge(Double)
        /// Right edge vertical volume slider (`0...1` bottom to top).
        case rightEdge(Double)
        /// Top media control buttons (`Previous`, `Play/Pause`, `Next`).
        case topButton(TopButton)
        /// Bottom-left corner quick tap (Mute audio).
        case bottomLeftCorner
        /// Bottom-right corner quick tap (Toggle Vela Hub).
        case bottomRightCorner
        /// Center drawing surface for `$1 UnistrokeRecognizer` shapes.
        case centerCanvas
    }

    /// Maps normalized trackpad coordinates (`x`, `y` in `0...1`, origin bottom-left) to an active control zone.
    public static func classify(x: Double, y: Double) -> Zone {
        let cx = min(1, max(0, x))
        let cy = min(1, max(0, y))

        if cy < 0.14 {
            if cx <= 0.18 { return .bottomLeftCorner }
            if cx >= 0.82 { return .bottomRightCorner }
        }
        if cx <= 0.14 && cy >= 0.14 && cy <= 0.90 {
            let level = min(1, max(0, (cy - 0.14) / (0.90 - 0.14)))
            return .leftEdge(level)
        }
        if cx >= 0.86 && cy >= 0.14 && cy <= 0.90 {
            let level = min(1, max(0, (cy - 0.14) / (0.90 - 0.14)))
            return .rightEdge(level)
        }
        if cy >= 0.82 && cx > 0.14 && cx < 0.86 {
            let span = (cx - 0.14) / (0.86 - 0.14)
            if span < 1.0 / 3.0 { return .topButton(.previous) }
            if span < 2.0 / 3.0 { return .topButton(.playPause) }
            return .topButton(.next)
        }
        return .centerCanvas
    }

    /// Relative edge-slider math: starting at `startLevel` (e.g. 70%) anywhere on the edge
    /// moves smoothly up/down by finger delta instead of jumping to the finger's absolute Y position.
    public static func relativeSliderLevel(
        startLevel: Double,
        anchorY: Double,
        currentY: Double,
        sensitivity: Double = 1.35
    ) -> Double {
        let delta = (currentY - anchorY) * sensitivity
        return min(1.0, max(0.0, startLevel + delta))
    }

    /// Default mapping from built-in unistroke template IDs to macOS / Vela actions.
    public static func action(forTemplateId id: String) -> Action? {
        switch id {
        case "circle": return .missionControl
        case "vee": return .toggleVelaHub
        case "zee": return .lockScreen
        case "em": return .muteAudio
        case "play": return .playPause
        default: return nil
        }
    }

    /// Human-readable summary of built-in drawn shapes for Settings and HUD hints.
    public static let builtInGestureSummary: String = "Circle → Mission Control · V → Vela Hub · Z → Lock · M → Mute · > → Play/Pause"
}
