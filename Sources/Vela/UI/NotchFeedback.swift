import AppKit
import SwiftUI

/// Single source of truth for notch animation curves so Reduce Motion is honoured everywhere:
/// springs, scale and offset moves become short opacity crossfades.
enum VelaMotion {
    static let fade: Animation = .easeInOut(duration: 0.15)

    static func morph(reduceMotion: Bool) -> Animation {
        reduceMotion ? fade : .spring(response: 0.42, dampingFraction: 0.82)
    }

    static func snap(_ reduceMotion: Bool, _ duration: Double = 0.2) -> Animation {
        reduceMotion ? fade : .snappy(duration: duration)
    }

    /// Insert/remove transition for small pieces of content (replaces scale effects under Reduce Motion).
    static func pop(_ reduceMotion: Bool, scale: CGFloat = 0.85) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: scale))
    }

    /// Opacity + slide from the top edge (opacity only under Reduce Motion).
    static func slide(_ reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top))
    }

    /// For code paths without a SwiftUI environment.
    static var systemReduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

/// Trackpad haptics for user-initiated notch actions only (never for incoming events).
@MainActor
enum VelaHaptics {
    static let defaultsKey = "vela.haptics.enabled"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    static func setEnabled(_ on: Bool) { UserDefaults.standard.set(on, forKey: defaultsKey) }

    static func expandCollapse() { play(.levelChange) }
    static func tabSwitch() { play(.alignment) }
    static func decision() { play(.generic) }

    private static func play(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        guard isEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}

/// One modifier instead of a nested chain of accessibility modifiers keeps the generic view types (and binary) small.
struct VelaA11y: ViewModifier {
    let label: String?
    let hint: String?
    let value: String?
    let button: Bool
    let selected: Bool
    let children: AccessibilityChildBehavior

    private var traits: AccessibilityTraits {
        var t: AccessibilityTraits = []
        if button { t.formUnion(.isButton) }
        if selected { t.formUnion(.isSelected) }
        return t
    }

    func body(content: Content) -> some View {
        // Only override what was supplied, so combined child text stays readable when a field is omitted.
        content
            .accessibilityElement(children: children)
            .accessibilityLabel(Text(label ?? ""), isEnabled: label != nil)
            .accessibilityHint(Text(hint ?? ""), isEnabled: hint != nil)
            .accessibilityValue(Text(value ?? ""), isEnabled: value != nil)
            .accessibilityAddTraits(traits)
    }
}

extension View {
    func velaA11y(label: String? = nil, hint: String? = nil, value: String? = nil, button: Bool = false, selected: Bool = false, children: AccessibilityChildBehavior = .combine) -> some View {
        modifier(VelaA11y(label: label, hint: hint, value: value, button: button, selected: selected, children: children))
    }
}
