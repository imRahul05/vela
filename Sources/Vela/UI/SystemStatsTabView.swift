import SwiftUI
import VelaCore

/// Tiny filled line chart drawn with Canvas (no Swift Charts dependency).
private struct Sparkline: View {
    let values: [Double]
    var color: Color
    /// Fixed upper bound (e.g. 1 for fractions); nil autoscales to the data.
    var maxValue: Double?

    var body: some View {
        Canvas { ctx, size in
            guard values.count > 1 else { return }
            let top = max(maxValue ?? (values.max() ?? 1), 0.000_001)
            let step = size.width / CGFloat(StatsHistory.capacity - 1)
            let startX = size.width - step * CGFloat(values.count - 1)
            var line = Path()
            for (i, v) in values.enumerated() {
                let p = CGPoint(x: startX + step * CGFloat(i), y: size.height - CGFloat(min(1, max(0, v / top))) * (size.height - 1) - 0.5)
                i == 0 ? line.move(to: p) : line.addLine(to: p)
            }
            var fill = line
            fill.addLine(to: CGPoint(x: size.width, y: size.height))
            fill.addLine(to: CGPoint(x: startX, y: size.height))
            fill.closeSubpath()
            ctx.fill(fill, with: .color(color.opacity(0.18)))
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
        }
        .frame(height: 26)
        .accessibilityHidden(true)
    }
}

private struct StatsCard<Content: View>: View {
    let module: StatsModule
    var trailing: String?
    var tint: Color = Color(hex: "#34D399")
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: module.symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
                Text(module.title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer(minLength: 4)
                if let trailing {
                    Text(trailing)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
            }
            content
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75))
        .velaA11y(label: module.title, value: trailing, children: .contain)
    }
}

private struct StatLine: View {
    let label: String
    let value: String
    var body: some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.white.opacity(0.5))
            Spacer(minLength: 4)
            Text(value).foregroundStyle(.white.opacity(0.85)).monospacedDigit().lineLimit(1)
        }
        .font(.system(size: 10))
    }
}

private struct ProcessList: View {
    let rows: [StatsProcess]
    let format: (Double) -> String
    var body: some View {
        VStack(spacing: 2) {
            ForEach(rows) { p in
                HStack(spacing: 4) {
                    Text(p.name).lineLimit(1).truncationMode(.tail).foregroundStyle(.white.opacity(0.6))
                    Spacer(minLength: 4)
                    Text(format(p.value)).monospacedDigit().foregroundStyle(.white.opacity(0.85))
                }
                .font(.system(size: 9.5))
            }
        }
        .padding(.top, 2)
    }
}

private struct UnavailableNote: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
    }
}

struct SystemStatsTabView: View {
    @Bindable var store: VelaStore
    @State private var showSettings = false
    @State private var dropTarget: StatsModule?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var snap: StatsSnapshot? { store.systemStats }
    private var hist: StatsHistory { snap?.history ?? StatsHistory() }
    private var enabled: Set<StatsModule> { store.statsSettings.enabledModules }

    private let green = Color(hex: "#34D399"), amber = Color(hex: "#FBBF24"), red = Color(hex: "#F87171"), blue = Color(hex: "#60A5FA")

    private func level(_ f: Double) -> Color { f > 0.85 ? red : (f > 0.6 ? amber : green) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if showSettings {
                settingsPanel
            } else if enabled.isEmpty {
                UnavailableNote(text: "All modules are off. Open settings to turn some on.")
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
            } else if snap == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 28)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    let cols = columns
                    HStack(alignment: .top, spacing: 8) {
                        VStack(spacing: 8) { ForEach(cols.0, id: \.self) { reorderable($0) } }
                        VStack(spacing: 8) { ForEach(cols.1, id: \.self) { reorderable($0) } }
                    }
                }
            }
        }
    }

    /// Height-balanced masonry split of the enabled cards in the user's order.
    private var columns: ([StatsModule], [StatsModule]) {
        let order = store.statsSettings.order.filter { enabled.contains($0) }
        let heights = Dictionary(uniqueKeysWithValues: order.map {
            ($0, StatsLayout.estimatedHeight($0, snap, publicIP: store.statsSettings.publicIPEnabled))
        })
        return StatsLayout.columns(order: order, heights: heights)
    }

    /// Card with drag-to-reorder: dropping onto another card moves it there; an accent outline marks the drop target.
    private func reorderable(_ m: StatsModule) -> some View {
        let order = store.statsSettings.order
        return card(for: m)
            .draggable(m.rawValue)
            .dropDestination(for: String.self) { items, _ in
                dropTarget = nil
                guard let raw = items.first, let dragged = StatsModule(rawValue: raw) else { return false }
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                    store.statsSettings.order = StatsLayout.move(dragged, onto: m, in: order)
                }
                return true
            } isTargeted: { on in
                if on { dropTarget = m } else if dropTarget == m { dropTarget = nil }
            }
            .overlay {
                if dropTarget == m {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(hex: "#6EA8FF"), lineWidth: 1.5)
                        .background(Color(hex: "#6EA8FF").opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .allowsHitTesting(false)
                }
            }
    }

    private var header: some View {
        HStack {
            Text(thermalText)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
            Spacer()
            Button { withAnimation(.snappy(duration: 0.18)) { showSettings.toggle() } } label: {
                Image(systemName: showSettings ? "xmark" : "slider.horizontal.3")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(showSettings ? Color(hex: "#6EA8FF") : .white.opacity(0.75))
                    .frame(width: 26, height: 22)
                    .background(showSettings ? Color(hex: "#6EA8FF").opacity(0.2) : Color.white.opacity(0.08), in: Capsule())
            }
            .buttonStyle(.plain)
            .velaA11y(label: "Stats settings", value: showSettings ? "Open" : "Closed", button: true)
        }
    }

    private var thermalText: String {
        switch snap?.thermal ?? 0 {
        case 1: return "Thermal state: Fair"
        case 2: return "Thermal state: Serious"
        case 3: return "Thermal state: Critical"
        default: return "Thermal state: Nominal"
        }
    }

    @ViewBuilder
    private func card(for module: StatsModule) -> some View {
        switch module {
        case .cpu: cpuCard
        case .gpu: gpuCard
        case .memory: memoryCard
        case .disk: diskCard
        case .network: networkCard
        case .sensors: sensorsCard
        case .battery: batteryCard
        case .bluetooth: bluetoothCard
        case .vela: velaCard
        }
    }

    // MARK: Cards

    private var cpuCard: some View {
        StatsCard(module: .cpu, trailing: snap?.cpu.map { StatsFormat.percent($0.total) }, tint: blue) {
            if let c = snap?.cpu {
                Sparkline(values: hist.cpu.values, color: blue, maxValue: 1)
                StatLine(label: "User / System", value: "\(StatsFormat.percent(c.user)) / \(StatsFormat.percent(c.system))")
                coreBars(c)
                if !c.topProcesses.isEmpty { ProcessList(rows: c.topProcesses, format: StatsFormat.percentValue) }
            } else { UnavailableNote(text: "Not available") }
        }
    }

    private func coreBars(_ c: StatsCPU) -> some View {
        var labels: [String] = []
        for cl in c.clusters { labels += Array(repeating: cl.label, count: cl.coreCount) }
        return HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(c.perCore.enumerated()), id: \.offset) { i, v in
                let isEfficiency = i < labels.count && labels[i] == "E"
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 1.5).fill(Color.white.opacity(0.08))
                    RoundedRectangle(cornerRadius: 1.5).fill(isEfficiency ? green : blue).frame(height: max(1.5, 22 * v))
                }
                .frame(height: 22)
            }
        }
        .accessibilityHidden(true)
        .overlay(alignment: .topTrailing) {
            Text(c.clusters.map { "\($0.coreCount)\($0.label)" }.joined(separator: " + "))
                .font(.system(size: 8, weight: .semibold)).foregroundStyle(.white.opacity(0.35)).offset(y: -9)
        }
        .padding(.top, 8)
    }

    private var gpuCard: some View {
        StatsCard(module: .gpu, trailing: snap?.gpu.map { StatsFormat.percent($0.utilization) }, tint: Color(hex: "#C084FC")) {
            if let g = snap?.gpu {
                Sparkline(values: hist.gpu.values, color: Color(hex: "#C084FC"), maxValue: 1)
                if let m = g.memoryInUse { StatLine(label: "GPU memory in use", value: StatsFormat.bytes(Double(m))) }
            } else { UnavailableNote(text: "Not available") }
        }
    }

    private var memoryCard: some View {
        let pressureColor: Color = snap?.memory?.pressure == .critical ? red : (snap?.memory?.pressure == .warning ? amber : green)
        return StatsCard(module: .memory, trailing: snap?.memory.map { StatsFormat.percent($0.usedFraction) }, tint: pressureColor) {
            if let m = snap?.memory {
                Sparkline(values: hist.memory.values, color: pressureColor, maxValue: 1)
                StatLine(label: "Pressure", value: m.pressure.label)
                StatLine(label: "Used", value: "\(StatsFormat.bytes(Double(m.usedBytes))) of \(StatsFormat.bytes(Double(m.totalBytes)))")
                StatLine(label: "App / Wired / Compressed",
                         value: [m.appBytes, m.wiredBytes, m.compressedBytes].map { StatsFormat.bytes(Double($0)) }.joined(separator: " / "))
                StatLine(label: "Swap", value: m.swapTotalBytes == 0 ? "None" : "\(StatsFormat.bytes(Double(m.swapUsedBytes))) of \(StatsFormat.bytes(Double(m.swapTotalBytes)))")
                if !m.topProcesses.isEmpty { ProcessList(rows: m.topProcesses) { StatsFormat.bytes($0) } }
            } else { UnavailableNote(text: "Not available") }
        }
    }

    private func volumeRow(_ v: StatsVolume) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            StatLine(label: v.name, value: "\(StatsFormat.bytes(Double(v.freeBytes))) free of \(StatsFormat.bytes(Double(v.totalBytes)))")
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(level(v.usedFraction)).frame(width: geo.size.width * v.usedFraction)
                }
            }
            .frame(height: 3)
        }
    }

    private var diskCard: some View {
        StatsCard(module: .disk, trailing: snap?.disk.map { StatsFormat.percent($0.boot.usedFraction) + " used" }, tint: Color(hex: "#FB923C")) {
            if let d = snap?.disk {
                volumeRow(d.boot)
                ForEach(d.others) { volumeRow($0) }
                Sparkline(values: hist.diskRead.values.enumerated().map { $0.element + (hist.diskWrite.values.indices.contains($0.offset) ? hist.diskWrite.values[$0.offset] : 0) },
                          color: Color(hex: "#FB923C"))
                StatLine(label: "Read / Write", value: "\(StatsFormat.bytesPerSecond(d.readBps)) / \(StatsFormat.bytesPerSecond(d.writeBps))")
                StatLine(label: "Health (SMART)", value: d.smartStatus ?? "Not exposed")
            } else { UnavailableNote(text: "Not available") }
        }
    }

    private var networkCard: some View {
        StatsCard(module: .network, trailing: snap?.network.map { "↓\(StatsFormat.bytes($0.downBps))" }, tint: Color(hex: "#22D3EE")) {
            if let n = snap?.network {
                Sparkline(values: hist.netDown.values, color: Color(hex: "#22D3EE"))
                Sparkline(values: hist.netUp.values, color: Color(hex: "#F472B6"))
                StatLine(label: "Down / Up", value: "\(StatsFormat.bytesPerSecond(n.downBps)) / \(StatsFormat.bytesPerSecond(n.upBps))")
                StatLine(label: "Session", value: "↓\(StatsFormat.bytes(Double(n.sessionDownBytes))) ↑\(StatsFormat.bytes(Double(n.sessionUpBytes)))")
                StatLine(label: n.interfaceKind, value: "\(n.interfaceName) · \(n.localIP ?? "no IP")")
                if store.statsSettings.publicIPEnabled { publicIPRow }
            } else { UnavailableNote(text: "No active network") }
        }
    }

    private var publicIPRow: some View {
        HStack(spacing: 4) {
            Text("Public IP").foregroundStyle(.white.opacity(0.5))
            Spacer(minLength: 4)
            if let ip = store.publicIP {
                Text(ip).foregroundStyle(.white.opacity(0.85)).monospacedDigit().textSelection(.enabled)
            } else {
                Button(store.isFetchingPublicIP ? "Looking up…" : "Show") { Task { await store.fetchPublicIP() } }
                    .buttonStyle(.plain).foregroundStyle(Color(hex: "#22D3EE")).disabled(store.isFetchingPublicIP)
            }
        }
        .font(.system(size: 10))
    }

    private var sensorsCard: some View {
        StatsCard(module: .sensors, trailing: snap?.sensors?.cpuTemp.map { StatsFormat.temperature($0) }, tint: red) {
            if let s = snap?.sensors, s.hasAnything {
                Sparkline(values: hist.cpuTemp.values, color: red)
                if let t = s.cpuTemp { StatLine(label: "CPU", value: StatsFormat.temperature(t)) }
                if let t = s.gpuTemp { StatLine(label: "GPU", value: StatsFormat.temperature(t)) }
                if let t = s.socTemp { StatLine(label: "SoC", value: StatsFormat.temperature(t)) }
                if let p = s.systemPowerWatts { StatLine(label: "System power", value: StatsFormat.watts(p)) }
                if s.fanCount == 0 { StatLine(label: "Fans", value: "None (fanless)") }
                ForEach(s.fans, id: \.index) { f in StatLine(label: "Fan \(f.index + 1)", value: StatsFormat.rpm(f.rpm)) }
            } else { UnavailableNote(text: "Not available on this Mac") }
        }
    }

    private var batteryCard: some View {
        let pct = snap?.battery?.percent
        let tint = pct.map { BatteryLevel(percent: $0).color } ?? green
        return StatsCard(module: .battery, trailing: pct.map { "\($0)%" }, tint: tint) {
            if let b = snap?.battery {
                if let pct {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.1))
                            Capsule().fill(tint).frame(width: geo.size.width * Double(min(pct, 100)) / 100)
                        }
                    }
                    .frame(height: 3)
                }
                let source = b.onAC ? (b.isCharging ? "AC · Charging" : "AC") : "Battery"
                StatLine(label: source, value: b.minutesRemaining.map { "\(b.isCharging ? "Full in" : "Left") \(StatsFormat.minutes($0))" } ?? (b.adapterWatts.flatMap { b.onAC ? "\($0) W" : nil } ?? ""))
                let detail = [b.healthPercent.map { "Health \($0)%" }, b.cycleCount.map { "\($0) cycles" }, b.temperatureC.map { StatsFormat.temperature($0) }]
                    .compactMap { $0 }.joined(separator: " · ")
                if !detail.isEmpty { Text(detail).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5)).lineLimit(1) }
            } else { UnavailableNote(text: "No battery") }
        }
    }

    private var bluetoothCard: some View {
        StatsCard(module: .bluetooth, tint: blue) {
            if let list = snap?.bluetooth, !list.isEmpty {
                ForEach(StatsBluetoothDevice.headerSelection(list, limit: 8)) { d in
                    HStack(spacing: 5) {
                        Image(systemName: d.symbol).font(.system(size: 10)).foregroundStyle(d.level.color).frame(width: 14)
                        Text(d.name).lineLimit(1).truncationMode(.tail).foregroundStyle(.white.opacity(0.85))
                        Spacer(minLength: 4)
                        Text("\(d.percent)%").font(.system(size: 10.5, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(d.level.color)
                    }
                    .font(.system(size: 10))
                    .help("\(d.name): \(d.percent)%")
                    .velaA11y(label: d.name, value: "\(d.percent) percent")
                }
            } else { UnavailableNote(text: "No devices reporting battery") }
        }
    }

    private var velaCard: some View {
        let tint = Color(hex: "#6EA8FF")
        return StatsCard(module: .vela, trailing: snap?.selfUsage.map { StatsFormat.percentValue($0.totalCPUPercent) }, tint: tint) {
            if let u = snap?.selfUsage {
                Sparkline(values: hist.velaCPU.values, color: tint)
                StatLine(label: "CPU", value: StatsFormat.percentValue(u.app.cpuPercent))
                StatLine(label: "Memory", value: StatsFormat.bytes(Double(u.app.footprintBytes)))
                StatLine(label: "GPU", value: u.gpuPercent.map { String(format: "%.1f%%", $0) } ?? "—")
                    .help(u.gpuPercent == nil ? "macOS does not expose GPU time for this process right now (Vela has no active GPU client)." : "Vela's GPU time as a share of one GPU.")
                StatLine(label: "Threads", value: "\(u.threads)")
                if let h = u.helper {
                    StatLine(label: "Now Playing helper", value: "\(StatsFormat.percentValue(h.cpuPercent)) · \(StatsFormat.bytes(Double(h.footprintBytes)))")
                }
            } else { UnavailableNote(text: "Not available") }
        }
    }

    // MARK: Settings

    private var settingsPanel: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 8) {
                Text("MODULES").font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.4))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(StatsModule.allCases) { m in
                        Toggle(isOn: Binding(
                            get: { enabled.contains(m) },
                            set: { on in
                                var s = store.statsSettings
                                if on { s.enabledModules.insert(m) } else { s.enabledModules.remove(m) }
                                store.statsSettings = s
                            })) {
                            Label(m.title, systemImage: m.symbol).font(.system(size: 10.5))
                        }
                        .toggleStyle(.switch).controlSize(.mini)
                    }
                }
                HStack {
                    Text("Drag cards in the Stats tab to reorder them.").font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.4))
                    Spacer()
                    Button("Reset layout") { store.statsSettings.order = StatsLayout.defaultOrder }
                        .buttonStyle(.plain).font(.system(size: 10, weight: .semibold)).foregroundStyle(Color(hex: "#6EA8FF"))
                        .disabled(store.statsSettings.order == StatsLayout.defaultOrder)
                        .opacity(store.statsSettings.order == StatsLayout.defaultOrder ? 0.4 : 1)
                }
                Divider().overlay(Color.white.opacity(0.1))
                settingToggle("Show one metric in the collapsed notch", on: \.miniIndicatorEnabled)
                if store.statsSettings.miniIndicatorEnabled {
                    Picker("Metric", selection: Binding(get: { store.statsSettings.miniMetric }, set: { store.statsSettings.miniMetric = $0 })) {
                        ForEach(StatsMiniMetric.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small)
                }
                settingToggle("Alert on overheating, critical memory or full disk", on: \.alertsEnabled)
                settingToggle("Allow looking up my public IP", on: \.publicIPEnabled)
                Text("Public IP is off by default for privacy. When on, it is fetched only when you tap Show (one request to api.ipify.org) and never polled.")
                    .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.4))
            }
            .padding(.top, 2)
        }
    }

    private func settingToggle(_ title: String, on keyPath: WritableKeyPath<StatsSettings, Bool>) -> some View {
        Toggle(isOn: Binding(get: { store.statsSettings[keyPath: keyPath] }, set: { store.statsSettings[keyPath: keyPath] = $0 })) {
            Text(title).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.85))
        }
        .toggleStyle(.switch).controlSize(.mini)
    }
}
