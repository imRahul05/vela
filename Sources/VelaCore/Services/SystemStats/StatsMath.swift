import Foundation

/// Fixed-capacity history. Oldest value is dropped when full. Value type, so a copy rides along in a snapshot.
public struct RingBuffer<T: Sendable>: Sendable {
    public let capacity: Int
    public private(set) var values: [T] = []

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
        values.reserveCapacity(self.capacity)
    }

    public mutating func append(_ value: T) {
        if values.count >= capacity { values.removeFirst(values.count - capacity + 1) }
        values.append(value)
    }
}

/// Pure delta / rate calculators (no system calls) so they can be unit-tested.
public enum StatsMath {
    /// Wrap-aware difference of a monotonically increasing counter (`bits` = 32 or 64).
    public static func counterDelta(previous: UInt64, current: UInt64, bits: Int = 64) -> UInt64 {
        if current >= previous { return current - previous }
        if bits >= 64 { return 0 } // 64-bit counters do not wrap in practice: treat a decrease as a reset
        let modulus = UInt64(1) << UInt64(bits)
        return (modulus - previous) + current
    }

    public static func bytesPerSecond(delta: UInt64, seconds: Double) -> Double {
        seconds > 0 ? Double(delta) / seconds : 0
    }

    public struct CPUTicks: Sendable, Equatable {
        public var user: UInt32, system: UInt32, idle: UInt32, nice: UInt32
        public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
            self.user = user; self.system = system; self.idle = idle; self.nice = nice
        }
    }

    public struct CPULoad: Sendable, Equatable {
        public var total: Double, user: Double, system: Double  // 0...1
        public static let zero = CPULoad(total: 0, user: 0, system: 0)
    }

    /// CPU ticks (32-bit, wrapping) -> load fractions over the interval between two reads.
    public static func cpuLoad(previous: CPUTicks, current: CPUTicks) -> CPULoad {
        let u = Double(current.user &- previous.user)
        let s = Double(current.system &- previous.system)
        let i = Double(current.idle &- previous.idle)
        let n = Double(current.nice &- previous.nice)
        let all = u + s + i + n
        guard all > 0 else { return .zero }
        return CPULoad(total: (u + s + n) / all, user: (u + n) / all, system: s / all)
    }

    /// Per-process CPU %: CPU nanoseconds consumed / wall nanoseconds. 100 = one full core.
    public static func processCPUPercent(deltaCPUNanos: UInt64, wallSeconds: Double) -> Double {
        guard wallSeconds > 0 else { return 0 }
        return Double(deltaCPUNanos) / (wallSeconds * 1_000_000_000) * 100
    }

    /// Rate of a monotonic counter in `unitsPerSecond * 100`-style percent: ns of CPU/GPU time per wall ns.
    /// A decrease (client closed / process restarted) counts as a reset: 0 for that interval.
    public static func nanosPercent(previous: UInt64, current: UInt64, wallSeconds: Double) -> Double {
        processCPUPercent(deltaCPUNanos: counterDelta(previous: previous, current: current), wallSeconds: wallSeconds)
    }

    public static func clampFraction(_ v: Double) -> Double { min(1, max(0, v.isFinite ? v : 0)) }
}

public enum StatsFormat {
    public static func bytes(_ value: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = max(0, value), i = 0
        while v >= 1000, i < units.count - 1 { v /= 1000; i += 1 }
        if i == 0 { return "\(Int(v)) B" }
        return String(format: v >= 100 ? "%.0f %@" : (v >= 10 ? "%.1f %@" : "%.2f %@"), v, units[i])
    }

    public static func bytesPerSecond(_ value: Double) -> String { bytes(value) + "/s" }

    /// `fraction` 0...1 -> "42%".
    public static func percent(_ fraction: Double) -> String {
        "\(Int((StatsMath.clampFraction(fraction) * 100).rounded()))%"
    }

    /// Value already in percent (may exceed 100 for multi-core process CPU).
    public static func percentValue(_ pct: Double) -> String { "\(Int(max(0, pct).rounded()))%" }

    public static func temperature(_ celsius: Double?) -> String {
        guard let c = celsius, c.isFinite, c > -50, c < 200 else { return "N/A" }
        return "\(Int(c.rounded()))°C"
    }

    public static func rpm(_ v: Double) -> String { "\(Int(v.rounded())) rpm" }

    public static func watts(_ v: Double) -> String { String(format: v < 10 ? "%.1f W" : "%.0f W", v) }

    public static func minutes(_ m: Int) -> String { m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m" }
}

/// User-facing refresh rate of the live totals (CPU / memory / network / disk I/O). Slower data never goes faster than this.
public enum StatsRefresh: Int, CaseIterable, Sendable, Identifiable {
    case fast = 1, balanced = 2, relaxed = 5
    public var id: Int { rawValue }
    public var seconds: TimeInterval { TimeInterval(rawValue) }
    public var title: String { "\(rawValue) s" }
}

/// Per-reader refresh cadences in seconds. Slow-moving data has a floor of its own and never refreshes faster than the user's rate.
public struct StatsCadence: Sendable, Equatable {
    public let totals: TimeInterval
    public let gpu: TimeInterval
    public let processes: TimeInterval
    public let sensors: TimeInterval
    /// Safety net only: battery changes arrive as power-source notifications.
    public let battery: TimeInterval
    /// Volume free space (mount / unmount / rename arrive as events).
    public let volumes: TimeInterval
    /// Bluetooth battery %, slow-changing (connect / disconnect arrive as events).
    public let bluetooth: TimeInterval
    /// Local IP re-read safety net (interface changes arrive via SCDynamicStore).
    public let network: TimeInterval

    public init(refresh: StatsRefresh) {
        let r = refresh.seconds
        totals = r
        gpu = max(2, r)
        processes = max(3, r)
        sensors = max(5, r)
        battery = max(60, r)
        volumes = max(60, r)
        bluetooth = max(60, r)
        network = max(30, r)
    }

    /// Cards that are enabled AND scrolled into view. `visible == nil` means the view has not reported yet: sample everything enabled.
    public static func modulesToSample(enabled: Set<StatsModule>, visible: Set<StatsModule>?) -> Set<StatsModule> {
        guard let visible else { return enabled }
        return enabled.intersection(visible)
    }
}

public enum StatsSamplingMode: Sendable, Equatable { case full, mini, alerts }

/// Which stats surfaces are visible decides how (and whether) we sample.
public struct StatsSamplingPlan: Sendable, Equatable {
    public let interval: TimeInterval
    /// Sensors + top processes are the expensive readers; only while the Stats tab is on screen.
    public let includesDetail: Bool
    public let leeway: TimeInterval
    public let mode: StatsSamplingMode
    public let refresh: StatsRefresh
}

public enum StatsSamplingPolicy {
    public static func plan(
        installed: Bool, displayLive: Bool,
        tabVisible: Bool, miniIndicatorShowing: Bool, alertsEnabled: Bool,
        refresh: StatsRefresh = .balanced
    ) -> StatsSamplingPlan? {
        guard installed, displayLive else { return nil }
        if tabVisible { return StatsSamplingPlan(interval: refresh.seconds, includesDetail: true, leeway: refresh.seconds * 0.1, mode: .full, refresh: refresh) }
        if miniIndicatorShowing { return StatsSamplingPlan(interval: 3, includesDetail: false, leeway: 0.5, mode: .mini, refresh: refresh) }
        if alertsEnabled { return StatsSamplingPlan(interval: 30, includesDetail: false, leeway: 10, mode: .alerts, refresh: refresh) }
        return nil
    }
}

public enum StatsAlertKind: String, Sendable, CaseIterable {
    case thermal, memory, disk, cpuTemp
    public var title: String {
        switch self {
        case .thermal: return "Mac is running hot"
        case .memory: return "Memory pressure is critical"
        case .disk: return "Disk almost full"
        case .cpuTemp: return "CPU temperature is very high"
        }
    }
}

public struct StatsAlertLimiter: Sendable {
    public var cooldown: TimeInterval
    private var lastFired: [StatsAlertKind: Date] = [:]
    public init(cooldown: TimeInterval = 30 * 60) { self.cooldown = cooldown }

    /// True at most once per `cooldown` per kind.
    public mutating func shouldFire(_ kind: StatsAlertKind, now: Date = Date()) -> Bool {
        if let last = lastFired[kind], now.timeIntervalSince(last) < cooldown { return false }
        lastFired[kind] = now
        return true
    }
}

public enum StatsAlertEvaluator {
    public static func conditions(_ s: StatsSnapshot) -> [StatsAlertKind] {
        var out: [StatsAlertKind] = []
        if s.thermal >= 2 { out.append(.thermal) }
        if s.memory?.pressure == .critical { out.append(.memory) }
        if let d = s.disk?.boot, d.totalBytes > 0, Double(d.freeBytes) / Double(d.totalBytes) < 0.05 { out.append(.disk) }
        if let t = s.sensors?.cpuTemp, t >= 95 { out.append(.cpuTemp) }
        return out
    }
}

public enum StatsModule: String, CaseIterable, Sendable, Identifiable {
    case cpu, gpu, memory, disk, network, sensors, battery, bluetooth, vela
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return "Memory"
        case .disk: return "Disk"
        case .network: return "Network"
        case .sensors: return "Sensors"
        case .battery: return "Battery"
        case .bluetooth: return "Bluetooth"
        case .vela: return "Vela"
        }
    }
    public var symbol: String {
        switch self {
        case .cpu: return "cpu"
        case .gpu: return "display"
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        case .network: return "arrow.up.arrow.down"
        case .sensors: return "thermometer.medium"
        case .battery: return "battery.75percent"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .vela: return "gauge.with.dots.needle.33percent"
        }
    }
}

public enum StatsMiniMetric: String, CaseIterable, Sendable, Identifiable {
    case cpu, memory, network, temperature
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .cpu: return "CPU %"
        case .memory: return "Memory"
        case .network: return "Network ↓↑"
        case .temperature: return "Temperature"
        }
    }

    /// Short text for the collapsed right wing; nil when the metric is not available yet.
    public func text(for s: StatsSnapshot?) -> String? {
        guard let s else { return nil }
        switch self {
        case .cpu: return s.cpu.map { "CPU " + StatsFormat.percent($0.total) }
        case .memory: return s.memory.map { "MEM " + StatsFormat.percent($0.usedFraction) }
        case .network: return s.network.map { "↓" + StatsFormat.bytes($0.downBps) + " ↑" + StatsFormat.bytes($0.upBps) }
        case .temperature: return s.sensors?.cpuTemp.map { StatsFormat.temperature($0) }
        }
    }
}

public struct StatsSettings: Equatable, Sendable {
    public var enabledModules: Set<StatsModule> = Set(StatsModule.allCases)
    public var miniIndicatorEnabled = false
    public var miniMetric: StatsMiniMetric = .cpu
    public var alertsEnabled = false
    /// Privacy: the public IP is only ever fetched when the user taps "Show", and only if this is on.
    public var publicIPEnabled = false
    public var refresh: StatsRefresh = .balanced
    /// Card order in the Stats tab (always a full permutation of `StatsModule`).
    public var order: [StatsModule] = StatsLayout.defaultOrder

    public init() {}

    public static let defaultsKey = "vela.stats.settings"

    public static func load(from defaults: UserDefaults = .standard) -> StatsSettings {
        var s = StatsSettings()
        guard let d = defaults.dictionary(forKey: defaultsKey) else { return s }
        if let off = d["disabled"] as? [String] {
            // Modules added later are absent from this list, so they default ON.
            s.enabledModules.subtract(off.compactMap(StatsModule.init(rawValue:)))
        } else if let mods = d["modules"] as? [String] {
            // Legacy format stored the enabled set; `.vela` postdates it and must not read as OFF.
            s.enabledModules = Set(mods.compactMap(StatsModule.init(rawValue:))).union([.vela])
        }
        s.miniIndicatorEnabled = d["mini"] as? Bool ?? false
        s.miniMetric = (d["metric"] as? String).flatMap(StatsMiniMetric.init(rawValue:)) ?? .cpu
        s.alertsEnabled = d["alerts"] as? Bool ?? false
        s.publicIPEnabled = d["publicIP"] as? Bool ?? false
        s.refresh = (d["refresh"] as? Int).flatMap(StatsRefresh.init(rawValue:)) ?? .balanced
        s.order = StatsLayout.sanitize(d["order"] as? [String] ?? [])
        return s
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(["disabled": Set(StatsModule.allCases).subtracting(enabledModules).map(\.rawValue).sorted(), "mini": miniIndicatorEnabled, "metric": miniMetric.rawValue,
                      "alerts": alertsEnabled, "publicIP": publicIPEnabled, "refresh": refresh.rawValue, "order": order.map(\.rawValue)] as [String: Any], forKey: Self.defaultsKey)
    }
}
