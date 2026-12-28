import Foundation

/// What hovering the collapsed notch does.
/// `.expand` opens the hub exactly like a click (default), `.peek` only widens the wings with a one-line summary,
/// `.off` ignores hover.
public enum NotchHoverAction: String, Sendable, CaseIterable, Identifiable {
    case expand, peek, off
    public var id: String { rawValue }

    public static let defaultsKey = "vela.notch.hoverAction"
    /// Pre-1.10 boolean ("Hover Peek" toggle).
    public static let legacyPeekKey = "vela.notch.hoverPeekEnabled"
    public static let `default`: NotchHoverAction = .expand

    public var title: String {
        switch self {
        case .expand: "Expand"
        case .peek: "Peek (wider)"
        case .off: "Off"
        }
    }

    /// Reads the new key; otherwise migrates the legacy toggle (explicitly off -> `.off`, anything else -> default).
    public static func load(from defaults: UserDefaults = .standard) -> NotchHoverAction {
        if let raw = defaults.string(forKey: defaultsKey), let v = NotchHoverAction(rawValue: raw) { return v }
        if defaults.object(forKey: legacyPeekKey) != nil, defaults.bool(forKey: legacyPeekKey) == false { return .off }
        return .default
    }
}

/// Turns pointer positions into "hovering the collapsed notch". A pointer that was already there when the notch closed
/// (Esc, a click, an alert that timed out) doesn't count until it has left once; one that comes back counts at once.
public struct HoverGate: Equatable, Sendable {
    private var wasCollapsed = true
    private var isParked = false

    public init() {}

    /// Also true right after a collapse, until the first look at where the pointer is.
    public var holdsBack: Bool { isParked || !wasCollapsed }

    public mutating func update(isCollapsed: Bool, pointerOnNotch: Bool) -> Bool {
        if isCollapsed && !wasCollapsed { isParked = pointerOnNotch }
        wasCollapsed = isCollapsed
        if !pointerOnNotch { isParked = false }
        return isCollapsed && pointerOnNotch && !isParked
    }
}

/// Pure decisions behind hover-to-open, kept free of UI so they can be tested.
public enum HoverIntent {
    /// Pointer must rest this long before the hub opens (a cursor passing to the menu bar never triggers it).
    public static let expandDelay: Double = 0.2
    /// Pointer must stay away this long before a hover-opened hub / card closes again.
    public static let collapseGrace: Double = 0.4
    public static func shouldExpand(
        action: NotchHoverAction,
        isCollapsed: Bool,
        dropDownShowing: Bool,
        recordingOwnsNotch: Bool,
        screenLocked: Bool,
        mouseButtonHeld: Bool
    ) -> Bool {
        action == .expand && isCollapsed && !dropDownShowing && !recordingOwnsNotch && !screenLocked && !mouseButtonHeld
    }

    /// A hover-opened hub closes when the pointer is away, unless the user engaged with it (then it behaves like a click-opened hub).
    public static func shouldAutoCollapse(openedByHover: Bool, interacted: Bool, pointerInside: Bool) -> Bool {
        openedByHover && !interacted && !pointerInside
    }

    /// Music wings/bubble hover opens the Now Playing card (not the hub); `.off` disables it too.
    public static func shouldOpenMusicCard(action: NotchHoverAction, musicAvailable: Bool, cardOpen: Bool, mouseButtonHeld: Bool) -> Bool {
        action != .off && musicAvailable && !cardOpen && !mouseButtonHeld
    }

    /// A hover-opened card closes once the pointer has left the card + wings area and no button is held
    /// (a seek drag may stray outside). Interaction does not pin it: it closes on the next exit after the interaction ends.
    public static func shouldAutoCloseMusicCard(openedByHover: Bool, pointerInside: Bool, mouseButtonHeld: Bool) -> Bool {
        openedByHover && !pointerInside && !mouseButtonHeld
    }
}
