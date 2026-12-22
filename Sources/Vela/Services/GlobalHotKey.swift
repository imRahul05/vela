import Carbon
import Foundation

/// Zero-overhead global hotkey manager using Carbon's RegisterEventHotKey.
/// Supports multiple independent shortcuts (e.g. ⌃⌥Space for Hub + ⌥D for Universal Dictation).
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

        /// Settings: Control + Option + Comma (works even when Vela isn't the active app)
        public static let controlOptionComma = Shortcut(
            keyCode: UInt32(kVK_ANSI_Comma),
            modifiers: UInt32(controlKey | optionKey),
            displayLabel: "⌃⌥,"
        )

        /// Universal Voice Dictation toggle: Option + D
        public static let optionD = Shortcut(
            keyCode: UInt32(kVK_ANSI_D),
            modifiers: UInt32(optionKey),
            displayLabel: "⌥D"
        )

        /// Vela Lens Spotlight overlay: Control + S
        public static let controlS = Shortcut(
            keyCode: UInt32(kVK_ANSI_S),
            modifiers: UInt32(controlKey),
            displayLabel: "⌃S"
        )

        /// Vela Lens Spotlight overlay + instant hands-free Voice: Control + Shift + S
        public static let controlShiftS = Shortcut(
            keyCode: UInt32(kVK_ANSI_S),
            modifiers: UInt32(controlKey | shiftKey),
            displayLabel: "⌃⇧S"
        )
    }

    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var handlers: [UInt32: () -> Void] = [:]
    private var shortcuts: [UInt32: Shortcut] = [:]
    /// Set while our menu panel is open: it shows these keys itself, and they must not also fire globally.
    public var isPaused = false {
        didSet {
            hotKeyRefs.values.forEach { UnregisterEventHotKey($0) }
            hotKeyRefs.removeAll()
            if !isPaused { shortcuts.forEach { bind(id: $0, shortcut: $1) } }
        }
    }
    private var eventHandlerRef: EventHandlerRef?
    public private(set) var currentShortcut: Shortcut = .controlOptionSpace

    private static var activeInstance: GlobalHotKey?

    public init() {}

    public func register(_ shortcut: Shortcut = .controlOptionSpace, onTrigger: @escaping () -> Void) {
        self.currentShortcut = shortcut
        register(id: 1, shortcut: shortcut, onTrigger: onTrigger)
    }

    public func register(id: UInt32, shortcut: Shortcut, onTrigger: @escaping () -> Void) {
        unregister(id: id)
        ensureEventHandlerInstalled()
        handlers[id] = onTrigger
        shortcuts[id] = shortcut
        if !isPaused { bind(id: id, shortcut: shortcut) }
    }

    private func bind(id: UInt32, shortcut: Shortcut) {
        let hotKeyID = EventHotKeyID(signature: OSType(0x56454C41), id: id) // 'VELA'
        var ref: EventHotKeyRef?
        RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if let ref {
            hotKeyRefs[id] = ref
        }
    }

    public func unregister(id: UInt32) {
        if let ref = hotKeyRefs.removeValue(forKey: id) {
            UnregisterEventHotKey(ref)
        }
        handlers.removeValue(forKey: id)
        shortcuts.removeValue(forKey: id)
    }

    public func unregister() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        handlers.removeAll()
        shortcuts.removeAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private func ensureEventHandlerInstalled() {
        Self.activeInstance = self
        guard eventHandlerRef == nil else { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            let triggeredId: UInt32 = (status == noErr && hotKeyID.id > 0) ? hotKeyID.id : 1
            Task { @MainActor in
                GlobalHotKey.activeInstance?.handlers[triggeredId]?()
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
    }
}
