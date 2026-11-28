import Carbon
import Foundation

/// Zero-overhead global hotkey using Carbon's RegisterEventHotKey.
/// Requires NO macOS Accessibility permissions and consumes 0% CPU when idle.
@MainActor
public final class GlobalHotKey {
    public struct Shortcut: Equatable, Sendable {
        public let keyCode: UInt32
        public let modifiers: UInt32
        public let displayLabel: String

        /// Default: Control + Option + Space (avoids Spotlight and Option+Space non-breaking space)
        public static let controlOptionSpace = Shortcut(
            keyCode: UInt32(kVK_Space),
            modifiers: UInt32(controlKey | optionKey),
            displayLabel: "⌃⌥Space"
        )

        public static let optionSpace = Shortcut(
            keyCode: UInt32(kVK_Space),
            modifiers: UInt32(optionKey),
            displayLabel: "⌥Space"
        )
    }

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var onTrigger: (() -> Void)?
    public private(set) var currentShortcut: Shortcut = .controlOptionSpace

    private static var activeInstance: GlobalHotKey?

    public init() {}

    public func register(_ shortcut: Shortcut = .controlOptionSpace, onTrigger: @escaping () -> Void) {
        unregister()
        self.onTrigger = onTrigger
        self.currentShortcut = shortcut
        Self.activeInstance = self

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, _, _ in
            Task { @MainActor in
                GlobalHotKey.activeInstance?.onTrigger?()
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )

        let hotKeyID = EventHotKeyID(signature: OSType(0x56454C41), id: 1) // 'VELA'
        RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    public func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }
}
