import AppKit
import QuickLookUI
import SwiftUI
import VelaCore

/// Borderless Spotlight-style floating NSPanel for **Vela Lens** with native macOS Quick Look (`Space`) support.
@MainActor
private final class LensSpotlightPanel: NSPanel, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    weak var store: VelaStore?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
        }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        store?.lensResults.count ?? 0
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        guard let store, store.lensResults.indices.contains(index) else { return nil }
        return URL(fileURLWithPath: store.lensResults[index].path) as NSURL
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        if event.type == .keyDown {
            // Forward Up/Down arrows while Quick Look is open so user can step through results live
            if event.keyCode == 125 {
                store?.moveLensSelection(delta: 1)
                if let idx = store?.lensSelectedIndex {
                    panel.currentPreviewItemIndex = idx
                }
                return true
            }
            if event.keyCode == 126 {
                store?.moveLensSelection(delta: -1)
                if let idx = store?.lensSelectedIndex {
                    panel.currentPreviewItemIndex = idx
                }
                return true
            }
        }
        return false
    }
}

/// Manages the centered, native macOS 26 **Liquid Glass** Spotlight search overlay for **Vela Lens**.
/// Triggered globally via `⌃S` (or `⌃⇧S` to open + start voice search immediately).
@MainActor
public final class LensWindowController: NSObject, NSWindowDelegate {
    private let store: VelaStore
    private var panel: LensSpotlightPanel?
    private var keyMonitor: Any?
    /// Tracks whether the user is navigating results (↑/↓ or click) so `Space` opens Quick Look
    /// without interfering when typing multi-word queries in the search field.
    private var isNavigatingResults: Bool = false

    public init(store: VelaStore) {
        self.store = store
        super.init()
    }

    public func syncVisibility(_ isVisible: Bool) {
        if isVisible {
            show()
        } else {
            hide()
        }
    }

    public func show() {
        isNavigatingResults = false

        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        let panelWidth: CGFloat = 750
        let panelHeight: CGFloat = 476

        if panel == nil {
            let rootView = LensSpotlightView(
                store: store,
                onSelectRow: { [weak self] in
                    self?.isNavigatingResults = true
                },
                onQuickLook: { [weak self] in
                    self?.toggleQuickLook()
                }
            )
            let hosting = NSHostingView(rootView: rootView)
            hosting.sizingOptions = []

            // Native macOS 26 Tahoe Liquid Glass — edge-to-edge rounded mask with zero rectangular bleeding
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 24
            glass.contentView = hosting

            let p = LensSpotlightPanel(
                contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
                styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            p.store = store
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.isMovableByWindowBackground = true
            p.hidesOnDeactivate = false
            p.appearance = NSAppearance(named: .darkAqua)
            p.contentView = glass
            p.delegate = self
            self.panel = p
        }

        guard let panel else { return }

        if let screen = targetScreen {
            let vf = screen.visibleFrame
            let x = vf.midX - (panelWidth / 2)
            let topOffset = max(72, vf.height * 0.15)
            let y = vf.maxY - topOffset - panelHeight
            panel.setFrame(NSRect(x: x, y: y, width: panelWidth, height: panelHeight), display: true)
        }

        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }

        installKeyMonitor()
    }

    public func hide() {
        removeKeyMonitor()
        if QLPreviewPanel.sharedPreviewPanelExists(), let ql = QLPreviewPanel.shared(), ql.isVisible {
            ql.orderOut(nil)
        }
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
    }

    public func windowDidResignKey(_ notification: Notification) {
        // Keep Vela Lens open while macOS Quick Look panel is previewing a selected file
        if QLPreviewPanel.sharedPreviewPanelExists(), let ql = QLPreviewPanel.shared(), ql.isVisible {
            return
        }
        if store.lensIsVisible {
            store.dismissLens()
        }
    }

    public func toggleQuickLook() {
        guard !store.lensResults.isEmpty, let ql = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && ql.isVisible {
            ql.orderOut(nil)
            panel?.makeKeyAndOrderFront(nil)
        } else {
            panel?.makeKeyAndOrderFront(nil)
            ql.updateController()
            ql.reloadData()
            ql.currentPreviewItemIndex = min(max(0, store.lensSelectedIndex), store.lensResults.count - 1)
            ql.makeKeyAndOrderFront(nil)
        }
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.store.lensIsVisible else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            // If Quick Look is currently open, let Space / Esc close Quick Look and return focus to Vela Lens
            if QLPreviewPanel.sharedPreviewPanelExists(), let ql = QLPreviewPanel.shared(), ql.isVisible {
                if event.keyCode == 49 || event.keyCode == 53 {
                    ql.orderOut(nil)
                    self.panel?.makeKeyAndOrderFront(nil)
                    return nil
                }
                return event
            }

            // Esc: cancel voice if listening, otherwise close Vela Lens
            if event.keyCode == 53 {
                if self.store.lensIsListening {
                    self.store.toggleLensVoice()
                } else {
                    self.store.dismissLens()
                }
                return nil
            }

            // Down arrow (125) / Up arrow (126): navigate results & enter navigation mode
            if event.keyCode == 125 {
                self.isNavigatingResults = true
                self.store.moveLensSelection(delta: 1)
                return nil
            }
            if event.keyCode == 126 {
                self.isNavigatingResults = true
                self.store.moveLensSelection(delta: -1)
                return nil
            }

            // Space (49): native macOS Quick Look preview when navigating results, when query is empty, or with Shift+Space
            if event.keyCode == 49 {
                let queryIsEmpty = self.store.lensQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if (flags.isEmpty && (self.isNavigatingResults || queryIsEmpty)) || flags == .shift {
                    self.toggleQuickLook()
                    return nil
                }
                return event
            }

            // ⌘Y: Finder-standard Quick Look preview anytime (even mid-typing)
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "y" {
                self.toggleQuickLook()
                return nil
            }

            // Return (36): open selected result
            if event.keyCode == 36, flags.isEmpty {
                if self.store.lensIsListening {
                    self.store.toggleLensVoice()
                } else if self.store.selectedLensResult != nil {
                    self.store.openLensResult()
                } else {
                    self.store.runLensSearch(immediate: true)
                }
                return nil
            }

            // ⌘S: toggle hands-free voice search
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "s" {
                self.store.toggleLensVoice()
                return nil
            }

            // ⌘R: reveal selected file in Finder
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "r" {
                self.store.revealLensResultInFinder()
                return nil
            }

            // ⌘⇧C: copy selected screenshot or path
            if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "c" {
                self.store.copyLensResult()
                return nil
            }

            // Any printable character returns focus to typing mode so Space inserts spaces normally
            if flags.isEmpty || flags == .shift {
                if let chars = event.charactersIgnoringModifiers, !chars.isEmpty {
                    self.isNavigatingResults = false
                }
            }

            return event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
}

// MARK: - Native Apple Liquid Glass Spotlight UI

private struct LensSpotlightView: View {
    @Bindable var store: VelaStore
    let onSelectRow: () -> Void
    let onQuickLook: () -> Void
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            searchHeaderBar
            statusStrip

            Divider().overlay(Color.white.opacity(0.10))

            if store.lensResults.isEmpty {
                emptyOrSearchingState
            } else {
                splitResultsPane
            }

            Divider().overlay(Color.white.opacity(0.10))
            footerBar
        }
        .frame(width: 750, height: 476)
        .background(Color.black.opacity(0.28)) // Subtle dark tint so text stays high-contrast on light wallpapers
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: store.lensIsListening
                            ? [Color(hex: "#38BDF8").opacity(0.85), Color(hex: "#A78BFA").opacity(0.85)]
                            : [Color.white.opacity(0.24), Color.white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: store.lensIsListening ? 1.5 : 0.75
                )
                .allowsHitTesting(false)
        )
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .animation(.easeInOut(duration: 0.18), value: store.lensIsListening)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                isSearchFocused = true
            }
        }
        .onChange(of: store.lensIsVisible) { _, visible in
            if visible {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                    isSearchFocused = true
                }
            }
        }
        .onChange(of: store.lensQuery) { _, _ in
            if !store.lensIsListening {
                store.runLensSearch(immediate: false)
            }
        }
    }

    // MARK: - Top Spotlight Search Input

    private var searchHeaderBar: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: "#38BDF8").opacity(0.26), Color(hex: "#A78BFA").opacity(0.26)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 34, height: 34)
                    .glassEffect(.regular, in: Circle())

                Image(systemName: store.lensIsListening ? "waveform" : "sparkle.magnifyingglass")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color(hex: "#7DD3FC"), Color(hex: "#C4B5FD")],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .symbolEffect(.variableColor.iterative, isActive: store.lensIsListening || store.lensIsSearching)
            }

            TextField(
                store.lensIsListening
                    ? "Listening… say e.g. \"Rahul Kumar\" or \"mkv\""
                    : "Search screenshots, .mkv/.mp4 videos, names, or projects…",
                text: $store.lensQuery
            )
            .textFieldStyle(.plain)
            .font(.system(size: 18, weight: .regular))
            .foregroundStyle(.white)
            .focused($isSearchFocused)
            .onSubmit {
                if store.selectedLensResult != nil {
                    store.openLensResult()
                } else {
                    store.runLensSearch(immediate: true)
                }
            }

            if !store.lensQuery.isEmpty && !store.lensIsListening {
                Button {
                    store.lensQuery = ""
                    store.runLensSearch(immediate: true)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .buttonStyle(.plain)
            }

            voiceTogglePill
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var voiceTogglePill: some View {
        Button {
            store.toggleLensVoice()
        } label: {
            HStack(spacing: 6) {
                if store.lensIsListening {
                    LensWaveformBars(level: store.lensAudioLevel)
                    Text("Listening")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                } else if store.lensIsPolishingVoice {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)
                    Text("Polishing")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                } else {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(hex: "#93C5FD"))
                    Text("⌘S")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.88))
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .glassEffect(
                store.lensIsListening
                    ? .regular.tint(Color(hex: "#3B82F6").opacity(0.55)).interactive()
                    : .regular.interactive(),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
        .help("Toggle hands-free Apple AI voice search (⌘S)")
    }

    // MARK: - Sub-Header Scope Filter & Indexing Strip

    private var statusStrip: some View {
        HStack(spacing: 6) {
            ForEach(LensScopeFilter.allCases) { scope in
                let active = store.lensScope == scope
                Button {
                    store.setLensScope(scope)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: scope.sfSymbol)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(active ? Color(hex: "#7DD3FC") : .white.opacity(0.62))
                        Text(scope.rawValue)
                            .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? .white : .white.opacity(0.76))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .glassEffect(
                        active
                            ? .regular.tint(Color(hex: "#38BDF8").opacity(0.32)).interactive()
                            : .regular.interactive(),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
            }

            Spacer()

            if store.lensIndexProgress.isIndexing {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini).tint(Color(hex: "#34D399"))
                    Text("Indexing \(store.lensIndexProgress.currentFileName ?? "screenshots")…")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                        .frame(maxWidth: 190, alignment: .trailing)
                }
            } else {
                HStack(spacing: 5) {
                    if store.lensIsSearching {
                        ProgressView().controlSize(.mini).tint(Color(hex: "#38BDF8"))
                    } else {
                        Circle()
                            .fill(store.aiAvailable ? Color(hex: "#34D399") : Color(hex: "#FBBF24"))
                            .frame(width: 5.5, height: 5.5)
                    }
                    Text(
                        store.lensQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? "\(store.lensIndexProgress.indexedCount) screenshots · On-Device"
                            : "\(store.lensResults.count) \(store.lensResults.count == 1 ? "match" : "matches")"
                    )
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.58))

                    Button {
                        store.syncLensIndexInBackground()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.62))
                    }
                    .buttonStyle(.plain)
                    .help("Scan for new screenshots")
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 10)
    }

    // MARK: - Split Spotlight Results + Live Visual Preview

    private var splitResultsPane: some View {
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(Array(store.lensResults.enumerated()), id: \.element.id) { index, item in
                            LensResultRow(
                                item: item,
                                isSelected: index == store.lensSelectedIndex
                            )
                            .id(item.id)
                            .onTapGesture(count: 2) {
                                store.lensSelectedIndex = index
                                store.openLensResult(item)
                            }
                            .onTapGesture(count: 1) {
                                store.lensSelectedIndex = index
                                onSelectRow()
                            }
                        }
                    }
                    .padding(10)
                }
                .onChange(of: store.lensSelectedIndex) { _, newIdx in
                    if store.lensResults.indices.contains(newIdx) {
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo(store.lensResults[newIdx].id, anchor: .center)
                        }
                    }
                }
            }
            .frame(width: 356)

            Divider().overlay(Color.white.opacity(0.10))

            if let selected = store.selectedLensResult {
                LensPreviewPane(
                    item: selected,
                    onQuickLook: onQuickLook,
                    onOpen: { store.openLensResult(selected) },
                    onReveal: { store.revealLensResultInFinder(selected) },
                    onCopy: { store.copyLensResult(selected) }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var emptyOrSearchingState: some View {
        VStack(spacing: 10) {
            if let err = store.lensError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(Color(hex: "#FBBF24"))
                Text(err)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
            } else if store.lensIsSearching || store.lensIndexProgress.isIndexing {
                ProgressView()
                    .controlSize(.regular)
                    .tint(Color(hex: "#93C5FD"))
                Text(store.lensIndexProgress.isIndexing
                     ? "Reading screenshots on-device with Apple Vision…"
                     : "Searching with Apple Intelligence…")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
            } else {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.system(size: 26))
                    .foregroundStyle(.white.opacity(0.3))
                Text("No matching screenshots, videos, PDFs, or projects")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                Text("Try natural language like \"invoice\", \".mkv\", \"Rahul Kumar\", or click a filter above.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 10) {
            if let notice = store.lensStatusNotice {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(hex: "#34D399"))
                    Text(notice)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(hex: "#34D399"))
                }
            } else {
                Text("Space Quick Look · ↩ Open · ⌘R Finder · ⌘⇧C Copy")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.54))
            }

            Spacer()

            Text("↑↓ Navigate · ⌘S Voice · Esc Close")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.46))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }
}

// MARK: - Result Row

private struct LensResultRow: View {
    let item: LensSearchResult
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            LensRowThumbnail(path: item.path, isImage: item.isVisualImage)
                .frame(width: 38, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
                )

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(item.fileName)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(Self.relativeDate(item.modifiedAt))
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.5))
                }

                Text(item.summary.isEmpty ? item.folderDisplay : item.summary)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Text(item.matchReason)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color(hex: "#7DD3FC"))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color(hex: "#38BDF8").opacity(0.16), in: Capsule())

                    Text(item.folderDisplay)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? Color.white.opacity(0.14) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? Color.white.opacity(0.24) : Color.clear, lineWidth: 0.75)
        )
        .contentShape(Rectangle())
    }

    private static func relativeDate(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - Right Visual Preview Pane

private struct LensPreviewPane: View {
    let item: LensSearchResult
    let onQuickLook: () -> Void
    let onOpen: () -> Void
    let onReveal: () -> Void
    let onCopy: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.black.opacity(0.26))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6)
                    )

                Group {
                    if item.isVisualImage, let img = LensThumbnailCache.shared.thumbnail(forPath: item.path, maxPixelSize: 640) {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .padding(6)
                    } else {
                        VStack(spacing: 8) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: item.path))
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 68, height: 68)
                            Text(item.kind.displayLabel)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.6))
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Button(action: onQuickLook) {
                    Image(systemName: "eye.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(6)
                        .glassEffect(.regular.interactive(), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(8)
                .help("Quick Look preview (Space or ⌘Y)")
            }
            .frame(maxWidth: .infinity)
            .frame(height: 174)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .onTapGesture(count: 2) {
                onQuickLook()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(item.fileName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text(item.folderDisplay)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.54))
                    .lineLimit(1)

                if !item.summary.isEmpty && item.summary != item.fileName {
                    Text(item.summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.86))
                        .lineLimit(3)
                        .padding(.top, 2)
                } else if !item.snippet.isEmpty {
                    Text(item.snippet)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.74))
                        .lineLimit(2)
                        .padding(.top, 2)
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 7) {
                Button(action: onOpen) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.forward.square")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Open")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassEffect(.regular.tint(Color(hex: "#0EA5E9").opacity(0.65)).interactive(), in: Capsule())
                }
                .buttonStyle(.plain)

                Button(action: onQuickLook) {
                    HStack(spacing: 4) {
                        Image(systemName: "eye")
                            .font(.system(size: 10.5))
                        Text("Preview")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .glassEffect(.regular.interactive(), in: Capsule())
                }
                .buttonStyle(.plain)

                Button(action: onReveal) {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                            .font(.system(size: 10.5))
                        Text("Finder")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .glassEffect(.regular.interactive(), in: Capsule())
                }
                .buttonStyle(.plain)

                Button(action: onCopy) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .glassEffect(.regular.interactive(), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Copy (⌘⇧C)")
            }
        }
        .padding(14)
    }
}

private struct LensRowThumbnail: View {
    let path: String
    let isImage: Bool

    var body: some View {
        if isImage, let img = LensThumbnailCache.shared.thumbnail(forPath: path, maxPixelSize: 80) {
            Image(nsImage: img)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .padding(3)
                .background(Color.white.opacity(0.06))
        }
    }
}

private struct LensWaveformBars: View {
    let level: Double

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<4, id: \.self) { idx in
                let scale = barScale(index: idx, level: level)
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 2.5, height: max(4, 13 * scale))
            }
        }
        .frame(height: 14)
        .animation(.linear(duration: 0.08), value: level)
    }

    private func barScale(index: Int, level: Double) -> Double {
        let clamped = min(max(level, 0.08), 1.0)
        let weights: [Double] = [0.65, 1.0, 0.85, 0.55]
        return min(1.0, clamped * weights[index] + 0.18)
    }
}
