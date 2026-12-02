import AppKit
import CoreGraphics
import Foundation
import Observation

public struct DisplayOption: Identifiable, Equatable, Sendable {
    public let id: CGDirectDisplayID
    public let name: String
    public let isBuiltIn: Bool
    public let hasHardwareNotch: Bool
    public let notchWidth: CGFloat
    public let notchHeight: CGFloat

    public init(
        id: CGDirectDisplayID,
        name: String,
        isBuiltIn: Bool,
        hasHardwareNotch: Bool,
        notchWidth: CGFloat,
        notchHeight: CGFloat
    ) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.hasHardwareNotch = hasHardwareNotch
        self.notchWidth = notchWidth
        self.notchHeight = notchHeight
    }
}

/// Manages multi-monitor discovery and selection.
/// Always defaults to the MacBook's built-in display, with one-click switching to any connected external monitor.
@MainActor
@Observable
public final class DisplayManager {
    public private(set) var displays: [DisplayOption] = []
    public var selectedDisplayId: CGDirectDisplayID? {
        didSet { onDisplayChanged?() }
    }
    public var onDisplayChanged: (() -> Void)?
    /// The display the user explicitly picked. `selectedDisplayId` falls back to the built-in screen while it is
    /// unplugged, and snaps back to this one as soon as it reconnects. Saved by display UUID (stable across
    /// relaunches, reboots and ports, unlike `CGDirectDisplayID`) so the notch stays where the user put it.
    private var preferredDisplayId: CGDirectDisplayID?
    private static let preferredDisplayKey = "vela.display.preferredUUID"

    private var screenObserver: NSObjectProtocol?

    public init() {
        refreshDisplays()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshDisplays()
            }
        }
    }

    public func stopObserving() {
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
    }

    public var activeDisplay: DisplayOption? {
        if let selected = selectedDisplayId, let match = displays.first(where: { $0.id == selected }) {
            return match
        }
        return displays.first(where: { $0.isBuiltIn }) ?? displays.first
    }

    public var activeScreen: NSScreen? {
        guard let targetId = activeDisplay?.id else { return NSScreen.main ?? NSScreen.screens.first }
        return NSScreen.screens.first(where: { Self.displayID(for: $0) == targetId }) ?? NSScreen.main ?? NSScreen.screens.first
    }

    public func selectDisplay(_ id: CGDirectDisplayID) {
        guard displays.contains(where: { $0.id == id }) else { return }
        preferredDisplayId = id
        if let uuid = Self.uuid(of: id) { UserDefaults.standard.set(uuid, forKey: Self.preferredDisplayKey) }
        selectedDisplayId = id
    }

    public func refreshDisplays() {
        let screens = NSScreen.screens
        var options: [DisplayOption] = []

        for screen in screens {
            let id = Self.displayID(for: screen)
            let isBuiltIn = CGDisplayIsBuiltin(id) != 0
            let notchMetrics = Self.measureNotch(on: screen)
            options.append(DisplayOption(
                id: id,
                name: screen.localizedName,
                isBuiltIn: isBuiltIn,
                hasHardwareNotch: notchMetrics.hasNotch,
                notchWidth: notchMetrics.width,
                notchHeight: notchMetrics.height
            ))
        }

        // Built-in display always listed first
        options.sort { lhs, rhs in
            if lhs.isBuiltIn != rhs.isBuiltIn { return lhs.isBuiltIn }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        self.displays = options

        // Resolve the saved choice to this session's display id (ids can change between launches and reconnects).
        if let saved = UserDefaults.standard.string(forKey: Self.preferredDisplayKey),
           let match = options.first(where: { Self.uuid(of: $0.id) == saved }) {
            preferredDisplayId = match.id
        }

        // Use the user's chosen display whenever it is connected (re-attaching after a reconnect); otherwise
        // fall back to Built-in / first screen without forgetting the preference.
        if let preferred = preferredDisplayId, options.contains(where: { $0.id == preferred }) {
            selectedDisplayId = preferred
        } else if let current = selectedDisplayId, preferredDisplayId == nil, options.contains(where: { $0.id == current }) {
            onDisplayChanged?()
        } else {
            selectedDisplayId = options.first(where: { $0.isBuiltIn })?.id ?? options.first?.id
        }
    }

    private static func uuid(of id: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return (screen.deviceDescription[key] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) } ?? CGMainDisplayID()
    }

    private static func measureNotch(on screen: NSScreen) -> (hasNotch: Bool, width: CGFloat, height: CGFloat) {
        let safeTop = screen.safeAreaInsets.top
        if safeTop > 0,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            let gap = max(0, right.minX - left.maxX)
            if gap > 80 {
                return (true, gap, safeTop)
            }
        }
        // Fallback dimensions for external monitors without a physical notch
        let menuBarHeight = max(24, screen.frame.maxY - screen.visibleFrame.maxY)
        return (false, 190, min(menuBarHeight, 32))
    }
}
