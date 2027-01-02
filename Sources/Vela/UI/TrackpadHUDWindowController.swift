import AppKit
import SwiftUI
import VelaCore

/// Translucent Liquid Glass bento HUD mirroring the physical MacBook trackpad while the trigger key is held.
/// Non-activating and click-through so it never steals focus from the frontmost app.
@MainActor
final class TrackpadHUDWindowController {
    private let service: TrackpadControlService
    private let store: VelaStore
    private var panel: NSPanel?
    private var hideGeneration: Int = 0
    private let hudState = HUDPresentationState()

    @MainActor
    @Observable
    final class HUDPresentationState {
        var isPresented: Bool = false
    }

    init(service: TrackpadControlService, store: VelaStore) {
        self.service = service
        self.store = store
    }

    func syncVisibility() {
        let showGuide = service.isShowingPermissionGuide
        let showHUD = service.isArmed && service.hudEnabled
        if showGuide || showHUD {
            show(interactive: showGuide && !showHUD)
        } else {
            hide()
        }
    }

    private func show(interactive: Bool) {
        hideGeneration &+= 1
        let p = ensurePanel()
        p.ignoresMouseEvents = !interactive
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vf = screen.visibleFrame
            let size = interactive ? NSSize(width: 392, height: 176) : NSSize(width: 404, height: 266)
            let origin = NSPoint(x: vf.midX - size.width / 2, y: vf.minY + 30)
            p.setFrame(NSRect(origin: origin, size: size), display: true)
        }
        if !p.isVisible {
            p.alphaValue = 0
            hudState.isPresented = false
            p.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().alphaValue = 1
        }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
            hudState.isPresented = true
        }
    }

    private func hide() {
        guard let p = panel, p.isVisible else { return }
        hideGeneration &+= 1
        let gen = hideGeneration
        withAnimation(.easeOut(duration: 0.13)) {
            hudState.isPresented = false
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.13
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            p.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.hideGeneration == gen else { return }
                self.panel?.orderOut(nil)
            }
        }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 404, height: 266),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.ignoresMouseEvents = true
        p.hasShadow = true
        p.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: TrackpadHUDView(service: service, store: store, presentation: hudState))
        host.sizingOptions = []
        p.contentView = host
        self.panel = p
        return p
    }
}

private struct TrackpadHUDView: View {
    let service: TrackpadControlService
    let store: VelaStore
    let presentation: TrackpadHUDWindowController.HUDPresentationState
    @State private var shakeOffset: CGFloat = 0

    var body: some View {
        Group {
            if service.isShowingPermissionGuide && !service.isArmed {
                TrackpadPermissionGuideView(service: service)
            } else {
                bentoTrackpadHUD
            }
        }
        .scaleEffect(presentation.isPresented ? 1.0 : 0.93)
        .offset(y: presentation.isPresented ? 0 : 12)
        .opacity(presentation.isPresented ? 1 : 0)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var bentoTrackpadHUD: some View {
        let outerShape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(spacing: 5) {
            // Top Row: 3 equal media tiles with concentric outer corners
            HStack(spacing: 5) {
                mediaTile(
                    button: .previous,
                    symbol: "backward.fill",
                    label: "Previous",
                    showActiveDot: false,
                    radii: RectangleCornerRadii(topLeading: 17, bottomLeading: 9, bottomTrailing: 9, topTrailing: 9)
                )
                mediaTile(
                    button: .playPause,
                    symbol: playPauseSymbol,
                    label: playPauseLabel,
                    showActiveDot: store.nowPlaying?.isPlaying == true,
                    radii: RectangleCornerRadii(topLeading: 9, bottomLeading: 9, bottomTrailing: 9, topTrailing: 9)
                )
                mediaTile(
                    button: .next,
                    symbol: "forward.fill",
                    label: "Next",
                    showActiveDot: false,
                    radii: RectangleCornerRadii(topLeading: 9, bottomLeading: 9, bottomTrailing: 9, topTrailing: 17)
                )
            }
            .frame(height: 54)

            // Bottom Bento: Left Brightness | Center Gesture Canvas | Right Volume
            HStack(spacing: 5) {
                verticalSliderTile(
                    level: service.brightnessLevel,
                    isActive: service.activeSlider == "brightness",
                    overshoot: service.activeSlider == "brightness" ? service.sliderOvershoot : 0,
                    percentText: "\(Int((service.brightnessLevel * 100).rounded()))%",
                    radii: RectangleCornerRadii(topLeading: 9, bottomLeading: 17, bottomTrailing: 9, topTrailing: 9)
                ) {
                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.94))
                        .rotationEffect(.degrees(service.brightnessLevel * 90))
                        .scaleEffect(0.92 + service.brightnessLevel * 0.14)
                        .animation(.easeOut(duration: 0.12), value: service.brightnessLevel)
                }

                centerGestureCanvas

                verticalSliderTile(
                    level: service.isMuted ? 0 : service.volumeLevel,
                    isActive: service.activeSlider == "volume",
                    overshoot: service.activeSlider == "volume" ? service.sliderOvershoot : 0,
                    percentText: (service.isMuted || service.volumeLevel <= 0.005) ? "Mute" : "\(Int((service.volumeLevel * 100).rounded()))%",
                    radii: RectangleCornerRadii(topLeading: 9, bottomLeading: 9, bottomTrailing: 17, topTrailing: 9)
                ) {
                    Image(systemName: volumeSymbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.94))
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(height: 182)
        }
        .padding(7)
        .frame(width: 392, height: 255)
        .glassEffect(.regular.tint(Color.black.opacity(0.68)), in: outerShape)
        .overlay(
            outerShape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.9)
        )
        .clipShape(outerShape)
        .frame(width: 404, height: 266)
    }

    private var playPauseSymbol: String {
        guard let np = store.nowPlaying else { return "playpause.fill" }
        return np.isPlaying ? "pause.fill" : "play.fill"
    }

    private var playPauseLabel: String {
        guard let np = store.nowPlaying else { return "Play/Pause" }
        return np.isPlaying ? "Pause" : "Play"
    }

    private var volumeSymbol: String {
        let v = service.isMuted ? 0 : service.volumeLevel
        if v <= 0.005 { return "speaker.slash.fill" }
        if v <= 0.33 { return "speaker.wave.1.fill" }
        if v <= 0.66 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private func mediaTile(
        button: TrackpadControlLogic.TopButton,
        symbol: String,
        label: String,
        showActiveDot: Bool,
        radii: RectangleCornerRadii
    ) -> some View {
        let isLit = service.highlightedTopButton == button
        let shape = UnevenRoundedRectangle(cornerRadii: radii, style: .continuous)
        return ZStack(alignment: .topTrailing) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(isLit ? 1.0 : 0.92))
                    .contentTransition(.symbolEffect(.replace))
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(isLit ? 1.0 : 0.84))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if showActiveDot {
                Circle()
                    .fill(Color(hex: "#34D399"))
                    .frame(width: 5, height: 5)
                    .shadow(color: Color(hex: "#34D399").opacity(0.8), radius: 3)
                    .padding(.top, 7)
                    .padding(.trailing, 8)
            }
        }
        .background(
            shape.fill(Color.white.opacity(isLit ? 0.24 : 0.11))
        )
        .overlay(
            shape.strokeBorder(Color.white.opacity(isLit ? 0.26 : 0.08), lineWidth: 0.75)
        )
        .scaleEffect(isLit ? 0.965 : 1.0)
        .animation(.spring(response: 0.18, dampingFraction: 0.78), value: isLit)
    }

    private func verticalSliderTile<Icon: View>(
        level: Double,
        isActive: Bool,
        overshoot: Double,
        percentText: String,
        radii: RectangleCornerRadii,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        let clamped = min(1, max(0, level))
        let shape = UnevenRoundedRectangle(cornerRadii: radii, style: .continuous)
        let stretchY = 1.0 + abs(overshoot) * 0.09
        let shiftY = -overshoot * 9.0
        let iconView = icon()

        return GeometryReader { geo in
            let fillHeight = geo.size.height * clamped
            ZStack(alignment: .bottom) {
                // Dark matte slider track
                shape.fill(Color.white.opacity(0.085))

                // Control Center neutral-gray bottom-up fill
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isActive ? 0.42 : 0.30),
                                Color.white.opacity(isActive ? 0.32 : 0.22)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(alignment: .top) {
                        if fillHeight > 2 {
                            Rectangle()
                                .fill(Color.white.opacity(isActive ? 0.35 : 0.18))
                                .frame(height: 1)
                        }
                    }
                    .frame(height: fillHeight)

                // Crisp % readout at top ONLY while actively sliding
                VStack {
                    Text(percentText)
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.top, 7)
                        .opacity(isActive ? 1 : 0)
                        .animation(.easeOut(duration: 0.14), value: isActive)
                    Spacer()
                }

                // Centered icon
                VStack {
                    Spacer()
                    iconView
                    Spacer()
                }
            }
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(Color.white.opacity(isActive ? 0.26 : 0.08), lineWidth: 0.75)
            )
            .scaleEffect(x: 1.0, y: stretchY, anchor: overshoot >= 0 ? .bottom : .top)
            .offset(y: shiftY)
            .animation(.spring(response: 0.2, dampingFraction: 0.75), value: overshoot)
        }
        .frame(width: 44)
    }

    @ViewBuilder
    private var centerGestureCanvas: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack {
            shape.fill(Color.white.opacity(0.055))

            // Tapered luminous comet-trail stroke + dual-ring live finger puck
            GeometryReader { proxy in
                let w = proxy.size.width
                let h = proxy.size.height

                Canvas { context, size in
                    let pts = service.strokePoints
                    guard pts.count >= 2 else { return }
                    for i in 1..<pts.count {
                        let t = Double(i) / Double(pts.count)
                        let p0 = mapToCenterCanvas(pts[i - 1], width: size.width, height: size.height)
                        let p1 = mapToCenterCanvas(pts[i], width: size.width, height: size.height)
                        var seg = Path()
                        seg.move(to: p0)
                        seg.addLine(to: p1)
                        context.stroke(
                            seg,
                            with: .color(Color(hex: "#DCEBFF").opacity(0.18 + t * 0.78)),
                            style: StrokeStyle(lineWidth: 1.6 + t * 3.4, lineCap: .round, lineJoin: .round)
                        )
                    }
                }
                .shadow(color: Color(hex: "#93C5FD").opacity(0.45), radius: 5)

                if let finger = service.liveFingerPoint, service.activeSlider == nil && service.highlightedTopButton == nil {
                    let pos = mapToCenterCanvas(finger, width: w, height: h)
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.22))
                            .frame(width: 34, height: 34)
                        Circle()
                            .fill(Color.white.opacity(0.92))
                            .frame(width: 20, height: 20)
                    }
                    .position(pos)
                }
            }

            // Pause-to-peek ultra-subtle gesture chips (only after idle pause, vanishes on touch)
            if service.showGhostHints && service.feedbackMessage == nil && service.strokePoints.isEmpty {
                VStack {
                    Spacer()
                    let enabled = Array(service.gestureBindings.filter(\.isEnabled).prefix(4))
                    HStack(spacing: 5) {
                        ForEach(enabled) { binding in
                            HStack(spacing: 3) {
                                Text(binding.symbolLabel)
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.84))
                                Text(binding.target.displayTitle)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.54))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6)
                            )
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 9)
                }
                .transition(.opacity.combined(with: .offset(y: 4)))
            }

            // Centered confirmation pill (with actual App icon for app-launch gestures)
            if let msg = service.feedbackMessage {
                HStack(spacing: 6) {
                    if let appPath = service.feedbackAppPath {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: appPath))
                            .resizable()
                            .frame(width: 16, height: 16)
                    } else if let symbol = service.feedbackSymbol {
                        Image(systemName: symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                    Text(verbatim: msg)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.72), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
                .transition(.scale(scale: 0.92).combined(with: .opacity))
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75))
        .offset(x: shakeOffset)
        .animation(.easeOut(duration: 0.22), value: service.showGhostHints)
        .animation(.spring(response: 0.2, dampingFraction: 0.8), value: service.feedbackMessage)
        .onChange(of: service.missShakeCounter) { _, _ in
            Task { @MainActor in
                withAnimation(.linear(duration: 0.055)) { shakeOffset = -4.5 }
                try? await Task.sleep(for: .milliseconds(55))
                withAnimation(.linear(duration: 0.055)) { shakeOffset = 4.5 }
                try? await Task.sleep(for: .milliseconds(55))
                withAnimation(.linear(duration: 0.055)) { shakeOffset = -2.5 }
                try? await Task.sleep(for: .milliseconds(55))
                withAnimation(.spring(response: 0.14, dampingFraction: 0.8)) { shakeOffset = 0 }
            }
        }
    }

    /// Maps full-trackpad normalized coordinates (`x` in `0.14...0.86`, `y` in `0...0.78`) cleanly into the center tile.
    private func mapToCenterCanvas(_ pt: CGPoint, width: CGFloat, height: CGFloat) -> CGPoint {
        let nx = min(1, max(0, (pt.x - 0.14) / 0.72))
        let ny = min(1, max(0, pt.y / 0.78))
        return CGPoint(x: nx * width, y: (1 - ny) * height)
    }
}

private struct TrackpadPermissionGuideView: View {
    let service: TrackpadControlService

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: service.permissionJustGranted ? "checkmark.circle.fill" : "hand.point.up.left.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(service.permissionJustGranted ? Color(hex: "#30D158") : Color(hex: "#4AA8FF"))
                Text(service.permissionJustGranted ? "Trackpad Control Ready" : "Enable Trackpad Control")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    service.dismissPermissionGuide()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
            }

            if service.permissionJustGranted {
                Text("Permission granted. Hold \(service.triggerKey.displayName) anywhere to slide Brightness/Volume, tap media controls, or draw shapes.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.84))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Text("1. In System Settings → Privacy & Security → Device Control and Data Access (Accessibility), turn on Vela.")
                    Text("2. Return here — Vela activates automatically. Hold \(service.triggerKey.displayName) to use your trackpad.")
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.78))
                .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button {
                        service.openAccessibilitySettings()
                    } label: {
                        Text("Open Settings")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Color(hex: "#2D72FE"), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        service.resetAndRequestAccessibility()
                    } label: {
                        Text("Already ticked? Reset")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.72))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Spacer()
                    ProgressView().controlSize(.mini)
                }
            }
        }
        .padding(16)
        .frame(width: 392, height: 176, alignment: .topLeading)
        .glassEffect(.regular.tint(Color.black.opacity(0.68)), in: shape)
        .clipShape(shape)
        .environment(\.colorScheme, .dark)
    }
}
