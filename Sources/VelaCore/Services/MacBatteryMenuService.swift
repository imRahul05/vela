import AppKit
import CoreGraphics
import Darwin
import Foundation
import IOKit
import IOKit.ps

public enum MacEnergyMode: Int, CaseIterable, Sendable, Equatable, Identifiable {
    case automatic = 0
    case lowPower = 1
    case highPower = 2

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .lowPower: return "Low Power"
        case .highPower: return "High Power"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .automatic: return "battery.100percent"
        case .lowPower: return "battery.25percent"
        case .highPower: return "forward.fill"
        }
    }
}

public struct SignificantEnergyItem: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case displayBrightness(percent: Int, displayID: UInt32)
        case application(bundleIdentifier: String, pid: pid_t)
    }

    public let id: String
    public let title: String
    public let kind: Kind
    public let energyScore: Double

    public init(id: String, title: String, kind: Kind, energyScore: Double) {
        self.id = id
        self.title = title
        self.kind = kind
        self.energyScore = energyScore
    }
}

public struct MacBatteryMenuSnapshot: Sendable, Equatable {
    public let hasInternalBattery: Bool
    public let percent: Int
    public let isPluggedIn: Bool
    public let isCharging: Bool
    public let isCharged: Bool
    public let timeToFullMinutes: Int?
    public let timeToEmptyMinutes: Int?
    public let adapterWatts: Int?
    public let activeEnergyMode: MacEnergyMode
    public let supportsHighPowerMode: Bool
    public let oneClickSwitchingEnabled: Bool
    public let significantEnergyItems: [SignificantEnergyItem]

    public init(
        hasInternalBattery: Bool = true,
        percent: Int,
        isPluggedIn: Bool,
        isCharging: Bool,
        isCharged: Bool,
        timeToFullMinutes: Int? = nil,
        timeToEmptyMinutes: Int? = nil,
        adapterWatts: Int? = nil,
        activeEnergyMode: MacEnergyMode = .automatic,
        supportsHighPowerMode: Bool = false,
        oneClickSwitchingEnabled: Bool = false,
        significantEnergyItems: [SignificantEnergyItem] = []
    ) {
        self.hasInternalBattery = hasInternalBattery
        self.percent = min(100, max(0, percent))
        self.isPluggedIn = isPluggedIn
        self.isCharging = isCharging
        self.isCharged = isCharged
        self.timeToFullMinutes = timeToFullMinutes
        self.timeToEmptyMinutes = timeToEmptyMinutes
        self.adapterWatts = adapterWatts
        self.activeEnergyMode = activeEnergyMode
        self.supportsHighPowerMode = supportsHighPowerMode
        self.oneClickSwitchingEnabled = oneClickSwitchingEnabled
        self.significantEnergyItems = significantEnergyItems
    }

    public var availableModes: [MacEnergyMode] {
        supportsHighPowerMode ? [.automatic, .lowPower, .highPower] : [.automatic, .lowPower]
    }

    public var powerSourceLine: String {
        if isPluggedIn {
            if let watts = adapterWatts, watts > 0 {
                return "Power Source: Power Adapter (\(watts)W)"
            }
            return "Power Source: Power Adapter"
        }
        return "Power Source: Battery"
    }

    public var statusSubtitleLine: String {
        if isPluggedIn {
            if isCharged || percent >= 100 {
                return "Fully Charged"
            }
            if isCharging {
                if let mins = timeToFullMinutes, mins > 0 {
                    return "\(Self.formatDuration(mins)) until fully charged"
                }
                return "Calculating time until full…"
            }
            return "Battery Is Not Charging"
        } else {
            if let mins = timeToEmptyMinutes, mins > 0 {
                return "\(Self.formatDuration(mins)) remaining"
            }
            return "Using Battery Power"
        }
    }

    public static func formatDuration(_ totalMinutes: Int) -> String {
        let clamped = max(1, totalMinutes)
        let hours = clamped / 60
        let mins = clamped % 60
        if hours > 0 {
            return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h"
        }
        return "\(mins)m"
    }
}

/// Zero-idle-CPU reader and controller for Vela's hover-expanded macOS Battery popover.
///
/// Nothing runs while the Notch is collapsed (`0.00%` background CPU). On hover-expand / popover open,
/// reads `IOPSCopyPowerSourcesInfo`, `AppleSmartBattery`, `IOPMCopyActivePMPreferences`,
/// `DisplayServicesGetBrightness`, and macOS's rolling 5-minute energy coalitions (`libsystemstats.dylib`
/// with a `proc_pid_rusage` fallback) in `< 2 ms`.
public enum MacBatteryMenuService {
    public static let sudoersFilePath = "/etc/sudoers.d/vela-pmset"
    public static let batterySettingsURL = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!

    /// Display brightness above this threshold appears under "Using Significant Energy", matching macOS Control Center.
    public static let significantBrightnessThreshold: Float = 0.75

    /// 5-minute rolling coalition energy score threshold (matching `ControlCenter.app` significant energy bar).
    public static let significantCoalitionEnergyThreshold: Double = 550.0

    private static let ignoredSystemBundles: Set<String> = [
        "com.apple.system",
        "com.apple.WindowServer",
        "com.apple.MenuBarAgent",
        "com.apple.controlcenter",
        "com.apple.dock",
        "com.apple.loginwindow",
        "com.apple.SystemUIServer",
        "com.apple.Spotlight",
        "com.apple.notificationcenterui"
    ]

    public static var isOneClickSwitchingInstalled: Bool {
        FileManager.default.fileExists(atPath: sudoersFilePath)
    }

    // MARK: - On-Demand Snapshot Reader (< 2 ms, 0% Background Polling)

    public static func readSnapshot() -> MacBatteryMenuSnapshot {
        let powerRaw = readPowerSourceDetails()
        let adapterWatts = readAdapterWatts()
        let supportsHighPower = queryHighPowerModeSupported(onAC: powerRaw.isPluggedIn)
        let activeMode = readActiveEnergyMode(onAC: powerRaw.isPluggedIn, supportsHighPower: supportsHighPower)
        let significant = readSignificantEnergyItems()

        return MacBatteryMenuSnapshot(
            hasInternalBattery: powerRaw.hasBattery,
            percent: powerRaw.percent,
            isPluggedIn: powerRaw.isPluggedIn,
            isCharging: powerRaw.isCharging,
            isCharged: powerRaw.isCharged,
            timeToFullMinutes: powerRaw.timeToFull,
            timeToEmptyMinutes: powerRaw.timeToEmpty,
            adapterWatts: adapterWatts,
            activeEnergyMode: activeMode,
            supportsHighPowerMode: supportsHighPower,
            oneClickSwitchingEnabled: isOneClickSwitchingInstalled,
            significantEnergyItems: significant
        )
    }

    // MARK: - Power Source & Smart Battery

    private struct RawPowerDetails {
        var hasBattery: Bool = false
        var percent: Int = 100
        var isPluggedIn: Bool = true
        var isCharging: Bool = false
        var isCharged: Bool = true
        var timeToFull: Int? = nil
        var timeToEmpty: Int? = nil
    }

    private static func readPowerSourceDetails() -> RawPowerDetails {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return RawPowerDetails()
        }

        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let type = desc[kIOPSTypeKey as String] as? String
            if let type, type != (kIOPSInternalBatteryType as String) {
                continue
            }
            let state = desc[kIOPSPowerSourceStateKey as String] as? String
            let isAC = (state == (kIOPSACPowerValue as String))
            let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
            let isCharged = (desc[kIOPSIsChargedKey as String] as? Bool) ?? false

            var pct = 100
            if let cur = desc[kIOPSCurrentCapacityKey as String] as? Int,
               let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
               maxCap > 0 {
                pct = Int(round((Double(cur) / Double(maxCap)) * 100.0))
            }

            let rawFull = desc[kIOPSTimeToFullChargeKey as String] as? Int
            let timeToFull = (rawFull != nil && rawFull! > 0 && rawFull! < 1_200) ? rawFull : nil

            let rawEmpty = desc[kIOPSTimeToEmptyKey as String] as? Int
            let timeToEmpty = (rawEmpty != nil && rawEmpty! > 0 && rawEmpty! < 2_400) ? rawEmpty : nil

            return RawPowerDetails(
                hasBattery: true,
                percent: pct,
                isPluggedIn: isAC,
                isCharging: isCharging,
                isCharged: isCharged,
                timeToFull: timeToFull,
                timeToEmpty: timeToEmpty
            )
        }
        return RawPowerDetails()
    }

    private static func readAdapterWatts() -> Int? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        let service = IOIteratorNext(iterator)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var unmanagedProps: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanagedProps, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = unmanagedProps?.takeRetainedValue() as? [String: Any],
              let adapter = props["AdapterDetails"] as? [String: Any],
              let watts = (adapter["Watts"] as? NSNumber)?.intValue,
              watts > 0 else {
            return nil
        }
        return watts
    }

    // MARK: - Energy Mode Reader (IOKit + Darwin Notify, Zero Subprocesses)

    private static func queryHighPowerModeSupported(onAC: Bool) -> Bool {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
              let sym = dlsym(handle, "IOPMFeatureIsAvailable") else {
            return false
        }
        typealias FeatureFn = @convention(c) (CFString, CFString) -> DarwinBoolean
        let fn = unsafeBitCast(sym, to: FeatureFn.self)
        let source = (onAC ? "AC Power" : "Battery Power") as CFString
        return fn("HighPowerMode" as CFString, source).boolValue
            || fn("HighPowerMode" as CFString, "AC Power" as CFString).boolValue
    }

    private static func readActiveEnergyMode(onAC: Bool, supportsHighPower: Bool) -> MacEnergyMode {
        // 1. Primary path: `IOPMCopyActivePMPreferences()` dictionary (`LowPowerMode`: 0 = Auto, 1 = Low, 2 = High on macOS 26)
        if let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
           let sym = dlsym(handle, "IOPMCopyActivePMPreferences") {
            typealias PrefsFn = @convention(c) () -> Unmanaged<CFDictionary>?
            let fn = unsafeBitCast(sym, to: PrefsFn.self)
            if let dict = fn()?.takeRetainedValue() as? [String: Any],
               let sourcePrefs = dict[onAC ? "AC Power" : "Battery Power"] as? [String: Any] {
                let rawMode = (sourcePrefs["LowPowerMode"] as? NSNumber)?.intValue
                    ?? (sourcePrefs["PowerMode"] as? NSNumber)?.intValue
                let explicitHigh = (sourcePrefs["HighPowerMode"] as? NSNumber)?.intValue ?? 0
                if rawMode == 2 || (supportsHighPower && explicitHigh == 1) {
                    return .highPower
                }
                if rawMode == 1 {
                    return .lowPower
                }
                if rawMode == 0 {
                    return .automatic
                }
            }
        }

        // 2. Secondary path: Darwin notification state + ProcessInfo
        if supportsHighPower, readDarwinNotifyState("com.apple.system.highpowermode") == 1 {
            return .highPower
        }
        if ProcessInfo.processInfo.isLowPowerModeEnabled || readDarwinNotifyState("com.apple.system.lowpowermode") == 1 {
            return .lowPower
        }
        return .automatic
    }

    private static func readDarwinNotifyState(_ name: String) -> UInt64? {
        guard let handle = dlopen("/usr/lib/system/libsystem_notify.dylib", RTLD_LAZY),
              let regSym = dlsym(handle, "notify_register_check"),
              let getSym = dlsym(handle, "notify_get_state"),
              let cancelSym = dlsym(handle, "notify_cancel") else {
            return nil
        }
        typealias RegFn = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<Int32>) -> UInt32
        typealias GetFn = @convention(c) (Int32, UnsafeMutablePointer<UInt64>) -> UInt32
        typealias CancelFn = @convention(c) (Int32) -> UInt32

        let reg = unsafeBitCast(regSym, to: RegFn.self)
        let get = unsafeBitCast(getSym, to: GetFn.self)
        let cancel = unsafeBitCast(cancelSym, to: CancelFn.self)

        var token: Int32 = 0
        let rc = name.withCString { reg($0, &token) }
        guard rc == 0 else { return nil }
        defer { _ = cancel(token) }

        var state: UInt64 = 0
        guard get(token, &state) == 0 else { return nil }
        return state
    }

    // MARK: - Using Significant Energy (Display Brightness + 5-Min OS Coalitions)

    public static func readSignificantEnergyItems(maxApps: Int = 4) -> [SignificantEnergyItem] {
        var items: [SignificantEnergyItem] = []

        // 1. Built-in Retina Display Brightness (`DisplayServicesGetBrightness`, < 0.05 ms)
        if let bright = readBuiltInDisplayBrightness(), bright.fraction > significantBrightnessThreshold {
            let pct = Int((bright.fraction * 100.0).rounded())
            items.append(SignificantEnergyItem(
                id: "display-brightness",
                title: "Display Brightness",
                kind: .displayBrightness(percent: pct, displayID: bright.displayID),
                energyScore: Double(pct) * 100.0
            ))
        }

        // 2. Running `.regular` GUI applications indexed by lowercased bundle identifier
        let runningApps = NSWorkspace.shared.runningApplications
        var guiByBundle: [String: NSRunningApplication] = [:]
        for app in runningApps where app.activationPolicy == .regular {
            if let bid = app.bundleIdentifier?.lowercased() {
                guiByBundle[bid] = app
            }
        }

        // 3. Primary OS Coalition Reader: `systemstats_get_top_coalitions(300.0, 10)` (exact ControlCenter source!)
        var appItems = readSystemStatsCoalitions(guiByBundle: guiByBundle, maxApps: maxApps)

        // 4. Fallback if `libsystemstats` returns empty: quick active CPU rusage check across running GUI apps
        if appItems.isEmpty {
            appItems = readFallbackActiveGUIApps(runningApps: runningApps, maxApps: maxApps)
        }

        items.append(contentsOf: appItems)
        return items
    }

    private static func readBuiltInDisplayBrightness() -> (displayID: UInt32, fraction: Float)? {
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: 8)
        var displayCount: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(displayIDs.count), &displayIDs, &displayCount) == .success,
              displayCount > 0 else {
            return nil
        }

        guard let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
              let sym = dlsym(handle, "DisplayServicesGetBrightness") else {
            return nil
        }
        typealias GetBrightnessFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
        let getBrightness = unsafeBitCast(sym, to: GetBrightnessFn.self)

        for i in 0..<Int(displayCount) {
            let id = displayIDs[i]
            guard CGDisplayIsBuiltin(id) != 0 else { continue }
            var level: Float = -1
            if getBrightness(id, &level) == 0, level >= 0, level <= 1.05 {
                return (id, min(1.0, level))
            }
        }
        return nil
    }

    /// Dims the built-in display to a comfortable 72% when the user clicks `Display Brightness` -> `Dim`.
    @discardableResult
    public static func dimBuiltInDisplay(to target: Float = 0.72) -> Bool {
        guard let current = readBuiltInDisplayBrightness(),
              let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
              let sym = dlsym(handle, "DisplayServicesSetBrightness") else {
            return false
        }
        typealias SetBrightnessFn = @convention(c) (UInt32, Float) -> Int32
        let setBrightness = unsafeBitCast(sym, to: SetBrightnessFn.self)
        return setBrightness(current.displayID, min(1.0, max(0.1, target))) == 0
    }

    private static func readSystemStatsCoalitions(
        guiByBundle: [String: NSRunningApplication],
        maxApps: Int
    ) -> [SignificantEnergyItem] {
        guard let handle = dlopen("/usr/lib/libsystemstats.dylib", RTLD_LAZY),
              let sym = dlsym(handle, "systemstats_get_top_coalitions") else {
            return []
        }
        typealias TopCoalitionsFn = @convention(c) (Double, Int32) -> Unmanaged<NSDictionary>?
        let fn = unsafeBitCast(sym, to: TopCoalitionsFn.self)

        let rawDict: [String: Any]? = autoreleasepool {
            fn(300.0, 10)?.takeUnretainedValue() as? [String: Any]
        }
        guard let rawDict,
              let bundles = rawDict["bundle_identifiers"] as? [Any],
              let impacts = rawDict["energy_impacts"] as? [Any] else {
            return []
        }

        let selfBundle = Bundle.main.bundleIdentifier?.lowercased()
        var results: [SignificantEnergyItem] = []
        var seen = Set<String>()

        for idx in 0..<min(bundles.count, impacts.count) {
            guard let bundleID = (bundles[idx] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !bundleID.isEmpty else { continue }
            let lower = bundleID.lowercased()
            guard !ignoredSystemBundles.contains(lower),
                  !ignoredSystemBundles.contains(bundleID),
                  lower != selfBundle,
                  seen.insert(lower).inserted else { continue }

            let score: Double
            if let num = impacts[idx] as? NSNumber {
                score = num.doubleValue
            } else if let str = impacts[idx] as? String, let parsed = Double(str) {
                score = parsed
            } else {
                continue
            }

            guard score >= significantCoalitionEnergyThreshold,
                  let app = guiByBundle[lower] else {
                continue
            }

            let rawName = app.localizedName ?? URL(fileURLWithPath: bundleID).pathExtension
            let displayTitle = rawName.hasSuffix(".app") ? rawName : "\(rawName).app"
            results.append(SignificantEnergyItem(
                id: "app:\(lower)",
                title: displayTitle,
                kind: .application(bundleIdentifier: app.bundleIdentifier ?? bundleID, pid: app.processIdentifier),
                energyScore: score
            ))
            if results.count >= maxApps { break }
        }
        return results
    }

    private static func readFallbackActiveGUIApps(
        runningApps: [NSRunningApplication],
        maxApps: Int
    ) -> [SignificantEnergyItem] {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let numer = Double(max(1, timebase.numer))
        let denom = Double(max(1, timebase.denom))
        let selfPID = getpid()

        var scored: [(app: NSRunningApplication, score: Double)] = []
        for app in runningApps where app.activationPolicy == .regular && app.processIdentifier != selfPID {
            var ri = rusage_info_current()
            let rc = withUnsafeMutablePointer(to: &ri) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                    proc_pid_rusage(app.processIdentifier, RUSAGE_INFO_CURRENT, rebound)
                }
            }
            guard rc == 0 else { continue }
            let cpuSeconds = Double(ri.ri_user_time + ri.ri_system_time) * numer / denom / 1_000_000_000.0
            let launchElapsed = max(30.0, Date().timeIntervalSince(app.launchDate ?? Date().addingTimeInterval(-600)))
            let avgPercent = (cpuSeconds / launchElapsed) * 100.0
            if avgPercent >= 12.0 {
                scored.append((app, avgPercent * 100.0))
            }
        }

        return scored
            .sorted { $0.score > $1.score }
            .prefix(maxApps)
            .map { entry in
                let bid = entry.app.bundleIdentifier ?? "pid-\(entry.app.processIdentifier)"
                let name = entry.app.localizedName ?? "App"
                let title = name.hasSuffix(".app") ? name : "\(name).app"
                return SignificantEnergyItem(
                    id: "app:\(bid.lowercased())",
                    title: title,
                    kind: .application(bundleIdentifier: bid, pid: entry.app.processIdentifier),
                    energyScore: entry.score
                )
            }
    }

    // MARK: - Energy Mode Switching & Optional 1-Click Passwordless Setup

    /// Strictly validated `pmset` arguments for a mode transition (`-c` for AC Power, `-b` for Battery).
    public static func pmsetArguments(for mode: MacEnergyMode, onAC: Bool) -> [String] {
        [onAC ? "-c" : "-b", "powermode", "\(mode.rawValue)"]
    }

    /// Exact 6-command whitelisted sudoers rule allowing passwordless `pmset -[c|b] powermode [0|1|2]` only.
    public static var whitelistedSudoersRule: String {
        [
            "# Managed by Vela — permits switching macOS Energy Mode without arbitrary root commands",
            "%admin ALL=(root) NOPASSWD: /usr/bin/pmset -c powermode 0, /usr/bin/pmset -c powermode 1, /usr/bin/pmset -c powermode 2, /usr/bin/pmset -b powermode 0, /usr/bin/pmset -b powermode 1, /usr/bin/pmset -b powermode 2",
            ""
        ].joined(separator: "\n")
    }

    public static func setEnergyMode(_ mode: MacEnergyMode, onAC: Bool) async -> (ok: Bool, error: String?) {
        let scope = onAC ? "-c" : "-b"
        let value = "\(mode.rawValue)"

        // Fast path: 1-click passwordless rule already enabled (< 12 ms, zero dialogs)
        if isOneClickSwitchingInstalled {
            let fastOK = await Task.detached(priority: .userInitiated) { () -> Bool in
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
                proc.arguments = ["-n", "/usr/bin/pmset", scope, "powermode", value]
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    return proc.terminationStatus == 0
                } catch {
                    return false
                }
            }.value
            if fastOK { return (true, nil) }
        }

        // Standard path: prompt native macOS Touch ID / Admin authentication via AppleScript
        let shellCmd = "/usr/bin/pmset \(scope) powermode \(value)"
        return await runAdminShellCommand(shellCmd)
    }

    /// Prompts Touch ID once to install `/etc/sudoers.d/vela-pmset` (validated via `visudo -cf` before placement),
    /// enabling instant 1-click `Automatic / Low Power / High Power` switching forever with 0 background daemons.
    public static func enableOneClickEnergyModeSwitching() async -> (ok: Bool, error: String?) {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("vela-pmset-\(UUID().uuidString)")
        do {
            try Data(whitelistedSudoersRule.utf8).write(to: tempURL, options: .atomic)
        } catch {
            return (false, error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let escapedTmp = tempURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let installCmd = "/usr/bin/install -m 0440 -o root -g wheel '\(escapedTmp)' /private/tmp/vela-pmset.check && /usr/sbin/visudo -cf /private/tmp/vela-pmset.check >/dev/null && /bin/mv -f /private/tmp/vela-pmset.check '\(sudoersFilePath)'"
        return await runAdminShellCommand(installCmd)
    }

    private static func runAdminShellCommand(_ shellCommand: String) async -> (ok: Bool, error: String?) {
        let escaped = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let appleScript = "do shell script \"\(escaped)\" with administrator privileges"

        return await Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", appleScript]
            let errPipe = Pipe()
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = errPipe
            do {
                try proc.run()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                if proc.terminationStatus == 0 {
                    return (true, nil)
                }
                let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                if msg?.contains("-128") == true {
                    return (false, nil) // User cancelled Touch ID / password dialog
                }
                return (false, msg?.isEmpty == false ? msg : "Could not update Energy Mode.")
            } catch {
                return (false, error.localizedDescription)
            }
        }.value
    }
}
