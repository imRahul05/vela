import CoreGraphics
import Foundation
import IOKit

// MARK: - Models & Settings

public enum EyeCareMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case companion
    case autoSync
    case manual

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .companion: return "Companion"
        case .autoSync: return "Auto-Sync"
        case .manual: return "Manual"
        }
    }

    public var hint: String {
        switch self {
        case .companion: return "Monitor's own sensor handles brightness; Vela handles breaks, warmth & alerts."
        case .autoSync: return "MacBook light sensor smoothly drives external DDC/CI brightness."
        case .manual: return "Direct notch sliders & presets only."
        }
    }
}

public enum EyeCarePreset: String, CaseIterable, Sendable, Identifiable {
    case day, code, read, night

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .day: return "Day"
        case .code: return "Code"
        case .read: return "Read"
        case .night: return "Night"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .day: return "sun.max"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .read: return "book"
        case .night: return "moon"
        }
    }

    public var values: (brightness: Int, contrast: Int, warmth: Int) {
        switch self {
        case .day: return (82, 55, 0)
        case .code: return (58, 50, 18)
        case .read: return (46, 45, 45)
        case .night: return (20, 42, 75)
        }
    }
}

public struct EyeCareSettings: Codable, Equatable, Sendable {
    public static let defaultsKey = "vela.eyecare.settings"

    public var isEnabled: Bool = true
    public var mode: EyeCareMode = .companion
    public var brightness: Int = 60
    public var contrast: Int = 50
    public var warmth: Int = 0
    public var brightnessFloor: Int = 15
    public var brightnessCeiling: Int = 90
    public var sunsetWarmthEnabled: Bool = false
    public var breaksEnabled: Bool = true
    public var breakIntervalMinutes: Int = 20
    public var pauseBreaksInMeetings: Bool = true
    public var glareAlertEnabled: Bool = true
    public var miniIndicatorEnabled: Bool = false
    public var applyWarmthToBuiltIn: Bool = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        mode = try c.decodeIfPresent(EyeCareMode.self, forKey: .mode) ?? .companion
        brightness = try c.decodeIfPresent(Int.self, forKey: .brightness) ?? 60
        contrast = try c.decodeIfPresent(Int.self, forKey: .contrast) ?? 50
        warmth = try c.decodeIfPresent(Int.self, forKey: .warmth) ?? 0
        brightnessFloor = try c.decodeIfPresent(Int.self, forKey: .brightnessFloor) ?? 15
        brightnessCeiling = try c.decodeIfPresent(Int.self, forKey: .brightnessCeiling) ?? 90
        sunsetWarmthEnabled = try c.decodeIfPresent(Bool.self, forKey: .sunsetWarmthEnabled) ?? false
        breaksEnabled = try c.decodeIfPresent(Bool.self, forKey: .breaksEnabled) ?? true
        breakIntervalMinutes = try c.decodeIfPresent(Int.self, forKey: .breakIntervalMinutes) ?? 20
        pauseBreaksInMeetings = try c.decodeIfPresent(Bool.self, forKey: .pauseBreaksInMeetings) ?? true
        glareAlertEnabled = try c.decodeIfPresent(Bool.self, forKey: .glareAlertEnabled) ?? true
        miniIndicatorEnabled = try c.decodeIfPresent(Bool.self, forKey: .miniIndicatorEnabled) ?? false
        applyWarmthToBuiltIn = try c.decodeIfPresent(Bool.self, forKey: .applyWarmthToBuiltIn) ?? false
    }

    public static func load(from defaults: UserDefaults = .standard) -> EyeCareSettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(EyeCareSettings.self, from: data) else {
            return EyeCareSettings()
        }
        return decoded
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

public struct EyeCareSnapshot: Equatable, Sendable {
    public var lux: Double?
    public var luxHistory: [Double] = []
    public var hasExternalDDC: Bool = false
    public var externalDisplayName: String?
    public var usingSolarFallback: Bool = false
    public var isGlareRisk: Bool = false
    public var breakSecondsRemaining: Int = 20 * 60
    public var isResting: Bool = false
    public var restSecondsRemaining: Int = 0
    public var isPausedByIdle: Bool = false

    public init() {}
}

// MARK: - Pure Math (Testable)

public enum EyeCareMath {
    /// Logarithmic perceptual mapping from ambient lux (0...1200+) to hardware brightness %.
    public static func targetBrightness(lux: Double, floor: Int, ceiling: Int) -> Int {
        let lo = max(0, min(100, floor))
        let hi = max(lo, min(100, ceiling))
        let clampedLux = max(0, min(1200, lux))
        let norm = log1p(clampedLux) / log1p(1200.0)
        return Int((Double(lo) + norm * Double(hi - lo)).rounded())
    }

    /// Smooth solar brightness fallback for clamshell mode (lid closed) based on local hour (0...23).
    public static func solarBrightness(hour: Int, floor: Int, ceiling: Int) -> Int {
        let lo = max(0, min(100, floor))
        let hi = max(lo, min(100, ceiling))
        let h = max(0, min(23, hour))
        let factor: Double
        switch h {
        case 0...5, 22...23: factor = 0.15
        case 6...8: factor = 0.45
        case 9...16: factor = 0.85
        case 17...19: factor = 0.55
        default: factor = 0.30
        }
        return Int((Double(lo) + factor * Double(hi - lo)).rounded())
    }

    /// Maps warmth slider (0...100) to approximate Kelvin (6500K neutral -> 3200K warm).
    public static func warmthKelvin(_ warmth: Int) -> Int {
        let w = max(0, min(100, warmth))
        return Int((6500.0 - (Double(w) / 100.0) * 3300.0).rounded())
    }

    /// RGB gamma multipliers for hardware 1D LUT (0% GPU cost via CGSetDisplayTransferByTable).
    public static func gammaMultipliers(warmth: Int) -> (r: Float, g: Float, b: Float) {
        let t = Float(max(0, min(100, warmth))) / 100.0
        return (1.0, 1.0 - t * 0.22, 1.0 - t * 0.52)
    }

    /// Detects high-glare contrast: very dim room with bright screen.
    public static func isGlareRisk(lux: Double?, brightness: Int) -> Bool {
        guard let lux else { return false }
        return lux < 40.0 && brightness > 60
    }
}

// MARK: - Apple Silicon Native DDC/CI (IOAVService I2C, Zero External CLI)

final class DDCController: @unchecked Sendable {
    private typealias CreateWithServiceFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias WriteI2CFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    private let queue = DispatchQueue(label: "vela.eyecare.ddc", qos: .utility)
    private let createWithService: CreateWithServiceFn?
    private let writeI2C: WriteI2CFn?

    init() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else {
            createWithService = nil
            writeI2C = nil
            return
        }
        createWithService = dlsym(handle, "IOAVServiceCreateWithService").map { unsafeBitCast($0, to: CreateWithServiceFn.self) }
        writeI2C = dlsym(handle, "IOAVServiceWriteI2C").map { unsafeBitCast($0, to: WriteI2CFn.self) }
    }

    /// Returns true if at least one external Apple Silicon DCPAVServiceProxy is present.
    func probeExternalDDC() -> Bool {
        guard createWithService != nil, writeI2C != nil else { return false }
        return !copyExternalServices().isEmpty
    }

    /// Writes a VESA MCCS VCP code (e.g. 0x10 Brightness, 0x12 Contrast) to all external DDC displays.
    func setVCP(code: UInt8, value: Int) {
        guard let writeI2C else { return }
        let clamped = UInt16(max(0, min(100, value)))
        queue.async { [weak self] in
            guard let self else { return }
            let services = self.copyExternalServices()
            guard !services.isEmpty else { return }
            let hi = UInt8((clamped >> 8) & 0xFF)
            let lo = UInt8(clamped & 0xFF)
            var packet: [UInt8] = [0x84, 0x03, code, hi, lo, 0]
            packet[5] = 0x6E ^ 0x51 ^ packet[0] ^ packet[1] ^ packet[2] ^ packet[3] ^ packet[4]
            for svc in services {
                // DDC/CI over I2C: chipAddress 0x37, dataAddress 0x51; send twice for BenQ/LG reliability
                for _ in 0..<2 {
                    _ = packet.withUnsafeMutableBytes { buf in
                        guard let base = buf.baseAddress else { return kIOReturnBadArgument }
                        return writeI2C(svc, 0x37, 0x51, base, UInt32(buf.count))
                    }
                    usleep(10_000)
                }
            }
        }
    }

    private func copyExternalServices() -> [CFTypeRef] {
        guard let createWithService else { return [] }
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iter) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iter) }
        var out: [CFTypeRef] = []
        var entry = IOIteratorNext(iter)
        while entry != 0 {
            defer {
                IOObjectRelease(entry)
                entry = IOIteratorNext(iter)
            }
            // Skip built-in panel ("Embedded"); only target external monitors ("External").
            if let loc = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
               loc.caseInsensitiveCompare("External") != .orderedSame {
                continue
            }
            if let av = createWithService(kCFAllocatorDefault, entry)?.takeRetainedValue() {
                out.append(av)
            }
        }
        return out
    }
}

// MARK: - Hardware Display Warmth (0% GPU via Display Gamma LUT)

enum DisplayWarmthController {
    static func apply(warmth: Int, includeBuiltIn: Bool) {
        guard warmth > 0 else {
            restore()
            return
        }
        let m = EyeCareMath.gammaMultipliers(warmth: warmth)
        var displays = [CGDirectDisplayID](repeating: 0, count: 8)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(displays.count), &displays, &count) == .success else { return }
        let active = Array(displays.prefix(Int(count)))
        let hasExternal = active.contains { CGDisplayIsBuiltin($0) == 0 }
        let samples = 256
        var r = [CGGammaValue](repeating: 0, count: samples)
        var g = [CGGammaValue](repeating: 0, count: samples)
        var b = [CGGammaValue](repeating: 0, count: samples)
        var linear = [CGGammaValue](repeating: 0, count: samples)
        for i in 0..<samples {
            let v = CGGammaValue(i) / CGGammaValue(samples - 1)
            linear[i] = v
            r[i] = v * m.r
            g[i] = v * m.g
            b[i] = v * m.b
        }
        for id in active {
            let isBuiltIn = CGDisplayIsBuiltin(id) != 0
            if isBuiltIn && hasExternal && !includeBuiltIn {
                // Keep MacBook screen neutral when external monitor is connected and MacBook warmth is off.
                CGSetDisplayTransferByTable(id, UInt32(samples), linear, linear, linear)
            } else {
                CGSetDisplayTransferByTable(id, UInt32(samples), r, g, b)
            }
        }
    }

    static func restore() {
        CGDisplayRestoreColorSyncSettings()
    }
}

// MARK: - EyeCareService (Single Coalesced Timer, 0% CPU When Off)

@MainActor
public final class EyeCareService {
    private let ddc = DDCController()
    private var alsReader: AmbientLightReader?
    private var timer: Timer?
    private var smoothedLux: Double?
    private var lastAppliedBrightness: Int?
    private var lastGlareAlertAt: Date = .distantPast
    private var lastBreakAlertAt: Date = .distantPast
    private var tickSecondsAccumulator: Int = 0
    private var wasWarmthActive: Bool = false

    public private(set) var snapshot = EyeCareSnapshot()
    public var onSnapshot: ((EyeCareSnapshot) -> Void)?
    public var onAlert: ((_ id: String, _ title: String, _ message: String) -> Void)?

    public init() {}

    public func refreshDisplays() {
        snapshot.hasExternalDDC = ddc.probeExternalDDC()
        var displays = [CGDirectDisplayID](repeating: 0, count: 8)
        var count: UInt32 = 0
        if CGGetActiveDisplayList(UInt32(displays.count), &displays, &count) == .success {
            let hasExternal = (0..<Int(count)).contains { CGDisplayIsBuiltin(displays[$0]) == 0 }
            snapshot.externalDisplayName = hasExternal ? "External Display" : nil
        }
        onSnapshot?(snapshot)
    }

    public func configure(
        installed: Bool,
        settings: EyeCareSettings,
        isDisplayAsleep: Bool,
        isRecordingMeeting: Bool,
        idleSecondsProvider: @escaping @MainActor () -> TimeInterval
    ) {
        guard installed && settings.isEnabled else {
            stop(restoreGamma: true)
            return
        }

        if alsReader == nil {
            alsReader = AmbientLightReader()
        }
        snapshot.hasExternalDDC = ddc.probeExternalDDC()
        applyWarmthIfNeeded(settings: settings)

        guard !isDisplayAsleep else {
            timer?.invalidate()
            timer = nil
            return
        }

        if timer == nil {
            let interval: TimeInterval = 5.0
            let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.tick(
                        seconds: Int(interval),
                        settings: settings,
                        isRecordingMeeting: isRecordingMeeting,
                        idleSeconds: idleSecondsProvider()
                    )
                }
            }
            t.tolerance = 2.0
            timer = t
            // Immediate initial sample so the UI has live lux right away.
            tick(seconds: 0, settings: settings, isRecordingMeeting: isRecordingMeeting, idleSeconds: idleSecondsProvider())
        }
    }

    public func updateSettings(
        _ settings: EyeCareSettings,
        installed: Bool,
        isDisplayAsleep: Bool,
        isRecordingMeeting: Bool,
        idleSecondsProvider: @escaping @MainActor () -> TimeInterval
    ) {
        // Restart timer closure with updated settings only when active.
        timer?.invalidate()
        timer = nil
        if !settings.breaksEnabled {
            snapshot.isResting = false
            snapshot.restSecondsRemaining = 0
        }
        configure(
            installed: installed,
            settings: settings,
            isDisplayAsleep: isDisplayAsleep,
            isRecordingMeeting: isRecordingMeeting,
            idleSecondsProvider: idleSecondsProvider
        )
    }

    public func setManualBrightness(_ value: Int) {
        let v = max(0, min(100, value))
        lastAppliedBrightness = v
        if snapshot.hasExternalDDC {
            ddc.setVCP(code: 0x10, value: v)
        }
    }

    public func setManualContrast(_ value: Int) {
        let v = max(0, min(100, value))
        if snapshot.hasExternalDDC {
            ddc.setVCP(code: 0x12, value: v)
        }
    }

    public func applyWarmth(_ warmth: Int, includeBuiltIn: Bool = false) {
        if warmth > 0 {
            wasWarmthActive = true
            DisplayWarmthController.apply(warmth: warmth, includeBuiltIn: includeBuiltIn)
        } else if wasWarmthActive {
            wasWarmthActive = false
            DisplayWarmthController.restore()
        }
    }

    public func startBreakNow(intervalMinutes: Int) {
        snapshot.isResting = true
        snapshot.restSecondsRemaining = 20
        snapshot.breakSecondsRemaining = max(1, intervalMinutes) * 60
        onSnapshot?(snapshot)
    }

    public func snoozeBreak(minutes: Int = 5) {
        snapshot.isResting = false
        snapshot.restSecondsRemaining = 0
        snapshot.breakSecondsRemaining = max(60, snapshot.breakSecondsRemaining + minutes * 60)
        onSnapshot?(snapshot)
    }

    public func resetBreak(intervalMinutes: Int) {
        snapshot.isResting = false
        snapshot.restSecondsRemaining = 0
        snapshot.breakSecondsRemaining = max(1, intervalMinutes) * 60
        onSnapshot?(snapshot)
    }

    public func stop(restoreGamma: Bool) {
        timer?.invalidate()
        timer = nil
        alsReader = nil
        smoothedLux = nil
        lastAppliedBrightness = nil
        if restoreGamma && wasWarmthActive {
            wasWarmthActive = false
            DisplayWarmthController.restore()
        }
    }

    private func applyWarmthIfNeeded(settings: EyeCareSettings) {
        var effectiveWarmth = settings.warmth
        if settings.sunsetWarmthEnabled {
            let hour = Calendar.current.component(.hour, from: Date())
            if hour >= 20 || hour < 6 {
                effectiveWarmth = max(effectiveWarmth, 45)
            }
        }
        applyWarmth(effectiveWarmth, includeBuiltIn: settings.applyWarmthToBuiltIn)
    }

    private func tick(seconds: Int, settings: EyeCareSettings, isRecordingMeeting: Bool, idleSeconds: TimeInterval) {
        // 1. Read MacBook ALS (nil if lid closed or Mac desktop)
        let rawLux = alsReader?.readLux()
        if let rawLux {
            let prev = smoothedLux ?? rawLux
            let next = prev * 0.65 + rawLux * 0.35
            smoothedLux = next
            snapshot.lux = next
            snapshot.usingSolarFallback = false
            snapshot.luxHistory.append(next)
            if snapshot.luxHistory.count > 40 {
                snapshot.luxHistory.removeFirst(snapshot.luxHistory.count - 40)
            }
        } else {
            snapshot.lux = nil
            snapshot.usingSolarFallback = true
        }

        // 2. Auto-sync external DDC/CI brightness (with 3% hysteresis so I2C stays quiet)
        if settings.mode == .autoSync && snapshot.hasExternalDDC {
            let target: Int
            if let lux = snapshot.lux {
                target = EyeCareMath.targetBrightness(lux: lux, floor: settings.brightnessFloor, ceiling: settings.brightnessCeiling)
            } else {
                let hour = Calendar.current.component(.hour, from: Date())
                target = EyeCareMath.solarBrightness(hour: hour, floor: settings.brightnessFloor, ceiling: settings.brightnessCeiling)
            }
            if lastAppliedBrightness == nil || abs((lastAppliedBrightness ?? 0) - target) >= 3 {
                lastAppliedBrightness = target
                ddc.setVCP(code: 0x10, value: target)
            }
        }

        // 3. Dark-room glare risk detection (rate-limited to 20 min)
        let effectiveBri = lastAppliedBrightness ?? settings.brightness
        snapshot.isGlareRisk = EyeCareMath.isGlareRisk(lux: snapshot.lux, brightness: effectiveBri)
        if settings.glareAlertEnabled && snapshot.isGlareRisk && Date().timeIntervalSince(lastGlareAlertAt) > 1200 {
            lastGlareAlertAt = Date()
            let lx = Int((snapshot.lux ?? 0).rounded())
            onAlert?("glare", "Room is dark (\(lx) lux)", "Your screen is bright (\(effectiveBri)%). Open Eye Care to dim or warm it.")
        }

        // 4. 20-20-20 active screen break timer (pauses automatically when idle or in a meeting)
        if settings.breaksEnabled && seconds > 0 {
            let idlePaused = idleSeconds >= 45 || (settings.pauseBreaksInMeetings && isRecordingMeeting)
            snapshot.isPausedByIdle = idlePaused
            if snapshot.isResting {
                snapshot.restSecondsRemaining = max(0, snapshot.restSecondsRemaining - seconds)
                if snapshot.restSecondsRemaining == 0 {
                    snapshot.isResting = false
                    snapshot.breakSecondsRemaining = max(1, settings.breakIntervalMinutes) * 60
                }
            } else if !idlePaused {
                snapshot.breakSecondsRemaining = max(0, snapshot.breakSecondsRemaining - seconds)
                if snapshot.breakSecondsRemaining == 0 && Date().timeIntervalSince(lastBreakAlertAt) > 60 {
                    lastBreakAlertAt = Date()
                    snapshot.isResting = true
                    snapshot.restSecondsRemaining = 20
                    snapshot.breakSecondsRemaining = max(1, settings.breakIntervalMinutes) * 60
                    onAlert?("break", "20-20-20 Eye Break", "Look 20 feet away for 20 seconds to relax your eyes.")
                }
            }
        } else {
            snapshot.isPausedByIdle = false
        }

        // 5. Sunset warmth check once per minute
        tickSecondsAccumulator += seconds
        if tickSecondsAccumulator >= 60 {
            tickSecondsAccumulator = 0
            applyWarmthIfNeeded(settings: settings)
        }

        onSnapshot?(snapshot)
    }
}
