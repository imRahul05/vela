import AppKit
import ImageIO
import Observation
import SwiftUI
import VelaCore

/// Shared "is anything on screen worth animating" state: display asleep, app hidden and Low Power Mode.
/// Timelines read this so they stop ticking (and stop waking the CPU) when nobody can see them.
@MainActor
@Observable
final class DisplayActivity {
    static let shared = DisplayActivity()
    private(set) var isDisplayAsleep = false
    private(set) var isAppHidden = false
    private(set) var isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var tokens: [NSObjectProtocol] = []

    /// True when ticking views should run at all.
    var isLive: Bool { !isDisplayAsleep && !isAppHidden }

    private init() {
        let ws = NSWorkspace.shared.notificationCenter
        let nc = NotificationCenter.default
        func watch(_ center: NotificationCenter, _ name: Notification.Name, _ apply: @escaping @MainActor (DisplayActivity) -> Void) {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { apply(DisplayActivity.shared) }
            })
        }
        watch(ws, NSWorkspace.screensDidSleepNotification) { $0.isDisplayAsleep = true }
        watch(ws, NSWorkspace.screensDidWakeNotification) { $0.isDisplayAsleep = false }
        watch(ws, NSWorkspace.willSleepNotification) { $0.isDisplayAsleep = true }
        watch(ws, NSWorkspace.didWakeNotification) { $0.isDisplayAsleep = false }
        watch(nc, NSApplication.didHideNotification) { $0.isAppHidden = true }
        watch(nc, NSApplication.didUnhideNotification) { $0.isAppHidden = false }
        watch(nc, .NSProcessInfoPowerStateDidChange) { $0.isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled }
    }
}

/// Decoded artwork, source-app icon and accent colour for the current track. Recomputed only when the
/// track's identity (title / artist / artwork / source app) changes, never on elapsed-time samples.
@MainActor
@Observable
final class NowPlayingVisuals {
    private(set) var artwork: NSImage?
    private(set) var appIcon: NSImage?
    private(set) var accent: Color = Color.white.opacity(0.85)
    private var lastKey: String?
    private var artworkTask: Task<Void, Never>?
    private var accentTask: Task<Void, Never>?
    private static let artworkCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>(); c.countLimit = 8; return c
    }()

    /// Thumbnail at 2x the largest displayed size (60pt card art) so the bitmap stays small.
    nonisolated private static func downsampled(_ data: Data) -> NSImage? {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 120
        ]
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
    }

    func update(with info: NowPlayingInfo?) {
        guard let info else {
            if lastKey != nil { artwork = nil; appIcon = nil; accent = Color.white.opacity(0.85); lastKey = nil }
            return
        }
        let key = "\(info.title)|\(info.artist ?? "")|\(info.artworkData?.count ?? -1)|\(info.sourceBundleID ?? "")"
        guard key != lastKey else { return }
        lastKey = key
        // Decode + downsample off the main thread (60pt card art at 2x), cached by artwork identity.
        artworkTask?.cancel()
        artworkTask = nil
        if let data = info.artworkData {
            if let cached = Self.artworkCache.object(forKey: key as NSString) {
                artwork = cached
            } else {
                artwork = nil
                artworkTask = Task { [weak self] in
                    let image = await Task.detached(priority: .utility) { Self.downsampled(data) }.value
                    guard !Task.isCancelled, let self, self.lastKey == key, let image else { return }
                    Self.artworkCache.setObject(image, forKey: key as NSString)
                    self.artwork = image
                }
            }
        } else {
            artwork = nil
        }
        appIcon = info.sourceBundleID
            .flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        accentTask?.cancel()
        accent = Color.white.opacity(0.85)
        if let data = info.artworkData {
            accentTask = Task { [weak self] in
                let color = await Task.detached(priority: .utility) { Self.averageColor(data) }.value
                guard !Task.isCancelled, let self, self.lastKey == key, let color else { return }
                self.accent = color
            }
        }
    }

    /// Average colour by drawing the image into a 1x1 bitmap, lifted so it stays visible on black.
    nonisolated private static func averageColor(_ data: Data) -> Color? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let ctx = CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let buffer = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let a = CGFloat(buffer[3]) / 255
        guard a > 0 else { return nil }
        let base = NSColor(
            red: CGFloat(buffer[0]) / 255 / a, green: CGFloat(buffer[1]) / 255 / a,
            blue: CGFloat(buffer[2]) / 255 / a, alpha: 1
        )
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, alpha: CGFloat = 0
        base.usingColorSpace(.deviceRGB)?.getHue(&h, saturation: &s, brightness: &b, alpha: &alpha)
        return Color(nsColor: NSColor(hue: h, saturation: s, brightness: max(b, 0.7), alpha: 1))
    }
}

// MARK: - Collapsed wings

/// 20pt rounded artwork with app-icon / `music.note` fallback.
struct NowPlayingArtView: View {
    let visuals: NowPlayingVisuals
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        Group {
            if let image = visuals.artwork ?? visuals.appIcon {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.white.opacity(0.14)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// Separate 30pt black circle beside the notch: artwork plus a 2pt progress ring. One-shot spring in/out, no loops.
struct NowPlayingBubbleView: View {
    let info: NowPlayingInfo
    let visuals: NowPlayingVisuals
    let isShown: Bool
    /// Horizontal shift (toward the notch) the bubble starts from / returns to when hidden.
    let edgeShift: CGFloat
    let onTap: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var diameter: CGFloat { CGFloat(NowPlayingBubbleRules.diameter) }

    var body: some View {
        ZStack {
            Circle().fill(Color.black)
            NowPlayingArtView(visuals: visuals, size: 20, radius: 10)
            if info.duration > 0 { ring }
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        .onTapGesture(perform: onTap)
        .scaleEffect(isShown || reduceMotion ? 1 : 0.4)
        .offset(x: isShown || reduceMotion ? 0 : edgeShift)
        .opacity(isShown ? 1 : 0)
        .allowsHitTesting(isShown)
        .animation(reduceMotion ? VelaMotion.fade : .spring(response: 0.42, dampingFraction: 0.72), value: isShown)
        .velaA11y(label: "Now playing \(info.title)\(info.artist.map { " by \($0)" } ?? "")", hint: "Opens the player card", button: true, children: .ignore)
    }

    @ViewBuilder
    private var ring: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.14), lineWidth: 2)
            if info.isPlaying && isShown && DisplayActivity.shared.isLive {
                TimelineView(.periodic(from: .now, by: 5)) { ctx in progressArc(now: ctx.date) }
            } else {
                progressArc(now: Date())
            }
        }
        .padding(1)
    }

    private func progressArc(now: Date) -> some View {
        let fraction = NowPlayingPresentation.progress(elapsed: info.elapsed(at: now), duration: info.duration) ?? 0
        return Circle()
            .trim(from: 0, to: fraction)
            .stroke(visuals.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .rotationEffect(.degrees(-90))
    }
}

struct NowPlayingIndicatorView: View {
    let indicator: NowPlayingIndicator
    let isPlaying: Bool
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let heights: [CGFloat] = [0.45, 0.9, 0.6, 0.75]
    private let maxHeight: CGFloat = 14

    var body: some View {
        switch indicator {
        case .glyph:
            Image(systemName: isPlaying ? "music.note" : "pause.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(accent.opacity(isPlaying ? 1 : 0.5))
                .frame(width: 18, height: maxHeight)
        case .stillBars:
            bars(phase: nil)
        case .movingBars:
            if isPlaying && !reduceMotion && DisplayActivity.shared.isLive {
                TimelineView(.animation(minimumInterval: DisplayActivity.shared.isLowPower ? 1.0 / 10 : 1.0 / 20)) { ctx in
                    bars(phase: ctx.date.timeIntervalSinceReferenceDate)
                }
            } else {
                bars(phase: nil)
            }
        }
    }

    private func barFraction(index i: Int, phase: TimeInterval?) -> CGFloat {
        guard isPlaying else { return 0.18 }
        guard let phase else { return Self.heights[i] }
        let wave: Double = (sin(phase * 5.5 + Double(i) * 1.7) + 1) / 2
        return 0.3 + 0.7 * CGFloat(wave)
    }

    private func bars(phase: TimeInterval?) -> some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<Self.heights.count, id: \.self) { i in
                let fraction: CGFloat = barFraction(index: i, phase: phase)
                Capsule()
                    .fill(accent.opacity(isPlaying ? 1 : 0.4))
                    .frame(width: 3, height: max(3, maxHeight * fraction))
            }
        }
        .frame(width: 18, height: maxHeight)
    }
}

// MARK: - Switcher helpers

@MainActor
enum NowPlayingAppIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for bundleID: String) -> NSImage? {
        if let hit = cache[bundleID] { return hit }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache[bundleID] = image
        return image
    }

    /// Long app names are truncated so four chips fit the 360pt card before it scrolls.
    static func shortName(_ name: String) -> String {
        name.count > 14 ? String(name.prefix(13)) + "\u{2026}" : name
    }
}

// MARK: - Card

struct NowPlayingCardView: View {
    @State private var isHoveringChip = false
    static let width: CGFloat = 360
    static func height(hasScrubber: Bool, showsSwitcher: Bool = false) -> CGFloat {
        (hasScrubber ? 196 : 152) + (showsSwitcher ? CGFloat(NowPlayingPresentation.switcherRowHeight) : 0)
    }

    /// The player shown while it is NOT the system's active one (read-only view); nil = the active player.
    static func inactiveSelection(in store: VelaStore) -> NowPlayingPlayer? {
        guard NowPlayingPresentation.showsSwitcher(playerCount: store.nowPlayingPlayers.count),
              let selected = store.selectedNowPlayingPlayer, !selected.isCurrent else { return nil }
        return selected
    }

    /// Total card height for the current store state (shared with the panel's interactive-region maths).
    static func height(for store: VelaStore) -> CGFloat {
        let other = inactiveSelection(in: store)
        let scrubber = other.map { $0.duration > 0 } ?? ((store.nowPlaying?.duration ?? 0) > 0)
        return height(hasScrubber: scrubber, showsSwitcher: NowPlayingPresentation.showsSwitcher(playerCount: store.nowPlayingPlayers.count))
    }

    @Bindable var store: VelaStore
    let info: NowPlayingInfo
    let visuals: NowPlayingVisuals
    /// Drives the drop: closed = invisible capsule fused to the notch's bottom edge; open = full glass card.
    let isOpen: Bool
    /// Width of the notch at the moment of opening; the card grows out of this.
    let startWidth: CGFloat
    let topGap: CGFloat
    let reduceMotion: Bool
    @State private var dragFraction: Double?

    private static let cornerRadius: CGFloat = 28
    private static let closedRadius: CGFloat = 14

    private var inactivePlayer: NowPlayingPlayer? { Self.inactiveSelection(in: store) }
    private var showsSwitcher: Bool { NowPlayingPresentation.showsSwitcher(playerCount: store.nowPlayingPlayers.count) }
    private var hasScrubber: Bool { inactivePlayer.map { $0.duration > 0 } ?? (info.duration > 0) }

    /// With Reduce Motion the card is always full-size and only cross-fades.
    private var showsFull: Bool { isOpen || reduceMotion }
    private var cardHeight: CGFloat { Self.height(hasScrubber: hasScrubber, showsSwitcher: showsSwitcher) }

    private var contentAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.15)
            : (isOpen ? .easeOut(duration: 0.22).delay(0.14) : .easeIn(duration: 0.08))
    }

    private var dropAnimation: Animation {
        VelaMotion.morph(reduceMotion: reduceMotion)
    }

    var body: some View {
        let width = showsFull ? Self.width : min(startWidth, Self.width)
        let height = showsFull ? cardHeight : 0
        let radius = showsFull ? Self.cornerRadius : Self.closedRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        Color.clear
            .frame(width: width, height: height)
            .glassEffect(.regular.tint(visuals.accent.opacity(0.25)), in: shape)
            .overlay(alignment: .top) {
                content
                    .frame(width: Self.width, height: cardHeight)
                    .disabled(!isOpen)
                    .accessibilityHidden(!isOpen)
                    .scaleEffect(isOpen ? 1 : 0.96, anchor: .top)
                    .blur(radius: isOpen ? 0 : 3)
                    .opacity(isOpen ? 1 : 0)
                    .animation(contentAnimation, value: isOpen)
                    .frame(width: width, height: height, alignment: .top)
                    .clipShape(shape)
            }
            .opacity(isOpen ? 1 : 0)
            .shadow(color: .black.opacity(isOpen ? 0.25 : 0), radius: 10, y: 4)
            .padding(.top, showsFull ? topGap : 0)
            .allowsHitTesting(isOpen)
            .animation(dropAnimation, value: isOpen)
            .animation(dropAnimation, value: cardHeight)
    }

    private var content: some View {
        VStack(spacing: 12) {
            if showsSwitcher { switcherRow }
            if let other = inactivePlayer {
                inactiveBody(other)
            } else {
                activeBody
            }
        }
        .padding(16)
    }

    private var activeBody: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                NowPlayingArtView(visuals: visuals, size: 60, radius: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let artist = info.artist, !artist.isEmpty {
                        Text(artist)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    sourceChip.padding(.top, 3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if info.duration > 0 {
                scrubber(duration: info.duration, isPlaying: info.isPlaying, readOnly: false) { info.elapsed(at: $0) }
            }
            controls
        }
        .transition(.opacity)
    }

    /// A non-active player: macOS only routes transport commands to the active player, so this view is read-only
    /// and offers to bring the app forward instead.
    private func inactiveBody(_ player: NowPlayingPlayer) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                Group {
                    if let icon = NowPlayingAppIcons.icon(for: player.bundleID) {
                        Image(nsImage: icon).resizable().scaledToFit()
                    } else {
                        Image(systemName: "music.note")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(player.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let artist = player.artist, !artist.isEmpty {
                        Text(artist)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(player.name)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.top, 3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if player.duration > 0 {
                scrubber(duration: player.duration, isPlaying: player.isPlaying, readOnly: true) { player.elapsed(at: $0) }
            }

            VStack(spacing: 4) {
                Button {
                    if let pid = player.pid { NSRunningApplication(processIdentifier: pid_t(pid))?.activate() }
                } label: {
                    Text("Open \(player.name) \u{2197}")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                }
                .buttonStyle(.glassProminent)
                .tint(visuals.accent)
                Text("Controls work on the app that's playing")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .transition(.opacity)
    }

    /// Horizontally scrollable chips (about four fit before it scrolls); selected chip gets an interactive glass fill.
    private var switcherRow: some View {
        let players = NowPlayingPresentation.ordered(store.nowPlayingPlayers)
        let selectedID = store.selectedNowPlayingPlayer?.bundleID
        return ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(players) { player in
                        switcherChip(player, isSelected: player.bundleID == selectedID)
                    }
                }
            }
        }
        .frame(height: 20)
    }

    private func switcherChip(_ player: NowPlayingPlayer, isSelected: Bool) -> some View {
        Button {
            withAnimation(dropAnimation) { store.selectedNowPlayingBundleID = player.bundleID }
        } label: {
            HStack(spacing: 4) {
                if let icon = NowPlayingAppIcons.icon(for: player.bundleID) {
                    Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                }
                Text(NowPlayingAppIcons.shortName(player.name))
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                if player.isPlaying {
                    Image(systemName: "waveform")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(visuals.accent)
                }
            }
            .foregroundStyle(isSelected ? .primary : .secondary)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(.primary.opacity(isSelected ? 0.10 : 0), in: Capsule())
            .glassEffect(isSelected ? .regular.interactive() : .identity, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .velaA11y(label: "Switch to \(player.name)", selected: isSelected)
        .help(player.name)
    }

    @ViewBuilder
    private var sourceChip: some View {
        if let name = info.sourceAppName {
            Button {
                if let pid = info.sourcePID { NSRunningApplication(processIdentifier: pid_t(pid))?.activate() }
            } label: {
                HStack(spacing: 5) {
                    if let icon = visuals.appIcon {
                        Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                    }
                    Text(name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(isHoveringChip ? .primary : .secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.primary.opacity(isHoveringChip ? 0.18 : 0.08), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { isHoveringChip = $0 }
            .pointerStyle(.link)
            .animation(.easeOut(duration: 0.12), value: isHoveringChip)
            .help("Open \(name)")
        }
    }

    @ViewBuilder
    private func scrubber(duration: TimeInterval, isPlaying: Bool, readOnly: Bool, elapsedAt: @escaping (Date) -> TimeInterval) -> some View {
        // The card's content stays mounted (invisible) while closed, so only tick when it is open.
        if isPlaying && isOpen && DisplayActivity.shared.isLive {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                scrubberBody(now: ctx.date, duration: duration, readOnly: readOnly, elapsedAt: elapsedAt)
            }
        } else {
            scrubberBody(now: Date(), duration: duration, readOnly: readOnly, elapsedAt: elapsedAt)
        }
    }

    private func scrubberBody(now: Date, duration: TimeInterval, readOnly: Bool, elapsedAt: (Date) -> TimeInterval) -> some View {
        let elapsed = (readOnly ? nil : dragFraction.map { NowPlayingPresentation.seekTime(fraction: $0, duration: duration) })
            ?? elapsedAt(now)
        let fraction = NowPlayingPresentation.progress(elapsed: elapsed, duration: duration) ?? 0
        return VStack(spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.15))
                    Capsule().fill(.primary.opacity(0.75)).frame(width: max(4, geo.size.width * fraction))
                }
                .frame(height: 4)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard !readOnly else { return }
                            dragFraction = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                        }
                        .onEnded { value in
                            guard !readOnly else { return }
                            let f = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                            dragFraction = nil
                            store.nowPlayingCommand(.seek(NowPlayingPresentation.seekTime(fraction: f, duration: duration)))
                        }
                )
                .allowsHitTesting(!readOnly)
            }
            .frame(height: 14)
            HStack {
                Text(NowPlayingPresentation.clock(elapsed))
                Spacer()
                Text("-" + NowPlayingPresentation.clock(max(0, duration - elapsed)))
            }
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .velaA11y(label: "Playback position", value: "\(NowPlayingPresentation.clock(elapsed)) of \(NowPlayingPresentation.clock(duration))", children: .ignore)
        .accessibilityAdjustableAction { direction in
            guard !readOnly else { return }
            let delta: TimeInterval = direction == .increment ? 10 : -10
            store.nowPlayingCommand(.seek(min(max(0, elapsed + delta), duration)))
        }
    }

    private var controls: some View {
        GlassEffectContainer(spacing: 14) {
            HStack(spacing: 14) {
                Button { store.nowPlayingCommand(.previous) } label: {
                    Image(systemName: "backward.fill").font(.system(size: 14, weight: .semibold)).frame(width: 26, height: 26)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .velaA11y(label: "Previous track")

                Button { store.nowPlayingCommand(.toggle) } label: {
                    Image(systemName: info.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 18, weight: .semibold)).frame(width: 34, height: 34)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .tint(visuals.accent)
                .velaA11y(label: info.isPlaying ? "Pause" : "Play")
                .keyboardShortcut(.space, modifiers: [])

                Button { store.nowPlayingCommand(.next) } label: {
                    Image(systemName: "forward.fill").font(.system(size: 14, weight: .semibold)).frame(width: 26, height: 26)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .velaA11y(label: "Next track")
            }
        }
    }
}
