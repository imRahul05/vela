import Foundation

/// Samples system stats on a private serial queue and hands one immutable `StatsSnapshot` per tick to `onSnapshot`.
/// With no plan applied there is no timer at all, and the IOKit connections and event sources are released.
///
/// Each reader refreshes on its own deadline (`StatsCadence`), so a tick only does the work that is actually due:
/// slow data (temps, fans, processes, volumes, Bluetooth) is cached between reads, and change-driven data (battery, power
/// source, thermal state, mounts, Bluetooth connections, network interface) additionally refreshes the moment the system says so.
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
    private var events: StatsEventSources?

    /// Readers with their own refresh deadline.
    private enum Key: Hashable { case cpu, gpu, memory, disk, network, vela, sensors, battery, bluetooth, processes }
    private var lastRead: [Key: Date] = [:]

    // Last value per reader: cards that are off screen (or not due yet) keep showing it.
    private var lastCPU: StatsCPU?, lastGPU: StatsGPU?, lastMemory: StatsMemory?, lastDisk: StatsDisk?, lastNetwork: StatsNetwork?
    private var lastSensors: StatsSensors?, lastBattery: StatsBattery?, lastSelf: StatsSelfUsage?
    private var lastBluetooth: [StatsBluetoothDevice] = []

    public init(onSnapshot: @escaping @Sendable (StatsSnapshot) -> Void) { self.onSnapshot = onSnapshot }

    /// Start, retime or stop sampling. `nil` plan cancels the timer and drops system connections.
    /// Modules that are newly in the set (e.g. a card scrolled into view) are sampled immediately.
    public func apply(plan newPlan: StatsSamplingPlan?, modules newModules: Set<StatsModule>) {
        queue.async { [self] in
            let planChanged = newPlan != plan
            let added = newModules.subtracting(modules)
            let modeChanged = newPlan?.mode != plan?.mode
            plan = newPlan; modules = newModules
            guard let newPlan else { stopLocked(); return }
            if modeChanged { clearCaches() }
            for m in added { invalidate(m) }
            updateEvents()
            if !planChanged, timer != nil {
                if !added.isEmpty { tick() }
                return
            }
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
        events?.stop(); events = nil
        netReader.stopEvents()
        hid = nil; smc = nil
        procReader.reset(); diskReader.reset(); netReader.reset(); selfReader.reset()
        clearCaches()
    }

    private func clearCaches() {
        lastRead = [:]
        lastTopCPU = []; lastTopMem = []
        lastCPU = nil; lastGPU = nil; lastMemory = nil; lastDisk = nil; lastNetwork = nil
        lastSensors = nil; lastBattery = nil; lastSelf = nil; lastBluetooth = []
        batteryHIDTemp = nil
    }

    private func invalidate(_ m: StatsModule) {
        switch m {
        case .cpu: lastRead[.cpu] = nil; lastRead[.processes] = nil
        case .memory: lastRead[.memory] = nil; lastRead[.processes] = nil
        case .gpu: lastRead[.gpu] = nil
        case .disk: lastRead[.disk] = nil
        case .network: lastRead[.network] = nil
        case .sensors: lastRead[.sensors] = nil
        case .battery: lastRead[.battery] = nil
        case .bluetooth: lastRead[.bluetooth] = nil
        case .vela: lastRead[.vela] = nil
        }
    }

    private func updateEvents() {
        guard let plan else { return }
        if events == nil {
            events = StatsEventSources(queue: queue) { [weak self] event in self?.handle(event) }
        }
        events?.start(power: modules.contains(.battery), thermal: true,
                      volumes: modules.contains(.disk) && plan.mode != .mini,
                      bluetooth: modules.contains(.bluetooth) && plan.includesDetail)
        if modules.contains(.network) {
            netReader.startEvents(queue: queue) { [weak self] in self?.handleNetworkChange() }
        } else {
            netReader.stopEvents()
        }
    }

    private func handleNetworkChange() { netReader.markDirty(); lastRead[.network] = nil; tick() }

    private func handle(_ event: StatsEvent) {
        switch event {
        case .power: lastRead[.battery] = nil
        case .thermal: break // the snapshot reads the thermal state itself
        case .volumes: diskReader.markVolumesDirty(); lastRead[.disk] = nil
        case .bluetooth: lastRead[.bluetooth] = nil
        }
        tick()
    }

    private func tick() {
        guard let plan else { return }
        onSnapshot(sample(detail: plan.includesDetail, modules: modules, mode: plan.mode, refresh: plan.refresh))
    }

    private func due(_ key: Key, _ cadence: TimeInterval, _ now: Date) -> Bool {
        guard let last = lastRead[key] else { return true }
        // Repeating timers drift within their leeway; accept a slightly early tick instead of waiting a whole extra period.
        return now.timeIntervalSince(last) >= cadence - min(0.25, cadence * 0.05)
    }

    /// One synchronous sample. Call on the sampler queue (or, for the dump tool, from a single thread).
    public func sample(detail: Bool, modules: Set<StatsModule>, mode: StatsSamplingMode? = nil, refresh: StatsRefresh = .balanced) -> StatsSnapshot {
        let now = Date()
        let mode = mode ?? (detail ? .full : .mini)
        let cadence = StatsCadence(refresh: refresh)

        let wantsProcs = detail && (modules.contains(.cpu) || modules.contains(.memory))
        if wantsProcs {
            if due(.processes, cadence.processes, now) {
                if let at = lastRead[.processes], now.timeIntervalSince(at) > 30 { procReader.reset() } // stale baseline: re-prime
                let r = procReader.read(now: now)
                lastTopCPU = r.cpu; lastTopMem = r.memory
                lastRead[.processes] = now
            }
        } else if !detail {
            procReader.reset(); lastTopCPU = []; lastTopMem = []; lastRead[.processes] = nil
        }

        if modules.contains(.cpu), due(.cpu, cadence.totals, now), let r = cpuReader.read() {
            lastCPU = StatsCPU(total: r.total.total, user: r.total.user, system: r.total.system, perCore: r.perCore,
                               clusters: cpuReader.clusters, topProcesses: lastTopCPU)
            history.cpu.append(r.total.total)
            lastRead[.cpu] = now
        }
        if modules.contains(.gpu), due(.gpu, cadence.gpu, now), let g = GPUReader.read() {
            lastGPU = g; history.gpu.append(g.utilization); lastRead[.gpu] = now
        }
        if modules.contains(.memory), due(.memory, cadence.totals, now), let m = MemoryReader.read(topMemory: lastTopMem) {
            lastMemory = m; history.memory.append(m.usedFraction); lastRead[.memory] = now
        }
        if modules.contains(.disk), due(.disk, cadence.totals, now),
           let d = diskReader.read(now: now, volumeInterval: cadence.volumes, light: mode != .full) {
            lastDisk = d; lastRead[.disk] = now
            if mode == .full { history.diskRead.append(d.readBps); history.diskWrite.append(d.writeBps) }
        }
        if modules.contains(.network), due(.network, cadence.totals, now), let n = netReader.read(now: now, refreshInterval: cadence.network) {
            lastNetwork = n; history.netDown.append(n.downBps); history.netUp.append(n.upBps); lastRead[.network] = now
        }
        if modules.contains(.sensors) {
            if due(.sensors, cadence.sensors, now) {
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
                lastRead[.sensors] = now
                if let t = lastSensors?.cpuTemp { history.cpuTemp.append(t) }
            }
        } else if let at = lastRead[.sensors], now.timeIntervalSince(at) > 60 {
            // Off screen for a while: give the HID / SMC connections back (they are re-opened on demand).
            hid = nil; smc = nil
        }
        if modules.contains(.battery), due(.battery, cadence.battery, now) {
            lastBattery = BatteryReader.read()
            if let b = lastBattery, b.temperatureC == nil, let t = batteryHIDTemp { lastBattery = b.with(temperatureC: t) }
            lastRead[.battery] = now
        }
        if modules.contains(.vela), due(.vela, cadence.totals, now) {
            lastSelf = selfReader.read(now: now)
            if let u = lastSelf { history.velaCPU.append(u.totalCPUPercent) }
            lastRead[.vela] = now
        } else if !modules.contains(.vela) { selfReader.reset() }
        if detail, modules.contains(.bluetooth), due(.bluetooth, cadence.bluetooth, now) {
            lastBluetooth = BluetoothBatteryReader.read(); lastRead[.bluetooth] = now
        }

        return StatsSnapshot(date: now, cpu: lastCPU, gpu: lastGPU, memory: lastMemory, disk: lastDisk, network: lastNetwork,
                             sensors: lastSensors, battery: lastBattery, bluetooth: lastBluetooth,
                             thermal: ProcessInfo.processInfo.thermalState.rawValue, history: history, selfUsage: lastSelf)
    }
}
