import SwiftUI
import VelaCore

/// Tiny filled line chart built from vector shapes. (A `Canvas` per sparkline cost ~100 MB of backing stores.)
private struct SparkShape: Shape {
    let values: [Double]
    let maxValue: Double?
    let closed: Bool

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard values.count > 1 else { return p }
        let top = max(maxValue ?? (values.max() ?? 1), 0.000_001)
        let step = rect.width / CGFloat(StatsHistory.capacity - 1)
        let startX = rect.width - step * CGFloat(values.count - 1)
        for (i, v) in values.enumerated() {
            let pt = CGPoint(x: startX + step * CGFloat(i), y: rect.height - CGFloat(min(1, max(0, v / top))) * (rect.height - 1) - 0.5)
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        if closed {
            p.addLine(to: CGPoint(x: rect.width, y: rect.height))
            p.addLine(to: CGPoint(x: startX, y: rect.height))
            p.closeSubpath()
        }
        return p
    }
}

private struct Sparkline: View {
    let values: [Double]
    var color: Color
    /// Fixed upper bound (e.g. 1 for fractions); nil autoscales to the data.
    var maxValue: Double?

    var body: some View {
        ZStack {
            SparkShape(values: values, maxValue: maxValue, closed: true).fill(color.opacity(0.18))
            SparkShape(values: values, maxValue: maxValue, closed: false)
                .stroke(color, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
        }
        .frame(height: 26)
        .accessibilityHidden(true)
    }
}

/// One row of a stats card, as plain data. `StatsCard` renders every module through the same views.
private enum StatBlock {
    case spark([Double], Color, Double?)
    case line(String, String, help: String? = nil)
    case procs([StatsProcess], bytes: Bool)
    case cores([Double], efficiency: [Bool], label: String)
    case bar(Double, Color)
    case volume(StatsVolume, Color)
    case detail(String)
    case device(StatsBluetoothDevice)
    case publicIP
    case note(String)
}

private struct StatsCardModel {
    var module: StatsModule
    var trailing: String?
    var tint: Color
    var blocks: [StatBlock]
}

private struct LineStyle: ViewModifier {
    var size: CGFloat = 10
    func body(content: Content) -> some View { content.font(.system(size: size)) }
}

private struct UsageBar: View {
    let fraction: Double
    let color: Color
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1))
                Capsule().fill(color).frame(width: geo.size.width * fraction)
            }
        }
        .frame(height: 3)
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
        .modifier(LineStyle())
    }
}

private struct PublicIPRow: View {
    let store: VelaStore
    var body: some View {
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
        .modifier(LineStyle())
    }
}

private struct StatBlockView: View {
    let block: StatBlock
    let store: VelaStore

    var body: some View {
        switch block {
        case let .spark(values, color, maxValue): Sparkline(values: values, color: color, maxValue: maxValue)
        case let .line(label, value, help):
            if let help { StatLine(label: label, value: value).help(help) } else { StatLine(label: label, value: value) }
        case let .procs(rows, bytes):
            VStack(spacing: 2) {
                ForEach(rows) { p in
                    HStack(spacing: 4) {
                        Text(p.name).lineLimit(1).truncationMode(.tail).foregroundStyle(.white.opacity(0.6))
                        Spacer(minLength: 4)
                        Text(bytes ? StatsFormat.bytes(p.value) : StatsFormat.percentValue(p.value)).monospacedDigit().foregroundStyle(.white.opacity(0.85))
                    }
                    .modifier(LineStyle(size: 9.5))
                }
            }
            .padding(.top, 2)
        case let .cores(values, efficiency, label):
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(values.enumerated()), id: \.offset) { i, v in
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 1.5).fill(Color.white.opacity(0.08))
                        RoundedRectangle(cornerRadius: 1.5).fill(efficiency[i] ? Color(hex: "#34D399") : Color(hex: "#60A5FA")).frame(height: max(1.5, 22 * v))
                    }
                    .frame(height: 22)
                }
            }
            .accessibilityHidden(true)
            .overlay(alignment: .topTrailing) {
                Text(label).font(.system(size: 8, weight: .semibold)).foregroundStyle(.white.opacity(0.35)).offset(y: -9)
            }
            .padding(.top, 8)
        case let .bar(f, color): UsageBar(fraction: f, color: color)
        case let .volume(v, color):
            VStack(alignment: .leading, spacing: 2) {
                StatLine(label: v.name, value: "\(StatsFormat.bytes(Double(v.freeBytes))) free of \(StatsFormat.bytes(Double(v.totalBytes)))")
                UsageBar(fraction: v.usedFraction, color: color)
            }
        case let .detail(text): Text(text).modifier(LineStyle()).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
        case let .device(d):
            HStack(spacing: 5) {
                Image(systemName: d.symbol).font(.system(size: 10)).foregroundStyle(d.level.color).frame(width: 14)
                Text(d.name).lineLimit(1).truncationMode(.tail).foregroundStyle(.white.opacity(0.85))
                Spacer(minLength: 4)
                Text("\(d.percent)%").font(.system(size: 10.5, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(d.level.color)
            }
            .modifier(LineStyle())
            .help("\(d.name): \(d.percent)%")
            .velaA11y(label: d.name, value: "\(d.percent) percent")
        case .publicIP: PublicIPRow(store: store)
        case let .note(text): Text(text).modifier(LineStyle()).foregroundStyle(.white.opacity(0.4))
        }
    }
}

private struct StatsCard: View {
    let model: StatsCardModel
    let store: VelaStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: model.module.symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(model.tint)
                Text(model.module.title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer(minLength: 4)
                if let trailing = model.trailing {
                    Text(trailing)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
            }
            ForEach(Array(model.blocks.enumerated()), id: \.offset) { StatBlockView(block: $0.element, store: store) }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75))
        .velaA11y(label: model.module.title, value: model.trailing, children: .contain)
    }
}

struct SystemStatsTabView: View {
    @Bindable var store: VelaStore
    @State private var showSettings = false
    @State private var dropTarget: StatsModule?
    /// Cards scrolled into view; only these are sampled (see `StatsCadence.modulesToSample`).
    @State private var visibleCards: Set<StatsModule> = []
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
                Text("All modules are off. Open settings to turn some on.").modifier(LineStyle()).foregroundStyle(.white.opacity(0.4))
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
        .onChange(of: showSettings) { _, on in
            visibleCards = []
            store.statsVisibleModules = on ? [] : nil
        }
        .onDisappear { visibleCards = []; store.statsVisibleModules = nil }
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
            .onScrollVisibilityChange(threshold: 0.05) { on in
                if on { visibleCards.insert(m) } else { visibleCards.remove(m) }
                store.statsVisibleModules = visibleCards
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

    private func card(for module: StatsModule) -> some View {
        StatsCard(model: model(for: module), store: store)
    }

    // MARK: Card models

    private func model(for module: StatsModule) -> StatsCardModel {
        var m = StatsCardModel(module: module, trailing: nil, tint: green, blocks: [])
        var rows: [StatBlock] = []
        func spark(_ r: RingBuffer<Double>, _ c: Color, max: Double? = nil) { rows.append(.spark(r.values, c, max)) }
        func line(_ l: String, _ v: String) { rows.append(.line(l, v)) }
        func bytes(_ v: UInt64) -> String { StatsFormat.bytes(Double(v)) }
        switch module {
        case .cpu:
            m.tint = blue
            if let c = snap?.cpu {
                m.trailing = StatsFormat.percent(c.total)
                spark(hist.cpu, blue, max: 1)
                line("User / System", "\(StatsFormat.percent(c.user)) / \(StatsFormat.percent(c.system))")
                var labels: [String] = []
                for cl in c.clusters { labels += Array(repeating: cl.label, count: cl.coreCount) }
                rows.append(.cores(c.perCore, efficiency: c.perCore.indices.map { $0 < labels.count && labels[$0] == "E" },
                                   label: c.clusters.map { "\($0.coreCount)\($0.label)" }.joined(separator: " + ")))
                if !c.topProcesses.isEmpty { rows.append(.procs(c.topProcesses, bytes: false)) }
            } else { rows = [.note("Not available")] }
        case .gpu:
            m.tint = Color(hex: "#C084FC")
            if let g = snap?.gpu {
                m.trailing = StatsFormat.percent(g.utilization)
                spark(hist.gpu, m.tint, max: 1)
                if let v = g.memoryInUse { line("GPU memory in use", bytes(v)) }
            } else { rows = [.note("Not available")] }
        case .memory:
            let p = snap?.memory?.pressure
            m.tint = p == .critical ? red : (p == .warning ? amber : green)
            if let x = snap?.memory {
                m.trailing = StatsFormat.percent(x.usedFraction)
                spark(hist.memory, m.tint, max: 1)
                line("Pressure", x.pressure.label)
                line("Used", "\(bytes(x.usedBytes)) of \(bytes(x.totalBytes))")
                line("App / Wired / Compressed", [x.appBytes, x.wiredBytes, x.compressedBytes].map(bytes).joined(separator: " / "))
                line("Swap", x.swapTotalBytes == 0 ? "None" : "\(bytes(x.swapUsedBytes)) of \(bytes(x.swapTotalBytes))")
                if !x.topProcesses.isEmpty { rows.append(.procs(x.topProcesses, bytes: true)) }
            } else { rows = [.note("Not available")] }
        case .disk:
            m.tint = Color(hex: "#FB923C")
            if let d = snap?.disk {
                m.trailing = StatsFormat.percent(d.boot.usedFraction) + " used"
                rows += ([d.boot] + d.others).map { .volume($0, level($0.usedFraction)) }
                let w = hist.diskWrite.values
                rows.append(.spark(hist.diskRead.values.enumerated().map { $0.element + (w.indices.contains($0.offset) ? w[$0.offset] : 0) }, m.tint, nil))
                line("Read / Write", "\(StatsFormat.bytesPerSecond(d.readBps)) / \(StatsFormat.bytesPerSecond(d.writeBps))")
                line("Health (SMART)", d.smartStatus ?? "Not exposed")
            } else { rows = [.note("Not available")] }
        case .network:
            m.tint = Color(hex: "#22D3EE")
            if let n = snap?.network {
                m.trailing = "↓\(StatsFormat.bytes(n.downBps))"
                spark(hist.netDown, m.tint)
                spark(hist.netUp, Color(hex: "#F472B6"))
                line("Down / Up", "\(StatsFormat.bytesPerSecond(n.downBps)) / \(StatsFormat.bytesPerSecond(n.upBps))")
                line("Session", "↓\(bytes(n.sessionDownBytes)) ↑\(bytes(n.sessionUpBytes))")
                line(n.interfaceKind, "\(n.interfaceName) · \(n.localIP ?? "no IP")")
                if store.statsSettings.publicIPEnabled { rows.append(.publicIP) }
            } else { rows = [.note("No active network")] }
        case .sensors:
            m.tint = red
            m.trailing = snap?.sensors?.cpuTemp.map { StatsFormat.temperature($0) }
            if let s = snap?.sensors, s.hasAnything {
                spark(hist.cpuTemp, red)
                for (l, t) in [("CPU", s.cpuTemp), ("GPU", s.gpuTemp), ("SoC", s.socTemp)] { if let t { line(l, StatsFormat.temperature(t)) } }
                if let p = s.systemPowerWatts { line("System power", StatsFormat.watts(p)) }
                if s.fanCount == 0 { line("Fans", "None (fanless)") }
                for f in s.fans { line("Fan \(f.index + 1)", StatsFormat.rpm(f.rpm)) }
            } else { rows = [.note("Not available on this Mac")] }
        case .battery:
            let pct = snap?.battery?.percent
            m.tint = pct.map { BatteryLevel(percent: $0).color } ?? green
            m.trailing = pct.map { "\($0)%" }
            if let b = snap?.battery {
                if let pct { rows.append(.bar(Double(min(pct, 100)) / 100, m.tint)) }
                let source = b.onAC ? (b.isCharging ? "AC · Charging" : "AC") : "Battery"
                line(source, b.minutesRemaining.map { "\(b.isCharging ? "Full in" : "Left") \(StatsFormat.minutes($0))" } ?? (b.adapterWatts.flatMap { b.onAC ? "\($0) W" : nil } ?? ""))
                let detail = [b.healthPercent.map { "Health \($0)%" }, b.cycleCount.map { "\($0) cycles" }, b.temperatureC.map { StatsFormat.temperature($0) }]
                    .compactMap { $0 }.joined(separator: " · ")
                if !detail.isEmpty { rows.append(.detail(detail)) }
            } else { rows = [.note("No battery")] }
        case .bluetooth:
            m.tint = blue
            if let list = snap?.bluetooth, !list.isEmpty {
                rows = StatsBluetoothDevice.headerSelection(list, limit: 8).map { .device($0) }
            } else { rows = [.note("No devices reporting battery")] }
        case .vela:
            m.tint = Color(hex: "#6EA8FF")
            if let u = snap?.selfUsage {
                m.trailing = StatsFormat.percentValue(u.totalCPUPercent)
                spark(hist.velaCPU, m.tint)
                line("CPU", StatsFormat.percentValue(u.app.cpuPercent))
                line("Memory", bytes(u.app.footprintBytes))
                rows.append(.line("GPU", u.gpuPercent.map { String(format: "%.1f%%", $0) } ?? "—",
                                  help: u.gpuPercent == nil ? "macOS does not expose GPU time for this process right now (Vela has no active GPU client)." : "Vela's GPU time as a share of one GPU."))
                line("Threads", "\(u.threads)")
                if let h = u.helper { line("Now Playing helper", "\(StatsFormat.percentValue(h.cpuPercent)) · \(bytes(h.footprintBytes))") }
            } else { rows = [.note("Not available")] }
        }
        m.blocks = rows
        return m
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
                HStack {
                    Text("Refresh").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    Picker("Refresh", selection: Binding(get: { store.statsSettings.refresh }, set: { store.statsSettings.refresh = $0 })) {
                        ForEach(StatsRefresh.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 120)
                }
                Text("How often CPU, memory and network update. Temperatures, fans and top processes always refresh slower.")
                    .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.4))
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
