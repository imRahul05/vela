import Foundation

public struct StatsProcess: Sendable, Identifiable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let name: String
    /// CPU percent (100 = one core) for the CPU list, bytes of footprint for the memory list.
    public let value: Double
}

public struct StatsCPU: Sendable {
    public struct Cluster: Sendable {
        public let label: String       // "S", "P", "E"
        public let coreCount: Int
    }
    public let total: Double           // 0...1
    public let user: Double
    public let system: Double
    public let perCore: [Double]       // lowest-performance cores first
    public let clusters: [Cluster]     // same order as perCore
    public let topProcesses: [StatsProcess]

    public init(total: Double, user: Double, system: Double, perCore: [Double], clusters: [Cluster], topProcesses: [StatsProcess]) {
        self.total = total; self.user = user; self.system = system; self.perCore = perCore; self.clusters = clusters; self.topProcesses = topProcesses
    }
}

public struct StatsGPU: Sendable {
    public let utilization: Double     // 0...1
    public let memoryInUse: UInt64?
}

public enum StatsMemoryPressure: Int, Sendable, Equatable {
    case normal = 1, warning = 2, critical = 4
    public var label: String {
        switch self { case .normal: return "Normal"; case .warning: return "Warning"; case .critical: return "Critical" }
    }
}

public struct StatsMemory: Sendable {
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let appBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64
    public let swapUsedBytes: UInt64
    public let swapTotalBytes: UInt64
    public let pressure: StatsMemoryPressure
    public let topProcesses: [StatsProcess]
    public var usedFraction: Double { totalBytes > 0 ? StatsMath.clampFraction(Double(usedBytes) / Double(totalBytes)) : 0 }

    public init(totalBytes: UInt64, usedBytes: UInt64, appBytes: UInt64, wiredBytes: UInt64, compressedBytes: UInt64, swapUsedBytes: UInt64, swapTotalBytes: UInt64, pressure: StatsMemoryPressure, topProcesses: [StatsProcess]) {
        self.totalBytes = totalBytes; self.usedBytes = usedBytes; self.appBytes = appBytes; self.wiredBytes = wiredBytes; self.compressedBytes = compressedBytes
        self.swapUsedBytes = swapUsedBytes; self.swapTotalBytes = swapTotalBytes; self.pressure = pressure; self.topProcesses = topProcesses
    }
}

public struct StatsVolume: Sendable, Identifiable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let totalBytes: UInt64
    public let freeBytes: UInt64
    public var usedFraction: Double {
        totalBytes > 0 ? StatsMath.clampFraction(1 - Double(freeBytes) / Double(totalBytes)) : 0
    }

    public init(name: String, path: String, totalBytes: UInt64, freeBytes: UInt64) {
        self.name = name; self.path = path; self.totalBytes = totalBytes; self.freeBytes = freeBytes
    }
}

public struct StatsDisk: Sendable {
    public let boot: StatsVolume
    public let others: [StatsVolume]
    public let readBps: Double
    public let writeBps: Double
    /// "Verified"/"Failing" when IORegistry exposes it without privileges, else nil.
    public let smartStatus: String?

    public init(boot: StatsVolume, others: [StatsVolume], readBps: Double, writeBps: Double, smartStatus: String?) {
        self.boot = boot; self.others = others; self.readBps = readBps; self.writeBps = writeBps; self.smartStatus = smartStatus
    }
}

public struct StatsNetwork: Sendable {
    public let interfaceName: String   // "en0"
    public let interfaceKind: String   // "Wi-Fi", "Ethernet", ...
    public let localIP: String?
    public let downBps: Double
    public let upBps: Double
    public let sessionDownBytes: UInt64
    public let sessionUpBytes: UInt64
}

public struct StatsSensors: Sendable {
    public struct Fan: Sendable { public let index: Int; public let rpm: Double; public let minRPM: Double?; public let maxRPM: Double? }
    public struct Temp: Sendable { public let name: String; public let celsius: Double }
    public let cpuTemp: Double?
    public let gpuTemp: Double?
    public let socTemp: Double?
    public let all: [Temp]
    public let fans: [Fan]
    public let fanCount: Int?          // nil = SMC unreadable, 0 = fanless
    public let systemPowerWatts: Double?
    public var hasAnything: Bool { cpuTemp != nil || gpuTemp != nil || socTemp != nil || !fans.isEmpty || systemPowerWatts != nil }
}

public struct StatsBattery: Sendable {
    public let percent: Int?
    public let isCharging: Bool
    public let onAC: Bool
    public let healthPercent: Int?
    public let cycleCount: Int?
    public let temperatureC: Double?
    public let minutesRemaining: Int?
    public let adapterWatts: Int?

    func with(temperatureC: Double) -> StatsBattery {
        StatsBattery(percent: percent, isCharging: isCharging, onAC: onAC, healthPercent: healthPercent, cycleCount: cycleCount,
                     temperatureC: temperatureC, minutesRemaining: minutesRemaining, adapterWatts: adapterWatts)
    }
}

public struct StatsBluetoothDevice: Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let percent: Int
    public init(name: String, percent: Int) { self.name = name; self.percent = percent }
}

/// What Vela itself costs. `helper` is the Now Playing perl helper, nil when it is not running.
public struct StatsSelfUsage: Sendable, Equatable {
    public struct Proc: Sendable, Equatable {
        public let cpuPercent: Double      // 100 = one core
        public let footprintBytes: UInt64
        public init(cpuPercent: Double, footprintBytes: UInt64) { self.cpuPercent = cpuPercent; self.footprintBytes = footprintBytes }
    }
    public let app: Proc
    public let helper: Proc?
    /// nil until a second sample exists or when the GPU counters are not exposed.
    public let gpuPercent: Double?
    public let threads: Int
    public var totalCPUPercent: Double { app.cpuPercent + (helper?.cpuPercent ?? 0) }

    public init(app: Proc, helper: Proc?, gpuPercent: Double?, threads: Int) {
        self.app = app; self.helper = helper; self.gpuPercent = gpuPercent; self.threads = threads
    }
}

public struct StatsHistory: Sendable {
    public static let capacity = 60
    public var cpu = RingBuffer<Double>(capacity: capacity)
    public var gpu = RingBuffer<Double>(capacity: capacity)
    public var memory = RingBuffer<Double>(capacity: capacity)
    public var netDown = RingBuffer<Double>(capacity: capacity)
    public var netUp = RingBuffer<Double>(capacity: capacity)
    public var diskRead = RingBuffer<Double>(capacity: capacity)
    public var diskWrite = RingBuffer<Double>(capacity: capacity)
    public var cpuTemp = RingBuffer<Double>(capacity: capacity)
    public var velaCPU = RingBuffer<Double>(capacity: capacity)
    public init() {}
}

/// One immutable sample, published per tick. Optional members are nil when that reader failed or was skipped.
public struct StatsSnapshot: Sendable {
    public let date: Date
    public let cpu: StatsCPU?
    public let gpu: StatsGPU?
    public let memory: StatsMemory?
    public let disk: StatsDisk?
    public let network: StatsNetwork?
    public let sensors: StatsSensors?
    public let battery: StatsBattery?
    public let bluetooth: [StatsBluetoothDevice]
    public let selfUsage: StatsSelfUsage?
    /// ProcessInfo.ThermalState raw value: 0 nominal, 1 fair, 2 serious, 3 critical.
    public let thermal: Int
    public let history: StatsHistory

    public init(date: Date = Date(), cpu: StatsCPU? = nil, gpu: StatsGPU? = nil, memory: StatsMemory? = nil, disk: StatsDisk? = nil,
                network: StatsNetwork? = nil, sensors: StatsSensors? = nil, battery: StatsBattery? = nil,
                bluetooth: [StatsBluetoothDevice] = [], thermal: Int = 0, history: StatsHistory = StatsHistory(), selfUsage: StatsSelfUsage? = nil) {
        self.date = date; self.cpu = cpu; self.gpu = gpu; self.memory = memory; self.disk = disk; self.network = network
        self.sensors = sensors; self.battery = battery; self.bluetooth = bluetooth; self.thermal = thermal; self.history = history; self.selfUsage = selfUsage
    }
}
