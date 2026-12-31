import AppKit
@preconcurrency import ApplicationServices
import AudioToolbox
import CoreAudio
import CoreGraphics
import Foundation
import Observation
import VelaCore

// MARK: - MultitouchSupport.framework ABI (loaded dynamically via dlopen; 0 link-time dependency)

private struct MTPoint {
    var x: Float
    var y: Float
}

private struct MTVector {
    var position: MTPoint
    var velocity: MTPoint
}

private struct MTTouch {
    var frame: Int32
    var timestamp: Double
    var identifier: Int32
    var state: Int32
    var foo3: Int32
    var foo4: Int32
    var normalizedVector: MTVector
    var size: Float
    var unk2: Int32
    var angle: Float
    var majorAxis: Float
    var minorAxis: Float
    var mm: MTVector
    var unk3: Int32
    var unk4: Int32
}

private typealias MTDeviceRef = UnsafeMutableRawPointer
private typealias MTContactCallback = @convention(c) (MTDeviceRef?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
private typealias MTDeviceCreateListFn = @convention(c) () -> Unmanaged<CFArray>?
private typealias MTRegisterCallbackFn = @convention(c) (MTDeviceRef, MTContactCallback) -> Void
private typealias MTUnregisterCallbackFn = @convention(c) (MTDeviceRef, MTContactCallback) -> Void
private typealias MTDeviceStartFn = @convention(c) (MTDeviceRef, Int32) -> Void
private typealias MTDeviceStopFn = @convention(c) (MTDeviceRef) -> Void

private typealias DisplayServicesGetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
private typealias DisplayServicesSetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
private typealias SACLockScreenImmediateFn = @convention(c) () -> Void

/// Thread-safe bridge for the C multitouch callback (invoked on Apple's HID queue).
private final class TrackpadTouchBridge: @unchecked Sendable {
    static let shared = TrackpadTouchBridge()
    private let lock = NSLock()
    private var armed = false
    private var triggerKey: TrackpadControlLogic.TriggerKey = .rightOption
    private var handler: (@Sendable (Int32, Float, Float, Int32) -> Void)?

    func setArmed(_ value: Bool) {
        lock.lock(); armed = value; lock.unlock()
    }

    var isArmed: Bool {
        lock.lock(); defer { lock.unlock() }; return armed
    }

    func setTriggerKey(_ key: TrackpadControlLogic.TriggerKey) {
        lock.lock(); triggerKey = key; lock.unlock()
    }

    var currentTriggerKey: TrackpadControlLogic.TriggerKey {
        lock.lock(); defer { lock.unlock() }; return triggerKey
    }

    func setHandler(_ block: (@Sendable (Int32, Float, Float, Int32) -> Void)?) {
        lock.lock(); handler = block; lock.unlock()
    }

    func deliver(id: Int32, x: Float, y: Float, state: Int32) {
        lock.lock()
        let active = armed
        let cb = handler
        lock.unlock()
        guard active, let cb else { return }
        cb(id, x, y, state)
    }
}

private let mtGlobalCallback: MTContactCallback = { _, rawTouches, count, _, _ in
    guard TrackpadTouchBridge.shared.isArmed, let rawTouches, count > 0 else { return 0 }
    // Track primary finger (index 0) for clean single-finger sliders, taps, and drawn shapes.
    let t = rawTouches.assumingMemoryBound(to: MTTouch.self)[0]
    TrackpadTouchBridge.shared.deliver(
        id: t.identifier,
        x: t.normalizedVector.position.x,
        y: t.normalizedVector.position.y,
        state: t.state
    )
    return 0
}

// MARK: - TrackpadControlService

/// ZincWolf-style hold-a-key Trackpad Control Pad for Vela.
/// Completely inactive (0% CPU, no event tap, no multitouch callbacks) when `vela-trackpad` is uninstalled.
@MainActor
@Observable
final class TrackpadControlService {
    private(set) var isRunning = false
    private(set) var isArmed = false
    private(set) var accessibilityGranted = AXIsProcessTrusted()
    private(set) var isShowingPermissionGuide = false
    private(set) var permissionJustGranted = false

    // Live HUD state
    private(set) var brightnessLevel: Double = 0.7
    private(set) var volumeLevel: Double = 0.5
    private(set) var isMuted: Bool = false
    private(set) var highlightedTopButton: TrackpadControlLogic.TopButton?
    private(set) var highlightedCorner: String?
    private(set) var activeSlider: String? // "brightness" | "volume"
    private(set) var strokePoints: [CGPoint] = []
    private(set) var liveFingerPoint: CGPoint?
    private(set) var feedbackMessage: String?

    var triggerKey: TrackpadControlLogic.TriggerKey {
        didSet {
            UserDefaults.standard.set(triggerKey.rawValue, forKey: TrackpadControlLogic.triggerKeyDefaultsKey)
            TrackpadTouchBridge.shared.setTriggerKey(triggerKey)
        }
    }

    var hudEnabled: Bool {
        didSet {
            UserDefaults.standard.set(hudEnabled, forKey: TrackpadControlLogic.hudEnabledDefaultsKey)
        }
    }

    @ObservationIgnored var onToggleVelaHub: (() -> Void)?
    @ObservationIgnored var onArmedChanged: ((Bool) -> Void)?
    @ObservationIgnored var onGuideVisibilityChanged: ((Bool) -> Void)?

    @ObservationIgnored private let recognizer = UnistrokeRecognizer()
    @ObservationIgnored private var eventTap: CFMachPort?
    @ObservationIgnored private var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private var mtHandle: UnsafeMutableRawPointer?
    @ObservationIgnored private var mtDevices: [MTDeviceRef] = []
    @ObservationIgnored private var displayServicesHandle: UnsafeMutableRawPointer?
    @ObservationIgnored private var getBrightnessFn: DisplayServicesGetBrightnessFn?
    @ObservationIgnored private var setBrightnessFn: DisplayServicesSetBrightnessFn?

    // Gesture tracking state (MainActor)
    @ObservationIgnored private var activeTouchID: Int32?
    @ObservationIgnored private var lockedMode: TouchMode = .none
    @ObservationIgnored private var rawStroke: [UnistrokeRecognizer.Point] = []
    @ObservationIgnored private var feedbackClearTask: Task<Void, Never>?
    @ObservationIgnored private var lastSliderHapticStep: Int = -1
    @ObservationIgnored private var sliderAnchorY: Double = 0
    @ObservationIgnored private var sliderStartLevel: Double = 0
    @ObservationIgnored private var permissionPollTask: Task<Void, Never>?
    @ObservationIgnored private var desiredEnabled = false

    private enum TouchMode {
        case none
        case brightness
        case volume
        case topButton(TrackpadControlLogic.TopButton)
        case bottomLeft
        case bottomRight
        case draw
    }

    init() {
        let savedKey = UserDefaults.standard.string(forKey: TrackpadControlLogic.triggerKeyDefaultsKey)
            .flatMap(TrackpadControlLogic.TriggerKey.init(rawValue:)) ?? .rightOption
        self.triggerKey = savedKey
        TrackpadTouchBridge.shared.setTriggerKey(savedKey)
        self.hudEnabled = UserDefaults.standard.object(forKey: TrackpadControlLogic.hudEnabledDefaultsKey) as? Bool ?? true
        loadDisplayServices()
        refreshSystemLevels()
    }

    // MARK: - Lifecycle (0% CPU when uninstalled)

    func start() {
        desiredEnabled = true
        accessibilityGranted = AXIsProcessTrusted()
        guard !isRunning else { return }
        guard accessibilityGranted else {
            beginWaitingForAccessibility()
            return
        }
        permissionPollTask?.cancel()
        permissionPollTask = nil
        guard installEventTap() else { return }
        ensureMultitouchLoaded()
        isRunning = true
    }

    func stop() {
        desiredEnabled = false
        permissionPollTask?.cancel()
        permissionPollTask = nil
        dismissPermissionGuide()
        disarm()
        unloadMultitouch()
        removeEventTap()
        isRunning = false
    }

    func refreshAccessibility() {
        let trusted = AXIsProcessTrusted()
        accessibilityGranted = trusted
        if trusted && desiredEnabled && !isRunning {
            start()
        }
    }

    func requestAccessibilityPermission() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let opts = [key: kCFBooleanTrue!] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        refreshAccessibility()
        if !accessibilityGranted {
            permissionJustGranted = false
            isShowingPermissionGuide = true
            onGuideVisibilityChanged?(true)
            openAccessibilitySettings()
            if desiredEnabled {
                beginWaitingForAccessibility()
            }
        }
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func dismissPermissionGuide() {
        guard isShowingPermissionGuide || permissionJustGranted else { return }
        isShowingPermissionGuide = false
        permissionJustGranted = false
        onGuideVisibilityChanged?(false)
    }

    /// Clears a stale older-build TCC Accessibility entry for Vela and re-opens System Settings.
    func resetAndRequestAccessibility() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.local.vela"
        Task.detached {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            proc.arguments = ["reset", "Accessibility", bundleID]
            try? proc.run()
            proc.waitUntilExit()
            await MainActor.run { [weak self] in
                self?.requestAccessibilityPermission()
            }
        }
    }

    /// Watches briefly after Grant is clicked (or while plugin is enabled without trust) so Trackpad Control
    /// activates automatically the moment the user toggles Vela on in System Settings.
    private func beginWaitingForAccessibility() {
        guard permissionPollTask == nil else { return }
        permissionPollTask = Task { @MainActor [weak self] in
            for _ in 0..<80 {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled, let self, self.desiredEnabled, !self.isRunning else { break }
                if AXIsProcessTrusted() {
                    self.accessibilityGranted = true
                    self.permissionPollTask = nil
                    self.start()
                    if self.isShowingPermissionGuide {
                        self.permissionJustGranted = true
                        try? await Task.sleep(for: .seconds(2.5))
                        self.dismissPermissionGuide()
                    }
                    return
                }
            }
            self?.permissionPollTask = nil
        }
    }

    // MARK: - Arm / Disarm

    private func arm() {
        guard !isArmed else { return }
        refreshSystemLevels()
        isArmed = true
        feedbackMessage = nil
        strokePoints = []
        rawStroke = []
        liveFingerPoint = nil
        lockedMode = .none
        activeTouchID = nil
        TrackpadTouchBridge.shared.setArmed(true)
        startMultitouchStream()
        onArmedChanged?(true)
    }

    private func disarm() {
        guard isArmed else { return }
        isArmed = false
        TrackpadTouchBridge.shared.setArmed(false)
        stopMultitouchStream()
        activeTouchID = nil
        lockedMode = .none
        highlightedTopButton = nil
        highlightedCorner = nil
        activeSlider = nil
        liveFingerPoint = nil
        strokePoints = []
        rawStroke = []
        onArmedChanged?(false)
    }

    // MARK: - CGEventTap (freezes cursor only while trigger key is held)

    private func installEventTap() -> Bool {
        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<TrackpadControlService>.fromOpaque(refcon).takeUnretainedValue()
                return service.handleCGEvent(type: type, event: event)
            },
            userInfo: selfPtr
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.eventTap = tap
        self.runLoopSource = source
        return true
    }

    private func removeEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }

    private nonisolated func handleCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            TrackpadTouchBridge.shared.setArmed(false)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let tap = self.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                self.disarm()
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .flagsChanged {
            let shouldArm = matchesTrigger(flags: event.flags, trigger: TrackpadTouchBridge.shared.currentTriggerKey)
            let currentlyArmed = TrackpadTouchBridge.shared.isArmed
            if shouldArm != currentlyArmed {
                TrackpadTouchBridge.shared.setArmed(shouldArm)
                Task { @MainActor [weak self] in
                    if shouldArm { self?.arm() } else { self?.disarm() }
                }
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown, TrackpadTouchBridge.shared.isArmed {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            if keyCode == 53 { // Escape safety disarm
                TrackpadTouchBridge.shared.setArmed(false)
                Task { @MainActor [weak self] in self?.disarm() }
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        // Swallow pointer & scroll events ONLY while trigger key is actively held
        if TrackpadTouchBridge.shared.isArmed {
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    private nonisolated func matchesTrigger(flags: CGEventFlags, trigger: TrackpadControlLogic.TriggerKey) -> Bool {
        let raw = flags.rawValue
        // macOS IOLLEvent device-dependent modifier masks
        let rightAltMask: UInt64 = 0x0000_0040
        let rightCmdMask: UInt64 = 0x0000_0010
        switch trigger {
        case .rightOption:
            return flags.contains(.maskAlternate) && (raw & rightAltMask) != 0
                && !flags.contains(.maskCommand) && !flags.contains(.maskControl)
        case .rightCommand:
            return flags.contains(.maskCommand) && (raw & rightCmdMask) != 0
                && !flags.contains(.maskAlternate) && !flags.contains(.maskControl)
        case .controlOption:
            return flags.contains(.maskControl) && flags.contains(.maskAlternate)
                && !flags.contains(.maskCommand)
        case .fnKey:
            return flags.contains(.maskSecondaryFn)
                && !flags.contains(.maskCommand) && !flags.contains(.maskAlternate) && !flags.contains(.maskControl)
        }
    }

    // MARK: - MultitouchSupport Dynamic Loading (streams ONLY while trigger key is held -> 0% idle wakeups)

    private func ensureMultitouchLoaded() {
        guard mtHandle == nil else { return }
        mtHandle = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY)
    }

    private func startMultitouchStream() {
        ensureMultitouchLoaded()
        guard mtDevices.isEmpty, let handle = mtHandle else { return }
        TrackpadTouchBridge.shared.setHandler { [weak self] id, x, y, state in
            Task { @MainActor [weak self] in
                self?.processTouch(id: id, x: Double(x), y: Double(y), state: state)
            }
        }
        guard let createSym = dlsym(handle, "MTDeviceCreateList"),
              let regSym = dlsym(handle, "MTRegisterContactFrameCallback"),
              let startSym = dlsym(handle, "MTDeviceStart") else {
            return
        }
        let createList = unsafeBitCast(createSym, to: MTDeviceCreateListFn.self)
        let registerCb = unsafeBitCast(regSym, to: MTRegisterCallbackFn.self)
        let startDev = unsafeBitCast(startSym, to: MTDeviceStartFn.self)

        guard let cfArray = createList()?.takeRetainedValue() else { return }
        let count = CFArrayGetCount(cfArray)
        for idx in 0..<count {
            guard let ptr = CFArrayGetValueAtIndex(cfArray, idx) else { continue }
            let dev = UnsafeMutableRawPointer(mutating: ptr)
            registerCb(dev, mtGlobalCallback)
            startDev(dev, 0)
            mtDevices.append(dev)
        }
    }

    private func stopMultitouchStream() {
        TrackpadTouchBridge.shared.setHandler(nil)
        if !mtDevices.isEmpty, let handle = mtHandle,
           let unregSym = dlsym(handle, "MTUnregisterContactFrameCallback"),
           let stopSym = dlsym(handle, "MTDeviceStop") {
            let unreg = unsafeBitCast(unregSym, to: MTUnregisterCallbackFn.self)
            let stopDev = unsafeBitCast(stopSym, to: MTDeviceStopFn.self)
            for dev in mtDevices {
                unreg(dev, mtGlobalCallback)
                stopDev(dev)
            }
        }
        mtDevices = []
    }

    private func unloadMultitouch() {
        stopMultitouchStream()
        if let handle = mtHandle {
            dlclose(handle)
            mtHandle = nil
        }
    }

    // MARK: - Touch State Machine

    private func processTouch(id: Int32, x: Double, y: Double, state: Int32) {
        guard isArmed else { return }
        // Apple MTTouch states: 1..4 = active touch (4 = touching), 5..7 = lifting / gone
        let isLifting = state >= 5 || state == 0

        if activeTouchID == nil && !isLifting {
            activeTouchID = id
            let zone = TrackpadControlLogic.classify(x: x, y: y)
            lastSliderHapticStep = -1
            switch zone {
            case .leftEdge:
                lockedMode = .brightness
                activeSlider = "brightness"
                sliderAnchorY = y
                sliderStartLevel = brightnessLevel
                lastSliderHapticStep = Int((brightnessLevel * 16).rounded())
            case .rightEdge:
                lockedMode = .volume
                activeSlider = "volume"
                sliderAnchorY = y
                sliderStartLevel = volumeLevel
                lastSliderHapticStep = Int((volumeLevel * 16).rounded())
            case .topButton(let btn):
                lockedMode = .topButton(btn)
                highlightedTopButton = btn
                VelaHaptics.tabSwitch()
            case .bottomLeftCorner:
                lockedMode = .bottomLeft
                highlightedCorner = "mute"
                VelaHaptics.tabSwitch()
            case .bottomRightCorner:
                lockedMode = .bottomRight
                highlightedCorner = "hub"
                VelaHaptics.tabSwitch()
            case .centerCanvas:
                lockedMode = .draw
                rawStroke = [UnistrokeRecognizer.Point(x: x, y: y)]
                strokePoints = [CGPoint(x: x, y: y)]
            }
            liveFingerPoint = CGPoint(x: x, y: y)
            return
        }

        guard activeTouchID == id else { return }

        if isLifting {
            finishActiveTouch(x: x, y: y)
            return
        }

        liveFingerPoint = CGPoint(x: x, y: y)
        switch lockedMode {
        case .brightness:
            let level = TrackpadControlLogic.relativeSliderLevel(
                startLevel: sliderStartLevel,
                anchorY: sliderAnchorY,
                currentY: y
            )
            applyBrightness(level)
        case .volume:
            let level = TrackpadControlLogic.relativeSliderLevel(
                startLevel: sliderStartLevel,
                anchorY: sliderAnchorY,
                currentY: y
            )
            applyVolume(level)
        case .draw:
            let pt = UnistrokeRecognizer.Point(x: x, y: y)
            if let last = rawStroke.last, hypot(pt.x - last.x, pt.y - last.y) >= 0.008 {
                rawStroke.append(pt)
                strokePoints.append(CGPoint(x: x, y: y))
            }
        case .topButton, .bottomLeft, .bottomRight, .none:
            break
        }
    }

    private func finishActiveTouch(x: Double, y: Double) {
        let mode = lockedMode
        activeTouchID = nil
        lockedMode = .none
        activeSlider = nil
        highlightedTopButton = nil
        highlightedCorner = nil
        liveFingerPoint = nil

        switch mode {
        case .topButton(let btn):
            switch btn {
            case .previous: execute(.previousTrack)
            case .playPause: execute(.playPause)
            case .next: execute(.nextTrack)
            }
        case .bottomLeft:
            execute(.muteAudio)
        case .bottomRight:
            execute(.toggleVelaHub)
        case .draw:
            if let match = recognizer.recognize(rawStroke),
               let action = TrackpadControlLogic.action(forTemplateId: match.templateId) {
                execute(action, matchedShape: match.name)
            } else if rawStroke.count >= 6 {
                showFeedback("No match")
            }
            rawStroke = []
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(320))
                self?.strokePoints = []
            }
        case .brightness, .volume, .none:
            break
        }
    }

    // MARK: - macOS System Actions

    private func execute(_ action: TrackpadControlLogic.Action, matchedShape: String? = nil) {
        VelaHaptics.expandCollapse()
        let label = matchedShape.map { "\($0) → \(action.title)" } ?? action.title
        showFeedback(label)

        switch action {
        case .playPause:
            postMediaKey(16) // NX_KEYTYPE_PLAY
        case .nextTrack:
            postMediaKey(17) // NX_KEYTYPE_NEXT
        case .previousTrack:
            postMediaKey(18) // NX_KEYTYPE_PREVIOUS
        case .muteAudio:
            toggleSystemMute()
        case .missionControl:
            let url = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        case .toggleVelaHub:
            disarm()
            onToggleVelaHub?()
        case .lockScreen:
            disarm()
            lockScreenImmediately()
        }
    }

    private func showFeedback(_ text: String) {
        feedbackMessage = text
        feedbackClearTask?.cancel()
        feedbackClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { self?.feedbackMessage = nil }
        }
    }

    // MARK: - Brightness (DisplayServices.framework)

    private func loadDisplayServices() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY) else { return }
        displayServicesHandle = h
        if let g = dlsym(h, "DisplayServicesGetBrightness") {
            getBrightnessFn = unsafeBitCast(g, to: DisplayServicesGetBrightnessFn.self)
        }
        if let s = dlsym(h, "DisplayServicesSetBrightness") {
            setBrightnessFn = unsafeBitCast(s, to: DisplayServicesSetBrightnessFn.self)
        }
    }

    private func applyBrightness(_ level: Double) {
        let clamped = Float(min(1, max(0, level)))
        brightnessLevel = Double(clamped)
        _ = setBrightnessFn?(CGMainDisplayID(), clamped)
        let step = Int((Double(clamped) * 16).rounded())
        if step != lastSliderHapticStep {
            lastSliderHapticStep = step
            VelaHaptics.tabSwitch()
        }
    }

    // MARK: - Volume & Mute (CoreAudio)

    private func defaultOutputDevice() -> AudioDeviceID {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
        return deviceID
    }

    private func refreshSystemLevels() {
        var b: Float = Float(brightnessLevel)
        if let getB = getBrightnessFn, getB(CGMainDisplayID(), &b) == 0 {
            brightnessLevel = Double(min(1, max(0, b)))
        }
        let dev = defaultOutputDevice()
        guard dev != kAudioObjectUnknown else { return }
        var vol: Float32 = Float32(volumeLevel)
        var vSize = UInt32(MemoryLayout<Float32>.size)
        var vAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(dev, &vAddr, 0, nil, &vSize, &vol) == noErr {
            volumeLevel = Double(min(1, max(0, vol)))
        }
        var muted: UInt32 = 0
        var mSize = UInt32(MemoryLayout<UInt32>.size)
        var mAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(dev, &mAddr, 0, nil, &mSize, &muted) == noErr {
            isMuted = muted != 0
        }
    }

    private func applyVolume(_ level: Double) {
        let clamped = Float32(min(1, max(0, level)))
        volumeLevel = Double(clamped)
        let dev = defaultOutputDevice()
        guard dev != kAudioObjectUnknown else { return }
        var vol = clamped
        var vAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectSetPropertyData(dev, &vAddr, 0, nil, UInt32(MemoryLayout<Float32>.size), &vol)
        if isMuted && clamped > 0.02 {
            setSystemMute(false)
        }
        let step = Int((Double(clamped) * 16).rounded())
        if step != lastSliderHapticStep {
            lastSliderHapticStep = step
            VelaHaptics.tabSwitch()
        }
    }

    private func toggleSystemMute() {
        setSystemMute(!isMuted)
    }

    private func setSystemMute(_ mute: Bool) {
        let dev = defaultOutputDevice()
        guard dev != kAudioObjectUnknown else { return }
        var val: UInt32 = mute ? 1 : 0
        var mAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectSetPropertyData(dev, &mAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &val) == noErr {
            isMuted = mute
        }
    }

    private func postMediaKey(_ keyType: Int) {
        func send(down: Bool) {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = (keyType << 16) | ((down ? 0xA : 0xB) << 8)
            guard let ev = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            ) else { return }
            ev.cgEvent?.post(tap: .cghidEventTap)
        }
        send(down: true)
        send(down: false)
    }

    private func lockScreenImmediately() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let sym = dlsym(h, "SACLockScreenImmediate") else { return }
        let fn = unsafeBitCast(sym, to: SACLockScreenImmediateFn.self)
        fn()
    }
}
