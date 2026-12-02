import Foundation

/// Pure layout helpers for the Stats hub tab: card order, 2-column balancing, drag-reorder.
public enum StatsLayout {
    /// Glanceable compact cards first, then the heavy ones.
    public static let defaultOrder: [StatsModule] = [.bluetooth, .battery, .vela, .cpu, .memory, .gpu, .disk, .network, .sensors]

    /// Drops unknown / duplicate entries and appends any missing module in default order.
    public static func sanitize(_ raw: [String]) -> [StatsModule] {
        var out: [StatsModule] = []
        for m in raw.compactMap(StatsModule.init(rawValue:)) where !out.contains(m) { out.append(m) }
        return out + defaultOrder.filter { !out.contains($0) }
    }

    /// Greedy masonry: each card goes to the currently shorter column (ties to the left).
    public static func columns(order: [StatsModule], heights: [StatsModule: Double]) -> ([StatsModule], [StatsModule]) {
        var left: [StatsModule] = [], right: [StatsModule] = []
        var lh = 0.0, rh = 0.0
        for m in order {
            let h = heights[m] ?? 0
            if lh <= rh { left.append(m); lh += h } else { right.append(m); rh += h }
        }
        return (left, right)
    }

    /// Moves `module` onto `target`: lands before it when dragged upwards, after it when dragged downwards.
    public static func move(_ module: StatsModule, onto target: StatsModule, in order: [StatsModule]) -> [StatsModule] {
        guard module != target, let from = order.firstIndex(of: module), let to = order.firstIndex(of: target) else { return order }
        var o = order
        o.remove(at: from)
        o.insert(module, at: to)
        return o
    }

    /// Rough rendered card height from content counts (card chrome + rows + sparklines).
    public static func estimatedHeight(_ m: StatsModule, _ s: StatsSnapshot?, publicIP: Bool = false) -> Double {
        let chrome = 34.0, row = 18.0, spark = 34.0, proc = 14.0
        guard let s else { return chrome + row }
        switch m {
        case .cpu: return s.cpu.map { chrome + spark + row + 34 + Double($0.topProcesses.count) * proc } ?? chrome + row
        case .gpu: return s.gpu.map { chrome + spark + ($0.memoryInUse == nil ? 0 : row) } ?? chrome + row
        case .memory: return s.memory.map { chrome + spark + 5 * row + Double($0.topProcesses.count) * proc } ?? chrome + row
        case .disk: return s.disk.map { chrome + Double(1 + $0.others.count) * 24 + spark + 2 * 14 } ?? chrome + row
        case .network: return s.network == nil ? chrome + row : chrome + 2 * spark + 3 * 14 + (publicIP ? row : 0)
        case .sensors:
            guard let x = s.sensors, x.hasAnything else { return chrome + row }
            let lines = [x.cpuTemp, x.gpuTemp, x.socTemp, x.systemPowerWatts].compactMap { $0 }.count + max(x.fans.count, x.fanCount == 0 ? 1 : 0)
            return chrome + spark + Double(lines) * row
        case .battery: return s.battery == nil ? chrome + row : chrome + 2 * row + 8
        case .vela: return s.selfUsage.map { chrome + spark + Double(4 + ($0.helper == nil ? 0 : 1)) * row } ?? chrome + row
        case .bluetooth: return chrome - 8 + Double(max(1, s.bluetooth.count)) * 18
        }
    }
}

public enum BatteryLevel: Sendable, Equatable {
    case good, medium, low
    /// green > 50, yellow 20...50, red < 20
    public init(percent: Int) { self = percent > 50 ? .good : (percent >= 20 ? .medium : .low) }
}

public extension StatsBluetoothDevice {
    var level: BatteryLevel { BatteryLevel(percent: percent) }

    /// SF Symbol by device type, inferred from the product name.
    var symbol: String {
        let n = name.lowercased()
        if n.contains("airpods") { return n.contains("max") ? "airpodsmax" : (n.contains("pro") ? "airpodspro" : "airpods") }
        if n.contains("keyboard") { return "keyboard" }
        if n.contains("trackpad") { return "rectangle.and.hand.point.up.left" }
        if n.contains("mouse") { return "computermouse.fill" }
        if n.contains("headphone") || n.contains("beats") || n.contains("headset") || n.contains("buds") { return "headphones" }
        return "dot.radiowaves.left.and.right"
    }

    /// Header chips: lowest battery first, capped.
    static func headerSelection(_ devices: [StatsBluetoothDevice], limit: Int = 3) -> [StatsBluetoothDevice] {
        Array(devices.sorted { $0.percent != $1.percent ? $0.percent < $1.percent : $0.name < $1.name }.prefix(limit))
    }
}
