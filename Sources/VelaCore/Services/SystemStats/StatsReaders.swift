import Darwin
import Foundation
import IOKit
import SystemConfiguration

// MARK: - Small helpers

enum StatsSys {
    static func sysctlInt(_ name: String) -> Int? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        var small: Int32 = 0
        var smallSize = MemoryLayout<Int32>.size
        if sysctlbyname(name, &small, &smallSize, nil, 0) == 0, smallSize == 4 { return Int(small) }
        if sysctlbyname(name, &value, &size, nil, 0) == 0 { return Int(value) }
        return nil
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return cstr(buf)
    }

    static func cstr(_ buf: [CChar]) -> String {
        String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// All properties of the first registry entry matching a service class, or nil.
    static func firstServiceProperties(_ cls: String) -> [String: Any]? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        let svc = IOIteratorNext(it)
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        return properties(of: svc)
    }

    static func properties(of svc: io_object_t) -> [String: Any]? {
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else { return nil }
        return dict
    }

    static func forEachService(_ cls: String, _ body: (io_object_t) -> Void) {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls), &it) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(it) }
        while case let svc = IOIteratorNext(it), svc != 0 {
            body(svc)
            IOObjectRelease(svc)
        }
    }

    static func number(_ any: Any?) -> Double? { (any as? NSNumber)?.doubleValue }
}

// MARK: - CPU + processes

final class CPUReader {
    private var prev: [StatsMath.CPUTicks] = []
    let clusters: [StatsCPU.Cluster]

    init() {
        // Cores are listed lowest-performance first; sysctl perflevel0 is the highest tier.
        let levels = max(1, StatsSys.sysctlInt("hw.nperflevels") ?? 1)
        var out: [StatsCPU.Cluster] = []
        for level in stride(from: levels - 1, through: 0, by: -1) {
            let count = StatsSys.sysctlInt("hw.perflevel\(level).logicalcpu") ?? 0
            guard count > 0 else { continue }
            let name = StatsSys.sysctlString("hw.perflevel\(level).name") ?? ""
            let label: String
            switch name {
            case "Efficiency": label = "E"
            case "Super": label = "S"
            case "Performance": label = "P"
            default: label = name.first.map { String($0) } ?? "C"
            }
            out.append(.init(label: label, coreCount: count))
        }
        clusters = out
    }

    func read() -> (total: StatsMath.CPULoad, perCore: [Double])? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride)) }
        var cur: [StatsMath.CPUTicks] = []
        for i in 0..<Int(cpuCount) {
            let base = i * Int(CPU_STATE_MAX)
            cur.append(.init(user: UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                             system: UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                             idle: UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                             nice: UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])))
        }
        defer { prev = cur }
        guard prev.count == cur.count else { return (.zero, Array(repeating: 0, count: cur.count)) }
        let per = zip(prev, cur).map { StatsMath.cpuLoad(previous: $0, current: $1) }
        var sum = StatsMath.CPULoad.zero
        if !per.isEmpty {
            let n = Double(per.count)
            sum = .init(total: per.reduce(0) { $0 + $1.total } / n, user: per.reduce(0) { $0 + $1.user } / n, system: per.reduce(0) { $0 + $1.system } / n)
        }
        return (sum, per.map(\.total))
    }
}

final class ProcessReader {
    private var prevCPU: [Int32: UInt64] = [:]
    private var nextCPU: [Int32: UInt64] = [:]
    private var prevDate: Date?
    private var timebase = mach_timebase_info_data_t()
    // Reused across scans so a tick allocates nothing proportional to the pid count.
    private var pidBuf = [pid_t](repeating: 0, count: 1024)
    private var cpuTop: [(pid: Int32, value: Double)] = []
    private var memTop: [(pid: Int32, value: Double)] = []
    /// Pids the kernel refuses to describe (other users' / root daemons): skipped without a syscall, re-probed every `reprobeEvery` scans.
    private var denied: [Int32: (at: UInt32, seen: UInt32)] = [:]
    private var names: [Int32: String] = [:]
    private var scan: UInt32 = 0
    private static let reprobeEvery: UInt32 = 20

    init() { mach_timebase_info(&timebase) }

    private func nanos(_ ticks: UInt64) -> UInt64 {
        timebase.denom == 0 ? ticks : ticks &* UInt64(timebase.numer) / UInt64(timebase.denom)
    }

    private func listPids() -> Int {
        let stride = MemoryLayout<pid_t>.size
        while true {
            let got = Int(proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pidBuf, Int32(pidBuf.count * stride)))
            guard got > 0 else { return 0 }
            if got < pidBuf.count * stride { return got / stride }
            pidBuf = [pid_t](repeating: 0, count: pidBuf.count * 2) // buffer was filled to the brim: grow once and retry
        }
    }

    /// Inserts into a descending top-k list (k is tiny, so this beats sorting every pid).
    private static func insert(_ row: (pid: Int32, value: Double), into top: inout [(pid: Int32, value: Double)], limit: Int) {
        if top.count == limit, let last = top.last, row.value <= last.value { return }
        var i = top.count
        top.append(row)
        while i > 0, top[i - 1].value < row.value { top[i] = top[i - 1]; i -= 1 }
        top[i] = row
        if top.count > limit { top.removeLast() }
    }

    /// One pass over every pid we are allowed to inspect (same-user processes; root daemons are skipped by the kernel).
    func read(now: Date, limit: Int = 5) -> (cpu: [StatsProcess], memory: [StatsProcess]) {
        let count = listPids()
        guard count > 0 else { return ([], []) }
        scan &+= 1
        let wall = prevDate.map { now.timeIntervalSince($0) } ?? 0
        nextCPU.removeAll(keepingCapacity: true)
        cpuTop.removeAll(keepingCapacity: true)
        memTop.removeAll(keepingCapacity: true)
        var ri = rusage_info_current()
        for i in 0..<count {
            let pid = pidBuf[i]
            guard pid > 0 else { continue }
            if let d = denied[pid] {
                if scan &- d.at < Self.reprobeEvery { denied[pid] = (d.at, scan); continue }
                denied[pid] = nil
            }
            let ok = withUnsafeMutablePointer(to: &ri) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, $0) }
            }
            guard ok == 0 else { denied[pid] = (scan, scan); continue }
            let cpuNs = nanos(ri.ri_user_time &+ ri.ri_system_time)
            nextCPU[pid] = cpuNs
            if wall > 0, let before = prevCPU[pid] {
                let pct = StatsMath.processCPUPercent(deltaCPUNanos: StatsMath.counterDelta(previous: before, current: cpuNs), wallSeconds: wall)
                if pct > 0.05 { Self.insert((pid, pct), into: &cpuTop, limit: limit) }
            }
            Self.insert((pid, Double(ri.ri_phys_footprint)), into: &memTop, limit: limit)
        }
        swap(&prevCPU, &nextCPU)
        prevDate = now
        // Forget dead pids so the caches stay bounded by the live process count.
        if scan % Self.reprobeEvery == 0 { denied = denied.filter { $0.value.seen == scan } }
        if !names.isEmpty { for pid in Array(names.keys) where prevCPU[pid] == nil { names[pid] = nil } }
        func build(_ rows: [(pid: Int32, value: Double)]) -> [StatsProcess] {
            rows.map { StatsProcess(pid: $0.pid, name: name(of: $0.pid), value: $0.value) }
        }
        return (build(cpuTop), build(memTop))
    }

    private func name(of pid: Int32) -> String {
        if let n = names[pid] { return n }
        var buf = [CChar](repeating: 0, count: 256)
        let n = proc_name(pid, &buf, UInt32(buf.count)) > 0 ? StatsSys.cstr(buf) : "pid \(pid)"
        names[pid] = n
        return n
    }

    func reset() { prevCPU = [:]; nextCPU = [:]; prevDate = nil; denied = [:]; names = [:] }
}

// MARK: - GPU

enum GPUReader {
    static func read() -> StatsGPU? {
        var best: StatsGPU?
        StatsSys.forEachService("IOAccelerator") { svc in
            guard let perf = IORegistryEntryCreateCFProperty(svc, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
                  let util = StatsSys.number(perf["Device Utilization %"]) else { return }
            let mem = StatsSys.number(perf["In use system memory"]).map { UInt64(max(0, $0)) }
            let cand = StatsGPU(utilization: StatsMath.clampFraction(util / 100), memoryInUse: mem)
            if best == nil || cand.utilization > best!.utilization { best = cand }
        }
        return best
    }
}

// MARK: - Memory

enum MemoryReader {
    static func read(topMemory: [StatsProcess]) -> StatsMemory? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let page = UInt64(sysconf(_SC_PAGESIZE))
        let app = UInt64(stats.internal_page_count &- min(stats.internal_page_count, stats.purgeable_count)) * page
        let wired = UInt64(stats.wire_count) * page
        let compressed = UInt64(stats.compressor_page_count) * page
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        _ = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)
        let level = StatsSys.sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1
        let pressure = StatsMemoryPressure(rawValue: level) ?? (level >= 4 ? .critical : .normal)
        return StatsMemory(totalBytes: ProcessInfo.processInfo.physicalMemory, usedBytes: app + wired + compressed, appBytes: app,
                           wiredBytes: wired, compressedBytes: compressed, swapUsedBytes: swap.xsu_used, swapTotalBytes: swap.xsu_total,
                           pressure: pressure, topProcesses: topMemory)
    }
}

// MARK: - Disk

final class DiskReader {
    private var prev: (read: UInt64, write: UInt64, at: Date)?

    private static func volume(url: URL) -> StatsVolume? {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? url.resourceValues(forKeys: keys), let total = v.volumeTotalCapacity, total > 0 else { return nil }
        let free = v.volumeAvailableCapacityForImportantUsage ?? 0
        return StatsVolume(name: v.volumeName ?? url.lastPathComponent, path: url.path, totalBytes: UInt64(total), freeBytes: UInt64(max(0, free)))
    }

    /// Volumes and SMART change slowly and cost far more than the I/O counters. Free space refreshes on a slow cadence and on
    /// mount / unmount / rename events (`markVolumesDirty`); SMART practically never changes, so it is re-read on events or every 10 min.
    private var slow: (boot: StatsVolume, others: [StatsVolume], smart: String?, at: Date, smartAt: Date, light: Bool)?
    private var volumesDirty = true

    func markVolumesDirty() { volumesDirty = true }

    private func refreshSlow(now: Date, light: Bool) {
        guard let boot = Self.volume(url: URL(fileURLWithPath: "/")) else { slow = nil; return }
        if light { slow = (boot, [], nil, now, .distantPast, true); return } // alerts only need the boot volume's free space
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsLocalKey], options: [.skipHiddenVolumes]) ?? []
        let others = urls.filter { $0.path != "/" && (try? $0.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true }
            .compactMap(Self.volume(url:))
        var smart = slow?.smart
        var smartAt = slow?.smartAt ?? .distantPast
        if volumesDirty || now.timeIntervalSince(smartAt) >= 600 || slow?.light == true {
            smart = nil
            StatsSys.forEachService("IOBlockStorageDevice") { svc in
                if smart == nil, let s = IORegistryEntrySearchCFProperty(svc, kIOServicePlane, "SMART Status" as CFString, kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? String {
                    smart = s
                }
            }
            smartAt = now
        }
        slow = (boot, others, smart, now, smartAt, false)
    }

    func read(now: Date, volumeInterval: TimeInterval, light: Bool = false) -> StatsDisk? {
        if slow == nil || volumesDirty || now.timeIntervalSince(slow!.at) >= volumeInterval || (!light && slow!.light) {
            refreshSlow(now: now, light: light)
            volumesDirty = false
        }
        guard let slow else { return nil }
        if light { return StatsDisk(boot: slow.boot, others: [], readBps: 0, writeBps: 0, smartStatus: nil) }
        var r: UInt64 = 0, w: UInt64 = 0
        StatsSys.forEachService("IOBlockStorageDriver") { svc in
            // Only the Statistics key is needed; fetching it alone avoids copying the whole property tree.
            if let st = IORegistryEntryCreateCFProperty(svc, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] {
                r &+= UInt64(StatsSys.number(st["Bytes (Read)"]) ?? 0)
                w &+= UInt64(StatsSys.number(st["Bytes (Write)"]) ?? 0)
            }
        }
        var rb = 0.0, wb = 0.0
        if let p = prev {
            let dt = now.timeIntervalSince(p.at)
            rb = StatsMath.bytesPerSecond(delta: StatsMath.counterDelta(previous: p.read, current: r), seconds: dt)
            wb = StatsMath.bytesPerSecond(delta: StatsMath.counterDelta(previous: p.write, current: w), seconds: dt)
        }
        prev = (r, w, now)
        return StatsDisk(boot: slow.boot, others: slow.others, readBps: rb, writeBps: wb, smartStatus: slow.smart)
    }

    func reset() { prev = nil; slow = nil; volumesDirty = true }
}

// MARK: - Network

final class NetworkReader {
    private var prev: (rx: UInt64, tx: UInt64, at: Date, iface: String)?
    private var sessionRx: UInt64 = 0
    private var sessionTx: UInt64 = 0
    private var kindCache: [String: String] = [:]
    private let store = SCDynamicStoreCreate(nil, "vela.stats" as CFString, nil, nil)

    private func primaryInterface() -> String? {
        guard let store,
              let dict = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any] else { return nil }
        return dict["PrimaryInterface"] as? String
    }

    private func kind(of bsd: String) -> String {
        if let c = kindCache[bsd] { return c }
        var name = bsd
        if let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] {
            for i in all where (SCNetworkInterfaceGetBSDName(i) as String?) == bsd {
                name = (SCNetworkInterfaceGetLocalizedDisplayName(i) as String?) ?? bsd
            }
        }
        kindCache[bsd] = name
        return name
    }

    // Primary interface + local IP are cached: SCDynamicStore tells us when they change; `refreshInterval` is only a safety net.
    private var dirty = true
    private var cachedIface: String?
    private var cachedIP: String?
    private var refreshedAt: Date = .distantPast
    private var eventStore: SCDynamicStore?
    private var eventBox: Unmanaged<NetEventBox>?
    private final class NetEventBox { let fire: @Sendable () -> Void; init(_ f: @escaping @Sendable () -> Void) { fire = f } }

    func markDirty() { dirty = true }

    /// Event-driven interface / IP change notifications delivered on `queue`.
    func startEvents(queue: DispatchQueue, onChange: @escaping @Sendable () -> Void) {
        guard eventStore == nil else { return }
        let box = Unmanaged.passRetained(NetEventBox(onChange))
        var ctx = SCDynamicStoreContext(version: 0, info: box.toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: SCDynamicStoreCallBack = { _, _, info in
            guard let info else { return }
            Unmanaged<NetEventBox>.fromOpaque(info).takeUnretainedValue().fire()
        }
        guard let s = SCDynamicStoreCreate(nil, "vela.stats.events" as CFString, cb, &ctx) else { box.release(); return }
        SCDynamicStoreSetNotificationKeys(s, ["State:/Network/Global/IPv4"] as CFArray, ["State:/Network/Interface/.*/IPv4"] as CFArray)
        guard SCDynamicStoreSetDispatchQueue(s, queue) else { box.release(); return }
        eventStore = s; eventBox = box
    }

    func stopEvents() {
        if let s = eventStore { SCDynamicStoreSetDispatchQueue(s, nil) }
        eventStore = nil
        eventBox?.release(); eventBox = nil
    }

    func read(now: Date, refreshInterval: TimeInterval = 30) -> StatsNetwork? {
        var needIP = false
        if dirty || now.timeIntervalSince(refreshedAt) >= refreshInterval {
            let fresh = primaryInterface()
            if fresh != cachedIface { cachedIP = nil }
            cachedIface = fresh
            refreshedAt = now; dirty = false; needIP = true
        }
        guard let iface = cachedIface else { prev = nil; return nil }
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var rx: UInt64?, tx: UInt64?
        var ip: String? = needIP ? nil : cachedIP
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            defer { p = cur.pointee.ifa_next }
            guard String(cString: cur.pointee.ifa_name) == iface, let sa = cur.pointee.ifa_addr else { continue }
            if sa.pointee.sa_family == UInt8(AF_LINK), let data = cur.pointee.ifa_data {
                let d = data.assumingMemoryBound(to: if_data.self).pointee
                rx = UInt64(d.ifi_ibytes); tx = UInt64(d.ifi_obytes)
            } else if needIP || cachedIP == nil, sa.pointee.sa_family == UInt8(AF_INET), ip == nil {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 { ip = StatsSys.cstr(host) }
            }
        }
        guard let rx, let tx else { return nil }
        cachedIP = ip
        var down = 0.0, up = 0.0
        if let p = prev, p.iface == iface {
            // if_data byte counters are 32-bit: handle wrap.
            let dr = StatsMath.counterDelta(previous: p.rx, current: rx, bits: 32)
            let dt = StatsMath.counterDelta(previous: p.tx, current: tx, bits: 32)
            let secs = now.timeIntervalSince(p.at)
            down = StatsMath.bytesPerSecond(delta: dr, seconds: secs)
            up = StatsMath.bytesPerSecond(delta: dt, seconds: secs)
            sessionRx &+= dr; sessionTx &+= dt
        }
        prev = (rx, tx, now, iface)
        return StatsNetwork(interfaceName: iface, interfaceKind: kind(of: iface), localIP: ip, downBps: down, upBps: up,
                            sessionDownBytes: sessionRx, sessionUpBytes: sessionTx)
    }

    func reset() { prev = nil; dirty = true; cachedIface = nil; cachedIP = nil }
}

// MARK: - Battery & Bluetooth

enum BatteryReader {
    static func read() -> StatsBattery? {
        guard let p = StatsSys.firstServiceProperties("AppleSmartBattery"),
              (p["BatteryInstalled"] as? Bool) ?? true else { return nil }
        let ps = PowerMonitor.readCurrentPowerState() // reuse the existing IOPS reader for level / source
        let nested = p["BatteryData"] as? [String: Any]
        func value(_ k: String) -> Double? { StatsSys.number(p[k]) ?? StatsSys.number(nested?[k]) }
        let design = value("DesignCapacity")
        let rawMax = value("AppleRawMaxCapacity") ?? value("NominalChargeCapacity")
        var health: Int?
        if let design, design > 0, let rawMax, rawMax > 0 { health = Int((rawMax / design * 100).rounded()) }
        var minutes: Int?
        if let t = StatsSys.number(p["TimeRemaining"]), t > 0, t < 6000 { minutes = Int(t) }
        let adapter = (p["AdapterDetails"] as? [String: Any]).flatMap { StatsSys.number($0["Watts"]) }.map(Int.init)
        let temp = value("Temperature").map { $0 / 100 }
        return StatsBattery(percent: ps.batteryLevel, isCharging: ps.isCharging, onAC: ps.isPluggedIn, healthPercent: health,
                            cycleCount: StatsSys.number(p["CycleCount"]).map(Int.init), temperatureC: temp,
                            minutesRemaining: minutes, adapterWatts: adapter)
    }
}

enum BluetoothBatteryReader {
    /// Best effort: HID event services of Apple/third-party Bluetooth peripherals that expose `BatteryPercent`.
    static func read() -> [StatsBluetoothDevice] {
        var seen: [String: Int] = [:]
        for cls in ["AppleDeviceManagementHIDEventService", "IOBluetoothDevice"] {
            StatsSys.forEachService(cls) { svc in
                guard let p = StatsSys.properties(of: svc),
                      let pct = StatsSys.number(p["BatteryPercent"]), pct >= 0, pct <= 100 else { return }
                let name = (p["Product"] as? String) ?? (p["DeviceName"] as? String) ?? (p["Name"] as? String) ?? "Bluetooth device"
                seen[name] = Int(pct)
            }
        }
        return seen.map { StatsBluetoothDevice(name: $0.key, percent: $0.value) }.sorted { $0.name < $1.name }
    }
}

/// Public IP is opt-in and fetched on demand only (never polled). Uses a single plain-text endpoint, no identifiers sent.
public enum StatsPublicIP {
    public static func fetch() async -> String? {
        guard let url = URL(string: "https://api.ipify.org") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpShouldHandleCookies = false
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        guard let (data, resp) = try? await URLSession(configuration: cfg).data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let s = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              s.count <= 45, s.allSatisfy({ $0.isHexDigit || $0 == "." || $0 == ":" }) else { return nil }
        return s
    }
}

// MARK: - Vela's own usage

/// Vela + its Now Playing helper: CPU from `proc_pid_rusage` deltas, GPU from the IOAccelerator user-client
/// "AppUsage" counters (no privileges needed). Only sampled while the Stats tab shows the Vela card.
final class SelfUsageReader {
    private struct Counters { var cpu: UInt64, gpu: UInt64?, at: Date }
    private var prevApp: Counters?
    private var prevHelper: (pid: Int32, cpu: UInt64, at: Date)?
    private var timebase = mach_timebase_info_data_t()

    init() { mach_timebase_info(&timebase) }

    func reset() { prevApp = nil; prevHelper = nil }

    private func rusage(_ pid: Int32) -> rusage_info_current? {
        var ri = rusage_info_current()
        let ok = withUnsafeMutablePointer(to: &ri) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, $0) }
        }
        return ok == 0 ? ri : nil
    }

    private func nanos(_ t: UInt64) -> UInt64 { timebase.denom == 0 ? t : t &* UInt64(timebase.numer) / UInt64(timebase.denom) }

    /// Sum of `accumulatedGPUTime` (ns) over this process's Metal/GL user clients, nil when none are exposed.
    static func gpuNanos(pid: Int32) -> UInt64? {
        let tag = "pid \(pid),"
        var total: UInt64?
        StatsSys.forEachService("IOAccelerator") { svc in
            var it: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(svc, kIOServicePlane, &it) == KERN_SUCCESS else { return }
            defer { IOObjectRelease(it) }
            while case let c = IOIteratorNext(it), c != 0 {
                defer { IOObjectRelease(c) }
                guard let who = IORegistryEntryCreateCFProperty(c, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
                      who.hasPrefix(tag),
                      let usage = IORegistryEntryCreateCFProperty(c, "AppUsage" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [[String: Any]]
                else { continue }
                for u in usage { if let n = StatsSys.number(u["accumulatedGPUTime"]) { total = (total ?? 0) &+ UInt64(max(0, n)) } }
            }
        }
        return total
    }

    func read(now: Date) -> StatsSelfUsage? {
        let pid = getpid()
        guard let ri = rusage(pid) else { return nil }
        let cpu = nanos(ri.ri_user_time &+ ri.ri_system_time)
        let gpu = Self.gpuNanos(pid: pid)
        var info = proc_taskinfo()
        let threads = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size)) > 0 ? Int(info.pti_threadnum) : 0
        var cpuPct = 0.0, gpuPct: Double?
        if let p = prevApp, case let wall = now.timeIntervalSince(p.at), wall > 0 {
            cpuPct = StatsMath.nanosPercent(previous: p.cpu, current: cpu, wallSeconds: wall)
            if let g = gpu { gpuPct = StatsMath.nanosPercent(previous: p.gpu ?? g, current: g, wallSeconds: wall) }
        }
        prevApp = Counters(cpu: cpu, gpu: gpu, at: now)

        var helper: StatsSelfUsage.Proc?
        let hp = NowPlayingHelperPID.value
        if hp > 0, let h = rusage(hp) {
            let hc = nanos(h.ri_user_time &+ h.ri_system_time)
            var pct = 0.0
            if let p = prevHelper, p.pid == hp, case let wall = now.timeIntervalSince(p.at), wall > 0 {
                pct = StatsMath.nanosPercent(previous: p.cpu, current: hc, wallSeconds: wall)
            }
            prevHelper = (hp, hc, now)
            helper = .init(cpuPercent: pct, footprintBytes: h.ri_phys_footprint)
        } else { prevHelper = nil }
        return StatsSelfUsage(app: .init(cpuPercent: cpuPct, footprintBytes: ri.ri_phys_footprint), helper: helper,
                              gpuPercent: gpuPct, threads: threads)
    }
}

/// Pid of the Now Playing perl helper (0 = not running). Written on the main actor, read on the stats queue.
public enum NowPlayingHelperPID {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pid: Int32 = 0
    public static var value: Int32 { get { lock.lock(); defer { lock.unlock() }; return pid } }
    public static func set(_ v: Int32) { lock.lock(); pid = v; lock.unlock() }
}
