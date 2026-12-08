import Foundation
import IOKit.ps

public struct PowerState: Sendable, Equatable {
    public let isPluggedIn: Bool
    public let isCharging: Bool
    public let batteryLevel: Int?
    public let timeToFullMinutes: Int?

    public init(isPluggedIn: Bool, isCharging: Bool, batteryLevel: Int?, timeToFullMinutes: Int? = nil) {
        self.isPluggedIn = isPluggedIn
        self.isCharging = isCharging
        self.batteryLevel = batteryLevel
        self.timeToFullMinutes = timeToFullMinutes
    }

    /// True whenever the Mac is actively drawing AC charge (charging or plugged in below 100%).
    public var showsChargingEffect: Bool {
        if isCharging { return true }
        if isPluggedIn, let level = batteryLevel, level < 100 {
            return true
        }
        return false
    }

    /// True ONLY when transitioning from battery power onto external AC power (physical charger plug-in).
    /// Follow-up IOKit events ~2s later when USB-C PD / MagSafe finishes wattage negotiation (`isCharging: false -> true`
    /// while `isPluggedIn` is already `true`) or Optimized Battery Charging pause/resume cycles return `false`,
    /// preventing the full-notch green fill animation from playing twice on a single plug-in.
    public static func shouldTriggerPlugInFill(previous: PowerState, current: PowerState) -> Bool {
        let wasOnExternalPower = previous.isPluggedIn || previous.isCharging
        let isNowOnExternalPower = current.isPluggedIn || current.isCharging
        return !wasOnExternalPower && isNowOnExternalPower
    }
}

/// Zero-polling, event-driven power monitor powered by IOKit (`IOPSNotificationCreateRunLoopSource`).
/// Consumes 0% CPU until macOS delivers a power source change notification.
@MainActor
public final class PowerMonitor {
    public private(set) var currentState: PowerState

    private var runLoopSource: CFRunLoopSource?
    private var onChange: ((PowerState) -> Void)?

    private static var activeInstance: PowerMonitor?

    public init() {
        self.currentState = Self.readCurrentPowerState()
    }

    public func start(onChange: @escaping (PowerState) -> Void) {
        stop()
        self.onChange = onChange
        Self.activeInstance = self

        let callback: IOPowerSourceCallbackType = { _ in
            Task { @MainActor in
                PowerMonitor.activeInstance?.handlePowerSourceChanged()
            }
        }

        if let source = IOPSNotificationCreateRunLoopSource(callback, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            self.runLoopSource = source
        }

        handlePowerSourceChanged()
    }

    public func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if Self.activeInstance === self {
            Self.activeInstance = nil
        }
        onChange = nil
    }

    private func handlePowerSourceChanged() {
        let updated = Self.readCurrentPowerState()
        if updated != currentState {
            currentState = updated
            onChange?(updated)
        }
    }

    public nonisolated static func readCurrentPowerState() -> PowerState {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return PowerState(isPluggedIn: false, isCharging: false, batteryLevel: nil)
        }

        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let powerSourceState = desc[kIOPSPowerSourceStateKey as String] as? String
            let isAC = (powerSourceState == (kIOPSACPowerValue as String))
            let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false

            var level: Int?
            if let current = desc[kIOPSCurrentCapacityKey as String] as? Int,
               let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
               maxCap > 0 {
                level = Int(round((Double(current) / Double(maxCap)) * 100.0))
            }

            let rawMinutes = desc[kIOPSTimeToFullChargeKey as String] as? Int
            let timeToFull = (rawMinutes != nil && rawMinutes! > 0 && rawMinutes! < 600) ? rawMinutes : nil

            return PowerState(
                isPluggedIn: isAC,
                isCharging: isCharging,
                batteryLevel: level,
                timeToFullMinutes: timeToFull
            )
        }

        return PowerState(isPluggedIn: false, isCharging: false, batteryLevel: nil)
    }
}
