import Foundation

/// Pure layout, trigger-key, and configurable gesture-binding logic for the `vela-trackpad` opt-in plugin.
/// Coordinates follow Apple MultitouchSupport normalized space: `x` in `0...1` (left→right), `y` in `0...1` (bottom→top).
public enum TrackpadControlLogic {
    public static let triggerKeyDefaultsKey = "vela.trackpad.triggerKey"
    public static let hudEnabledDefaultsKey = "vela.trackpad.hudEnabled"
    public static let gestureBindingsDefaultsKey = "vela.trackpad.gestureBindings"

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

    public enum Action: String, CaseIterable, Codable, Sendable, Equatable, Identifiable {
        case missionControl
        case toggleVelaHub
        case startDictation
        case lockScreen
        case muteAudio
        case playPause
        case previousTrack
        case nextTrack

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .missionControl: return "Mission Control"
            case .toggleVelaHub: return "Toggle Vela Hub"
            case .startDictation: return "Voice Dictation"
            case .lockScreen: return "Lock Screen"
            case .muteAudio: return "Mute Audio"
            case .playPause: return "Play / Pause"
            case .previousTrack: return "Previous Track"
            case .nextTrack: return "Next Track"
            }
        }

        public var sfSymbol: String {
            switch self {
            case .missionControl: return "rectangle.3.group"
            case .toggleVelaHub: return "sparkles"
            case .startDictation: return "mic.fill"
            case .lockScreen: return "lock.fill"
            case .muteAudio: return "speaker.slash.fill"
            case .playPause: return "playpause.fill"
            case .previousTrack: return "backward.fill"
            case .nextTrack: return "forward.fill"
            }
        }
    }

    public enum GestureTarget: Codable, Sendable, Equatable {
        case system(Action)
        case openApp(path: String, name: String)
        case openURL(String)
        case keyCombo(keyCode: UInt16, modifiers: UInt64, label: String)

        public var displayTitle: String {
            switch self {
            case .system(let action): return action.title
            case .openApp(_, let name): return name
            case .openURL(let raw):
                let stripped = raw
                    .replacingOccurrences(of: "https://", with: "")
                    .replacingOccurrences(of: "http://", with: "")
                return stripped.split(separator: "/").first.map(String.init) ?? raw
            case .keyCombo(_, _, let label): return label
            }
        }

        public var sfSymbol: String {
            switch self {
            case .system(let action): return action.sfSymbol
            case .openApp: return "app.fill"
            case .openURL: return "globe"
            case .keyCombo: return "command"
            }
        }

        public var appPath: String? {
            if case .openApp(let path, _) = self { return path }
            return nil
        }
    }

    public struct GestureBinding: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var symbolLabel: String
        public var name: String
        public var target: GestureTarget
        public var isEnabled: Bool
        public var isBuiltIn: Bool
        /// Normalized points for user-recorded shapes; `nil` for built-in default templates.
        public var customPoints: [UnistrokeRecognizer.Point]?

        public init(
            id: String,
            symbolLabel: String,
            name: String,
            target: GestureTarget,
            isEnabled: Bool = true,
            isBuiltIn: Bool = false,
            customPoints: [UnistrokeRecognizer.Point]? = nil
        ) {
            self.id = id
            self.symbolLabel = symbolLabel
            self.name = name
            self.target = target
            self.isEnabled = isEnabled
            self.isBuiltIn = isBuiltIn
            self.customPoints = customPoints
        }

        /// Preview points in normalized 0...1 box space for rendering mini vector thumbnails.
        public var previewPoints: [UnistrokeRecognizer.Point] {
            let source: [UnistrokeRecognizer.Point]
            if let custom = customPoints, custom.count >= 2 {
                source = custom
            } else if let tmpl = UnistrokeRecognizer.defaultTemplates.first(where: { $0.id == id }) {
                source = tmpl.points
            } else {
                return []
            }
            var minX = Double.infinity, maxX = -Double.infinity
            var minY = Double.infinity, maxY = -Double.infinity
            for p in source {
                if p.x < minX { minX = p.x }
                if p.x > maxX { maxX = p.x }
                if p.y < minY { minY = p.y }
                if p.y > maxY { maxY = p.y }
            }
            let span = max(max(maxX - minX, maxY - minY), 1e-4)
            let padX = (span - (maxX - minX)) * 0.5
            let padY = (span - (maxY - minY)) * 0.5
            return source.map { p in
                UnistrokeRecognizer.Point(
                    x: (p.x - minX + padX) / span,
                    y: (p.y - minY + padY) / span
                )
            }
        }
    }

    public static let defaultGestureBindings: [GestureBinding] = [
        GestureBinding(id: "circle", symbolLabel: "O", name: "Circle", target: .system(.missionControl), isBuiltIn: true),
        GestureBinding(id: "vee", symbolLabel: "V", name: "V", target: .system(.toggleVelaHub), isBuiltIn: true),
        GestureBinding(id: "zee", symbolLabel: "Z", name: "Z", target: .system(.lockScreen), isBuiltIn: true),
        GestureBinding(id: "em", symbolLabel: "M", name: "M", target: .system(.muteAudio), isBuiltIn: true),
        GestureBinding(id: "play", symbolLabel: ">", name: "Play", target: .system(.playPause), isBuiltIn: true)
    ]

    public static func loadGestureBindings(from defaults: UserDefaults = .standard) -> [GestureBinding] {
        guard let data = defaults.data(forKey: gestureBindingsDefaultsKey),
              let decoded = try? JSONDecoder().decode([GestureBinding].self, from: data),
              !decoded.isEmpty else {
            return defaultGestureBindings
        }
        return decoded
    }

    public static func saveGestureBindings(_ bindings: [GestureBinding], to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(bindings) {
            defaults.set(data, forKey: gestureBindingsDefaultsKey)
        }
    }

    public static func buildRecognizer(for bindings: [GestureBinding]) -> UnistrokeRecognizer {
        var templates: [UnistrokeRecognizer.Template] = []
        for binding in bindings where binding.isEnabled {
            if let custom = binding.customPoints, custom.count >= 6 {
                templates.append(UnistrokeRecognizer.Template(id: binding.id, name: binding.name, rawPoints: custom))
            } else {
                let matchingBuiltIns = UnistrokeRecognizer.defaultTemplates.filter { $0.id == binding.id }
                templates.append(contentsOf: matchingBuiltIns)
            }
        }
        return UnistrokeRecognizer(templates: templates)
    }

    public static func normalizedURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("://") {
            return URL(string: trimmed)
        }
        return URL(string: "https://\(trimmed)")
    }

    public enum Zone: Sendable, Equatable {
        /// Left full-height vertical brightness slider (`0...1` bottom to top).
        case leftEdge(Double)
        /// Right full-height vertical volume slider (`0...1` bottom to top).
        case rightEdge(Double)
        /// Top full-width media control tiles (`Previous`, `Play/Pause`, `Next`).
        case topButton(TopButton)
        /// Center drawing surface for `$1 UnistrokeRecognizer` shapes.
        case centerCanvas
    }

    /// Maps normalized trackpad coordinates (`x`, `y` in `0...1`, origin bottom-left) to an active bento zone.
    public static func classify(x: Double, y: Double) -> Zone {
        let cx = min(1, max(0, x))
        let cy = min(1, max(0, y))

        if cy >= 0.78 {
            if cx < 1.0 / 3.0 { return .topButton(.previous) }
            if cx < 2.0 / 3.0 { return .topButton(.playPause) }
            return .topButton(.next)
        }
        if cx <= 0.14 {
            let level = min(1, max(0, cy / 0.78))
            return .leftEdge(level)
        }
        if cx >= 0.86 {
            let level = min(1, max(0, cy / 0.78))
            return .rightEdge(level)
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
        relativeSliderState(startLevel: startLevel, anchorY: anchorY, currentY: currentY, sensitivity: sensitivity).clamped
    }

    /// Returns clamped level (`0...1`) plus signed overshoot (`-0.35...0.35`) for Control Center rubber-band feedback.
    public static func relativeSliderState(
        startLevel: Double,
        anchorY: Double,
        currentY: Double,
        sensitivity: Double = 1.35
    ) -> (clamped: Double, overshoot: Double) {
        let raw = startLevel + (currentY - anchorY) * sensitivity
        if raw > 1.0 {
            return (1.0, min(0.35, raw - 1.0))
        }
        if raw < 0.0 {
            return (0.0, max(-0.35, raw))
        }
        return (raw, 0.0)
    }

    /// Legacy mapping helper kept for compatibility and tests.
    public static func action(forTemplateId id: String) -> Action? {
        guard let binding = defaultGestureBindings.first(where: { $0.id == id }),
              case .system(let action) = binding.target else {
            return nil
        }
        return action
    }

    /// Human-readable summary of built-in drawn shapes for Settings.
    public static let builtInGestureSummary: String = "Circle → Mission Control · V → Vela Hub · Z → Lock · M → Mute · > → Play/Pause"
}
