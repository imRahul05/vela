import Foundation

/// Samples system stats on a private serial queue and hands one immutable `StatsSnapshot` per tick to `onSnapshot`.
/// With no plan applied there is no timer at all, and the IOKit connections are released.
public final class StatsSampler: @unchecked Sendable {
    private let queue = DispatchQueue(label: "vela.stats.sampler", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var plan: StatsSamplingPlan?
    private var modules: Set<StatsModule> = []
    private let onSnapshot: @Sendable (StatsSnapshot) -> Void

    // Reader state: only touched on `queue`.
    private let cpuReader = CPUReader()
    private let procReader = ProcessReader()
    private let diskReader = DiskReader()
    private let netReader = NetworkReader()
    private let selfReader = SelfUsageReader()
    private var hid: HIDTemperatureReader?
    private var smc: SMCReader?
    private var history = StatsHistory()
    private var lastTopCPU: [StatsProcess] = []
    private var lastTopMem: [StatsProcess] = []
    private var batteryHIDTemp: Double?
    // Slow-moving readers refresh on a cadence (in ticks); the cheap totals (CPU/mem/net/disk I/O/GPU) stay on every tick.
    private var tickCount = 0
    private var lastSensors: StatsSensors?
    private var lastBluetooth: [StatsBluetoothDevice] = []
    private var lastBattery: StatsBattery?

    public init(onSnapshot: @escaping @Sendable (StatsSnapshot) -> Void) { self.onSnapshot = onSnapshot }

    /// Start, retime or stop sampling. `nil` plan cancels the timer and drops system connections.
    public func apply(plan newPlan: StatsSamplingPlan?, modules newModules: Set<StatsModule>) {
        queue.async { [self] in
            let unchanged = (newPlan == plan && newModules == modules)
            plan = newPlan; modules = newModules
            if !unchanged { tickCount = 0 }
            guard let newPlan else { stopLocked(); return }
            if unchanged, timer != nil { return }
            timer?.cancel()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: newPlan.interval, leeway: .milliseconds(Int(newPlan.leeway * 1000)))
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
        }
    }

    private func stopLocked() {
        timer?.cancel(); timer = nil
        hid = nil; smc = nil
        procReader.reset(); diskReader.reset(); netReader.reset(); selfReader.reset()
        lastTopCPU = []; lastTopMem = []
        tickCount = 0; lastSensors = nil; lastBluetooth = []; lastBattery = nil
    }

    private func tick() {
        guard let plan else { return }
        onSnapshot(sample(detail: plan.includesDetail, modules: modules))
    }

    /// One synchronous sample. Call on the sampler queue (or, for the dump tool, from a single thread).
    public func sample(detail: Bool, modules: Set<StatsModule>) -> StatsSnapshot {
        let now = Date()
        var cpu: StatsCPU?, gpu: StatsGPU?, mem: StatsMemory?, disk: StatsDisk?, net: StatsNetwork?, sensors: StatsSensors?, battery: StatsBattery?
        var bt: [StatsBluetoothDevice] = []
        defer { tickCount &+= 1 }
        let first = tickCount == 0
        let wantsProcs = detail && (modules.contains(.cpu) || modules.contains(.memory))
        if wantsProcs, first || tickCount % 2 == 0 {
            let r = procReader.read(now: now)
            lastTopCPU = r.cpu; lastTopMem = r.memory
        } else if !detail || !wantsProcs {
            procReader.reset(); lastTopCPU = []; lastTopMem = []
        }

        if modules.contains(.cpu), let r = cpuReader.read() {
            cpu = StatsCPU(total: r.total.total, user: r.total.user, system: r.total.system, perCore: r.perCore,
                           clusters: cpuReader.clusters, topProcesses: lastTopCPU)
            history.cpu.append(r.total.total)
        }
        if modules.contains(.gpu), let g = GPUReader.read() { gpu = g; history.gpu.append(g.utilization) }
        if modules.contains(.memory), let m = MemoryReader.read(topMemory: lastTopMem) { mem = m; history.memory.append(m.usedFraction) }
        if modules.contains(.disk), let d = diskReader.read(now: now) {
            disk = d; history.diskRead.append(d.readBps); history.diskWrite.append(d.writeBps)
        }
        if modules.contains(.network), let n = netReader.read(now: now) {
            net = n; history.netDown.append(n.downBps); history.netUp.append(n.upBps)
        }
        if modules.contains(.sensors) {
            if !detail || first || tickCount % 3 == 0 || lastSensors == nil {
                if hid == nil { hid = HIDTemperatureReader() }
                let temps = hid?.read() ?? []
                let sum = HIDTemperatureReader.summarize(temps)
                var fans: (count: Int?, fans: [StatsSensors.Fan]) = (nil, [])
                var power: Double?
                if detail {
                    if smc == nil { smc = SMCReader() }
                    if let smc, smc.isAvailable { fans = smc.fans(); power = smc.systemPower() }
                }
                var byName: [String: Double] = [:]
                for t in temps { byName[t.name] = max(byName[t.name] ?? -.infinity, t.celsius) }
                batteryHIDTemp = byName["gas gauge battery"]
                lastSensors = StatsSensors(cpuTemp: sum.cpu, gpuTemp: sum.gpu, socTemp: sum.soc,
                                           all: byName.map { .init(name: $0.key, celsius: $0.value) }.sorted { $0.name < $1.name },
                                           fans: fans.fans, fanCount: fans.count, systemPowerWatts: power)
            }
            sensors = lastSensors
            if let t = lastSensors?.cpuTemp { history.cpuTemp.append(t) }
        } else {
            hid = nil; smc = nil; lastSensors = nil; batteryHIDTemp = nil
        }
        if modules.contains(.battery) {
            if !detail || first || tickCount % 5 == 0 || lastBattery == nil {
                lastBattery = BatteryReader.read()
                if let b = lastBattery, b.temperatureC == nil, let t = batteryHIDTemp { lastBattery = b.with(temperatureC: t) }
            }
            battery = lastBattery
        } else { lastBattery = nil }
        var selfUsage: StatsSelfUsage?
        if modules.contains(.vela) {
            selfUsage = selfReader.read(now: now)
            if let u = selfUsage { history.velaCPU.append(u.totalCPUPercent) }
        } else { selfReader.reset() }
        if detail, modules.contains(.bluetooth) {
            if first || tickCount % 30 == 0 { lastBluetooth = BluetoothBatteryReader.read() }
            bt = lastBluetooth
        }

        return StatsSnapshot(date: now, cpu: cpu, gpu: gpu, memory: mem, disk: disk, network: net, sensors: sensors, battery: battery,
                             bluetooth: bt, thermal: ProcessInfo.processInfo.thermalState.rawValue, history: history, selfUsage: selfUsage)
    }
}
