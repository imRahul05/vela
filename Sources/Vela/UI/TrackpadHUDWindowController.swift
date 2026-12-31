import AppKit
import SwiftUI
import VelaCore

/// Translucent Liquid Glass HUD mirroring the physical MacBook trackpad while the trigger key is held.
/// Non-activating and click-through so it never steals focus from the frontmost app.
@MainActor
final class TrackpadHUDWindowController {
    private let service: TrackpadControlService
    private var panel: NSPanel?

    init(service: TrackpadControlService) {
        self.service = service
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
        let p = ensurePanel()
        p.ignoresMouseEvents = !interactive
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vf = screen.visibleFrame
            let size = interactive ? NSSize(width: 392, height: 176) : NSSize(width: 344, height: 232)
            let origin = NSPoint(x: vf.midX - size.width / 2, y: vf.minY + 34)
            p.setFrame(NSRect(origin: origin, size: size), display: true)
        }
        p.orderFrontRegardless()
    }

    private func hide() {
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 344, height: 232),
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
        let host = NSHostingView(rootView: TrackpadHUDView(service: service))
        host.sizingOptions = []
        p.contentView = host
        self.panel = p
        return p
    }
}

private struct TrackpadHUDView: View {
    let service: TrackpadControlService

    var body: some View {
        if service.isShowingPermissionGuide && !service.isArmed {
            TrackpadPermissionGuideView(service: service)
        } else {
            trackpadControlHUD
        }
    }

    @ViewBuilder private var trackpadControlHUD: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(spacing: 8) {
            ZStack {
                // Physical trackpad surface
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
                    )

                // Top media buttons bar
                VStack {
                    HStack(spacing: 6) {
                        ForEach(TrackpadControlLogic.TopButton.allCases, id: \.self) { btn in
                            let lit = service.highlightedTopButton == btn
                            HStack(spacing: 4) {
                                Image(systemName: btn.sfSymbol).font(.system(size: 9.5, weight: .semibold))
                                Text(btn.title).font(.system(size: 9.5, weight: .medium))
                            }
                            .foregroundStyle(lit ? .white : .white.opacity(0.68))
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .background(lit ? Color(hex: "#4AA8FF").opacity(0.35) : Color.white.opacity(0.06),
                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 42)
                    .padding(.top, 8)
                    Spacer()
                }

                // Left Brightness & Right Volume edge sliders
                HStack {
                    edgeSlider(
                        symbol: "sun.max.fill",
                        value: service.brightnessLevel,
                        accent: Color(hex: "#FBBF24"),
                        active: service.activeSlider == "brightness"
                    )
                    Spacer()
                    edgeSlider(
                        symbol: service.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        value: service.isMuted ? 0 : service.volumeLevel,
                        accent: Color(hex: "#4AA8FF"),
                        active: service.activeSlider == "volume"
                    )
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 26)

                // Bottom corners (Mute & Vela Hub)
                VStack {
                    Spacer()
                    HStack {
                        cornerBadge(symbol: service.isMuted ? "speaker.slash.fill" : "speaker.wave.1.fill",
                                    label: "Mute",
                                    lit: service.highlightedCorner == "mute")
                        Spacer()
                        cornerBadge(symbol: "sparkles",
                                    label: "Vela",
                                    lit: service.highlightedCorner == "hub")
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 7)
                }

                // Center drawing canvas (glowing unistroke trail + finger indicator)
                GeometryReader { proxy in
                    let w = proxy.size.width
                    let h = proxy.size.height

                    if service.strokePoints.count >= 2 {
                        Path { path in
                            for (idx, pt) in service.strokePoints.enumerated() {
                                let mapped = CGPoint(x: pt.x * w, y: (1 - pt.y) * h)
                                if idx == 0 { path.move(to: mapped) } else { path.addLine(to: mapped) }
                            }
                        }
                        .stroke(
                            LinearGradient(colors: [Color(hex: "#38BDF8"), Color(hex: "#6EA8FF")], startPoint: .leading, endPoint: .trailing),
                            style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round)
                        )
                        .shadow(color: Color(hex: "#4AA8FF").opacity(0.65), radius: 6)
                    }

                    if let finger = service.liveFingerPoint {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 9, height: 9)
                            .shadow(color: Color(hex: "#4AA8FF"), radius: 6)
                            .position(x: finger.x * w, y: (1 - finger.y) * h)
                    }
                }

                // Center feedback / hint label
                if let msg = service.feedbackMessage {
                    Text(verbatim: msg)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.72), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75))
                } else if service.strokePoints.isEmpty && service.activeSlider == nil {
                    Text("Draw O · V · Z · M · >")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.32))
                }
            }
            .frame(height: 178)

            // Footer status bar
            HStack(spacing: 6) {
                Text(service.triggerKey.displayName)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color(hex: "#4AA8FF").opacity(0.28), in: Capsule())
                Text("Slide edges · Tap top · Draw a shape")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.62))
                Spacer()
                Text("Esc")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.36))
            }
            .padding(.horizontal, 4)
        }
        .padding(12)
        .frame(width: 344, height: 232)
        .glassEffect(.regular.tint(Color.black.opacity(0.62)), in: shape)
        .clipShape(shape)
        .environment(\.colorScheme, .dark)
    }

    private func edgeSlider(symbol: String, value: Double, accent: Color, active: Bool) -> some View {
        VStack(spacing: 5) {
            Text("\(Int((value * 100).rounded()))")
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(active ? accent : .white.opacity(0.75))
            GeometryReader { geo in
                ZStack(alignment: .bottom) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule()
                        .fill(accent.opacity(active ? 1.0 : 0.72))
                        .frame(height: max(6, geo.size.height * value))
                }
            }
            .frame(width: 8)
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(active ? accent : .white.opacity(0.65))
        }
        .frame(width: 26)
    }

    private func cornerBadge(symbol: String, label: String, lit: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 8.5, weight: .semibold))
            Text(label).font(.system(size: 9, weight: .medium))
        }
        .foregroundStyle(lit ? .white : .white.opacity(0.5))
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(lit ? Color(hex: "#4AA8FF").opacity(0.34) : Color.white.opacity(0.05), in: Capsule())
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
