import AppKit
import SwiftUI
import VelaCore

/// Dedicated, modern 2026 macOS Storage & Cleaner Inspector window (`800 × 620`).
/// Pairs Vela's animated bot identity with semantic storage heat-coloring, proportional size bars,
/// plain-English impact guidance, and an interactive on-device Vela Q&A bar with native Dictation.
@MainActor
public final class CleanerWindowController {
    private let store: VelaStore
    private var window: NSWindow?

    public init(store: VelaStore) {
        self.store = store
    }

    public func show() {
        store.collapse()

        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            if store.cleanerResults.isEmpty && !store.isScanningCleaner {
                Task { await store.runCleanerScan() }
            }
            return
        }

        let contentView = CleanerInspectorView(store: store)
        let hosting = NSHostingView(rootView: contentView)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 620),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Vela Storage & Cleaner"
        win.titlebarAppearsTransparent = true
        win.minSize = NSSize(width: 720, height: 540)
        win.backgroundColor = NSColor(calibratedRed: 0.055, green: 0.06, blue: 0.075, alpha: 1.0)
        win.appearance = NSAppearance(named: .darkAqua)
        win.center()
        win.contentView = hosting
        win.isReleasedWhenClosed = false
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.window = win

        if store.cleanerResults.isEmpty && !store.isScanningCleaner {
            Task { await store.runCleanerScan() }
        }
    }
}

// MARK: - Native SF Mono Typography & Semantic Storage Colors

private enum VelaFont {
    static func regular(_ size: CGFloat) -> Font {
        .system(size: size, weight: .regular, design: .monospaced)
    }

    static func medium(_ size: CGFloat) -> Font {
        .system(size: size, weight: .medium, design: .monospaced)
    }
}

private enum StorageHeat {
    static func diskColor(usedFraction: Double) -> Color {
        if usedFraction >= 0.85 { return Color(hex: "#F87171") } // Red: tight storage
        if usedFraction >= 0.70 { return Color(hex: "#FBBF24") } // Amber: moderate
        return Color(hex: "#38BDF8")                             // Sky: healthy
    }

    static func sizeColor(bytes: Int64) -> Color {
        let oneGB: Int64 = 1_000_000_000
        let twoHundredMB: Int64 = 200_000_000
        if bytes >= oneGB { return Color(hex: "#F87171") }       // 1 GB+: coral red
        if bytes >= twoHundredMB { return Color(hex: "#FBBF24") } // 200 MB–1 GB: amber
        return Color(hex: "#7DD3FC")                             // < 200 MB: cool sky
    }

    static func diskHealthLabel(usedFraction: Double) -> (text: String, color: Color) {
        if usedFraction >= 0.85 { return ("Storage Almost Full", Color(hex: "#F87171")) }
        if usedFraction >= 0.70 { return ("Getting Busy", Color(hex: "#FBBF24")) }
        return ("Healthy", Color(hex: "#34D399"))
    }
}

// MARK: - Main Inspector View

private enum CleanerViewMode: String, CaseIterable, Identifiable {
    case heatmap = "Heatmap"
    case details = "Details"
    var id: String { rawValue }
}

private struct CleanerInspectorView: View {
    @Bindable var store: VelaStore
    @State private var viewMode: CleanerViewMode = .heatmap
    @State private var selectedCategoryId: String?
    @State private var showingCleanConfirmation = false
    @FocusState private var isQuestionFocused: Bool

    private let quickQuestions = [
        "Will my passwords be deleted?",
        "What happens to App Caches?",
        "What is safest to clean first?"
    ]

    private var activeCategory: CleanerScanItem? {
        let all = store.allInspectableCategories
        if let id = selectedCategoryId, let match = all.first(where: { $0.id == id }) {
            return match
        }
        return all.first
    }

    private var botStatus: AgentStatus {
        if store.isScanningCleaner || store.isAnsweringCleanerQuestion || store.isCleaning {
            return .working
        }
        if store.cleanerAnswer != nil || store.lastCleanReport != nil {
            return .done
        }
        return .idle
    }

    var body: some View {
        ZStack {
            // Subtle modern ambient top-radial glow
            LinearGradient(
                colors: [
                    Color(hex: "#0F131C"),
                    Color(hex: "#090B10")
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                topStorageHeader
                    .padding(.horizontal, 22)
                    .padding(.top, 16)
                    .padding(.bottom, 14)

                Divider().overlay(Color.white.opacity(0.07))

                velaAdvisorPanel
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .background(Color.white.opacity(0.02))
                    .overlay(alignment: .bottom) {
                        Divider().overlay(Color.white.opacity(0.07))
                    }

                // Main Content: Finviz-Style Heatmap OR Two-Pane File Details
                if store.isScanningCleaner && store.allInspectableCategories.isEmpty {
                    VStack(spacing: 14) {
                        NotchBotDoodleView(status: .working, accentHex: "#38BDF8")
                            .scaleEffect(1.35)
                        Text("Vela is analyzing your Mac storage…")
                            .font(VelaFont.medium(13.5))
                            .foregroundStyle(.white.opacity(0.9))
                        Text("Inspecting caches, logs, and personal folders safely (read-only).")
                            .font(VelaFont.regular(11.5))
                            .foregroundStyle(.white.opacity(0.48))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if store.allInspectableCategories.isEmpty {
                    VStack(spacing: 10) {
                        NotchBotDoodleView(status: .done, accentHex: "#34D399")
                            .scaleEffect(1.3)
                        Text("Your Mac looks spotless")
                            .font(VelaFont.medium(14.5))
                            .foregroundStyle(.white)
                        Text("No notable caches, logs, or large folders were found.")
                            .font(VelaFont.regular(11.5))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewMode == .heatmap {
                    VStack(spacing: 8) {
                        // Legend bar
                        HStack(spacing: 14) {
                            HeatmapLegendDot(color: Color(hex: "#10B981"), label: "Safe to Clean")
                            HeatmapLegendDot(color: Color(hex: "#DC2626"), label: "Large Folder (≥ 2 GB)")
                            HeatmapLegendDot(color: Color(hex: "#D97706"), label: "Medium (300 MB–2 GB)")
                            HeatmapLegendDot(color: Color(hex: "#3B82F6"), label: "Smaller")
                            Spacer()
                            Text("Click any block to inspect files")
                                .font(VelaFont.regular(9.5))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        .padding(.horizontal, 22)
                        .padding(.top, 10)

                        StorageTreemapView(nodes: store.spaceMapNodes) { node in
                            if let catId = node.linkedCategoryId {
                                selectedCategoryId = catId
                                withAnimation(.snappy(duration: 0.2)) {
                                    viewMode = .details
                                }
                            } else {
                                NSWorkspace.shared.open(node.url)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 12)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack(spacing: 0) {
                        // Left Sidebar: Safe Caches + Personal Folders
                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVStack(spacing: 6) {
                                ForEach(store.allInspectableCategories) { item in
                                    CategorySidebarRow(
                                        item: item,
                                        totalReclaimable: max(1, store.allInspectableCategories.reduce(0) { $0 + $1.totalBytes }),
                                        isActive: activeCategory?.id == item.id,
                                        isChecked: store.isCategoryFullySelected(item),
                                        onSelectRow: { selectedCategoryId = item.id },
                                        onToggleCheck: { store.toggleCategorySelection(item) }
                                    )
                                }
                            }
                            .padding(14)
                        }
                        .frame(width: 274)
                        .background(Color.white.opacity(0.015))

                        Divider().overlay(Color.white.opacity(0.07))

                        // Right Detail Pane: Impact Card + Proportional File Bars
                        if let category = activeCategory {
                            categoryDetailPane(category)
                        }
                    }
                }

                Divider().overlay(Color.white.opacity(0.07))

                footerBar
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
            }
        }
        .frame(minWidth: 720, minHeight: 540)
        .onAppear {
            store.refreshVelaFootprint()
        }
        .alert("Move Selected Items to Trash?", isPresented: $showingCleanConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Move to Trash", role: .destructive) {
                Task { await store.cleanSelectedItems() }
            }
        } message: {
            Text("Vela will move \(store.selectedCleanerEntryURLs.count) items (\(CleanerService.formatBytes(store.selectedCleanerBytes))) to your macOS Trash. Nothing is permanently deleted—you can restore any item from Trash at any time.")
        }
    }

    // MARK: - Top Storage Header (2026 Bento Stats + Semantic Health)
    private var topStorageHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                NotchBotDoodleView(status: botStatus, accentHex: "#38BDF8")

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("Vela Storage")
                            .font(VelaFont.medium(15.5))
                            .tracking(-0.3)
                            .foregroundStyle(.white)

                        if let disk = store.diskSpace {
                            let health = StorageHeat.diskHealthLabel(usedFraction: disk.usedFraction)
                            Text(health.text)
                                .font(VelaFont.medium(9.5))
                                .foregroundStyle(health.color)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(health.color.opacity(0.14), in: Capsule())
                        }
                    }

                    if let fp = store.velaFootprint {
                        Text("Vela footprint: \(CleanerService.formatBytes(fp.totalDiskBytes)) disk · \(CleanerService.formatBytes(Int64(fp.memoryBytes))) RAM")
                            .font(VelaFont.regular(10.5))
                            .foregroundStyle(.white.opacity(0.46))
                    }
                }

                Spacer()

                // Heatmap | Details Switcher
                HStack(spacing: 3) {
                    ForEach(CleanerViewMode.allCases) { mode in
                        let active = viewMode == mode
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                viewMode = mode
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: mode == .heatmap ? "square.grid.2x2" : "list.bullet.indent")
                                    .font(.system(size: 10))
                                Text(mode.rawValue)
                                    .font(VelaFont.medium(10.5))
                            }
                            .foregroundStyle(active ? .black : .white.opacity(0.68))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(active ? Color.white : Color.clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(Color.white.opacity(0.07), in: Capsule())

                // Add Custom Folder via macOS NSOpenPanel
                Button {
                    pickCustomFolder()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 10.5))
                        Text("Folder")
                            .font(VelaFont.medium(10.5))
                    }
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.08), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .help("Scan any additional folder or drive on your Mac")

                Button {
                    Task { await store.runCleanerScan() }
                } label: {
                    HStack(spacing: 5) {
                        if store.isScanningCleaner {
                            ProgressView().controlSize(.mini).tint(.white)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        Text(store.isScanningCleaner ? "Scanning…" : "Re-Scan")
                            .font(VelaFont.medium(11))
                    }
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.08), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .disabled(store.isScanningCleaner || store.isCleaning)
            }

            if let disk = store.diskSpace {
                let usageTint = StorageHeat.diskColor(usedFraction: disk.usedFraction)

                HStack(spacing: 8) {
                    StorageStatCard(label: "Total Mac", value: CleanerService.formatBytes(disk.totalBytes), tint: .white.opacity(0.92), accent: Color.white.opacity(0.25))
                    StorageStatCard(label: "Used (\(Int(round(disk.usedFraction * 100)))%)", value: CleanerService.formatBytes(disk.usedBytes), tint: usageTint, accent: usageTint)
                    StorageStatCard(label: "Free", value: CleanerService.formatBytes(disk.availableBytes), tint: .white.opacity(0.92), accent: Color(hex: "#38BDF8"))
                    StorageStatCard(label: "Reclaimable", value: CleanerService.formatBytes(store.totalReclaimableBytes), tint: Color(hex: "#34D399"), accent: Color(hex: "#34D399"))
                }

                // Multi-segment semantic storage bar
                GeometryReader { geo in
                    let usedW = max(8, geo.size.width * disk.usedFraction)
                    let reclaimFraction = min(disk.usedFraction, Double(store.totalReclaimableBytes) / Double(disk.totalBytes))
                    let reclaimW = max(store.totalReclaimableBytes > 0 ? 5 : 0, geo.size.width * reclaimFraction)

                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.07))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [usageTint.opacity(0.65), usageTint],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: usedW)
                        if reclaimW > 0 {
                            Capsule()
                                .fill(Color(hex: "#34D399"))
                                .frame(width: reclaimW)
                                .offset(x: max(0, usedW - reclaimW))
                        }
                    }
                }
                .frame(height: 6)
            }
        }
    }

    // MARK: - Vela On-Device Q&A Panel (With Always-Visible Enter Button + Mic)
    private var velaAdvisorPanel: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let summary = store.cleanerSummary {
                HStack(alignment: .top, spacing: 8) {
                    Text("Vela")
                        .font(VelaFont.medium(10))
                        .foregroundStyle(Color(hex: "#7DD3FC"))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color(hex: "#38BDF8").opacity(0.12), in: Capsule())

                    Text(summary)
                        .font(VelaFont.regular(11.5))
                        .foregroundStyle(.white.opacity(0.84))
                        .lineSpacing(2.5)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
            }

            // Sleek Input Pill with Mic + Always-Visible Enter/Send Button
            HStack(spacing: 8) {
                TextField(
                    "Ask Vela about these files (e.g. \"Will my passwords be deleted?\")",
                    text: $store.cleanerQuestion
                )
                .textFieldStyle(.plain)
                .font(VelaFont.regular(11.5))
                .foregroundStyle(.white)
                .focused($isQuestionFocused)
                .onSubmit {
                    Task { await store.askCleanerQuestion() }
                }

                // Mic button (triggers macOS built-in on-device Dictation)
                Button {
                    isQuestionFocused = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
                    }
                } label: {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Speak with macOS Dictation")

                // Always-visible Send / Enter Button
                let hasText = !store.cleanerQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button {
                    Task { await store.askCleanerQuestion() }
                } label: {
                    HStack(spacing: 4) {
                        if store.isAnsweringCleanerQuestion {
                            ProgressView().controlSize(.mini).tint(.black)
                        } else {
                            Text("Ask")
                                .font(VelaFont.medium(10.5))
                            Image(systemName: "return")
                                .font(.system(size: 9.5, weight: .medium))
                        }
                    }
                    .foregroundStyle(hasText ? .black : .white.opacity(0.4))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        hasText ? Color.white : Color.white.opacity(0.08),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .disabled(!hasText || store.isAnsweringCleanerQuestion)
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        isQuestionFocused ? Color(hex: "#38BDF8").opacity(0.5) : Color.white.opacity(0.1),
                        lineWidth: 0.85
                    )
            )

            // Vela Answer Card or Quick Chips
            if let answer = store.cleanerAnswer, !answer.isEmpty {
                HStack(alignment: .top, spacing: 9) {
                    NotchBotDoodleView(status: .done, accentHex: "#34D399")
                        .scaleEffect(0.85)
                        .padding(.top, 2)
                    Text(answer)
                        .font(VelaFont.regular(11.5))
                        .lineSpacing(3)
                        .foregroundStyle(.white.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color(hex: "#34D399").opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(hex: "#34D399").opacity(0.2), lineWidth: 0.75)
                )
            } else {
                HStack(spacing: 6) {
                    ForEach(quickQuestions, id: \.self) { q in
                        Button {
                            Task { await store.askCleanerQuestion(q) }
                        } label: {
                            Text(q)
                                .font(VelaFont.regular(10))
                                .foregroundStyle(.white.opacity(0.65))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color.white.opacity(0.05), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
            }
        }
    }

    // MARK: - Right Detail Pane (Impact + Proportional Folder Bars)
    private func categoryDetailPane(_ category: CleanerScanItem) -> some View {
        let maxEntryBytes = max(1, category.entries.first?.bytes ?? 1)

        return VStack(alignment: .leading, spacing: 12) {
            // Plain-English Impact Card
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(category.rule.name)
                        .font(VelaFont.medium(13.5))
                        .foregroundStyle(.white)

                    let isSafe = category.rule.riskLevel.lowercased() == "safe"
                    Text(isSafe ? "Safe to Clean" : "Review First")
                        .font(VelaFont.medium(9.5))
                        .foregroundStyle(isSafe ? Color(hex: "#34D399") : Color(hex: "#FBBF24"))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(
                            (isSafe ? Color(hex: "#34D399") : Color(hex: "#FBBF24")).opacity(0.14),
                            in: Capsule()
                        )

                    Spacer()

                    Button {
                        NSWorkspace.shared.open(category.resolvedURL)
                    } label: {
                        Label("Open in Finder", systemImage: "arrow.up.right.square")
                            .font(VelaFont.regular(10))
                            .foregroundStyle(.white.opacity(0.62))
                    }
                    .buttonStyle(.plain)
                }

                Text(category.rule.impactExplanation)
                    .font(VelaFont.regular(11))
                    .lineSpacing(2.5)
                    .foregroundStyle(.white.opacity(0.76))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(13)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
            )

            HStack {
                Text("Items inside (\(category.entries.count)) · sorted largest first")
                    .font(VelaFont.regular(10))
                    .foregroundStyle(.white.opacity(0.46))
                Spacer()
                Button(store.isCategoryFullySelected(category) ? "Deselect All" : "Select All") {
                    store.toggleCategorySelection(category)
                }
                .buttonStyle(.plain)
                .font(VelaFont.medium(10.5))
                .foregroundStyle(Color(hex: "#7DD3FC"))
            }

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 5) {
                    ForEach(category.entries.prefix(150)) { entry in
                        let isSelected = store.selectedCleanerEntryURLs.contains(entry.url)
                        let heatColor = StorageHeat.sizeColor(bytes: entry.bytes)
                        let relativeShare = min(1.0, max(0.03, Double(entry.bytes) / Double(maxEntryBytes)))

                        VStack(spacing: 5) {
                            HStack(spacing: 9) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 13))
                                    .foregroundStyle(isSelected ? Color(hex: "#38BDF8") : .white.opacity(0.28))

                                Image(systemName: entry.isDirectory ? "folder.fill" : "doc.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(heatColor.opacity(0.75))

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(entry.name)
                                        .font(VelaFont.regular(11.5))
                                        .foregroundStyle(.white.opacity(0.92))
                                        .lineLimit(1)
                                    if let date = entry.modifiedDate {
                                        Text("Updated \(date, style: .relative) ago")
                                            .font(VelaFont.regular(9))
                                            .foregroundStyle(.white.opacity(0.38))
                                    }
                                }

                                Spacer()

                                Text(CleanerService.formatBytes(entry.bytes))
                                    .font(VelaFont.medium(11))
                                    .foregroundStyle(heatColor)

                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                                } label: {
                                    Image(systemName: "magnifyingglass")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.white.opacity(0.45))
                                        .frame(width: 22, height: 22)
                                        .background(Color.white.opacity(0.05), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .help("Reveal in Finder")
                            }

                            // Subtle proportional size bar showing which folders dominate space
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.white.opacity(0.05))
                                    Capsule()
                                        .fill(heatColor.opacity(0.55))
                                        .frame(width: geo.size.width * relativeShare)
                                }
                            }
                            .frame(height: 2.5)
                            .padding(.leading, 22)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.white.opacity(isSelected ? 0.075 : 0.03))
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            store.toggleEntrySelection(entry)
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Bottom Action Footer
    private var footerBar: some View {
        HStack {
            if let report = store.lastCleanReport {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color(hex: "#34D399"))
                    Text("Moved \(report.movedItemCount) items (\(CleanerService.formatBytes(report.reclaimedBytes))) safely to Trash.")
                        .font(VelaFont.regular(11))
                        .foregroundStyle(.white.opacity(0.85))
                }
            } else {
                Text("Everything moves to macOS Trash — 100% recoverable until you empty Trash.")
                    .font(VelaFont.regular(10.5))
                    .foregroundStyle(.white.opacity(0.46))
            }

            Spacer()

            Button {
                showingCleanConfirmation = true
            } label: {
                HStack(spacing: 6) {
                    if store.isCleaning {
                        ProgressView().controlSize(.mini).tint(.black)
                    }
                    Text(store.isCleaning
                         ? "Moving to Trash…"
                         : "Move Selected to Trash (\(CleanerService.formatBytes(store.selectedCleanerBytes)))")
                        .font(VelaFont.medium(11))
                }
                .foregroundStyle(store.selectedCleanerEntryURLs.isEmpty ? .white.opacity(0.38) : .black)
                .padding(.horizontal, 15)
                .padding(.vertical, 7)
                .background(
                    store.selectedCleanerEntryURLs.isEmpty ? Color.white.opacity(0.08) : Color.white,
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(store.selectedCleanerEntryURLs.isEmpty || store.isCleaning || store.isScanningCleaner)
        }
    }

    private func pickCustomFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Analyze Folder"
        panel.message = "Choose any folder (e.g. Movies, Desktop, or an external drive) to include in Vela's Storage Heatmap."
        if panel.runModal() == .OK, let url = panel.url {
            Task { await store.addCustomScanFolder(url) }
        }
    }
}

private struct HeatmapLegendDot: View {
    let color: Color
    let label: String

    var body: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(color)
                .frame(width: 8, height: 8)
            Text(label)
                .font(VelaFont.regular(9.5))
                .foregroundStyle(.white.opacity(0.62))
        }
    }
}

// MARK: - Subcomponents

private struct StorageStatCard: View {
    let label: String
    let value: String
    let tint: Color
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle()
                    .fill(accent)
                    .frame(width: 5, height: 5)
                Text(label)
                    .font(VelaFont.regular(9.5))
                    .foregroundStyle(.white.opacity(0.5))
            }
            Text(value)
                .font(VelaFont.medium(13))
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.75)
        )
    }
}

private struct CategorySidebarRow: View {
    let item: CleanerScanItem
    let totalReclaimable: Int64
    let isActive: Bool
    let isChecked: Bool
    let onSelectRow: () -> Void
    let onToggleCheck: () -> Void

    private var heatColor: Color {
        StorageHeat.sizeColor(bytes: item.totalBytes)
    }

    var body: some View {
        let share = min(1.0, max(0.04, Double(item.totalBytes) / Double(totalReclaimable)))

        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button(action: onToggleCheck) {
                    Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13))
                        .foregroundStyle(isChecked ? Color(hex: "#38BDF8") : .white.opacity(0.32))
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.rule.name)
                        .font(VelaFont.medium(11.5))
                        .foregroundStyle(.white.opacity(0.94))
                        .lineLimit(1)
                    Text("\(item.rule.category) · \(item.itemCount) items")
                        .font(VelaFont.regular(9))
                        .foregroundStyle(.white.opacity(0.44))
                }

                Spacer()

                Text(CleanerService.formatBytes(item.totalBytes))
                    .font(VelaFont.medium(11))
                    .foregroundStyle(heatColor)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.05))
                    Capsule()
                        .fill(heatColor.opacity(0.6))
                        .frame(width: geo.size.width * share)
                }
            }
            .frame(height: 2.5)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(isActive ? 0.11 : 0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isActive ? Color(hex: "#38BDF8").opacity(0.55) : Color.white.opacity(0.05), lineWidth: 0.85)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelectRow)
    }
}
