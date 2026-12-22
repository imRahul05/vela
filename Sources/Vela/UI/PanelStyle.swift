import AppKit
import SwiftUI

/// The dark look shared by the menu bar panel and the Settings window.
enum PanelStyle {
    static let accent = Color(hex: "#4AA8FF")
    static let text = Color.white.opacity(0.93)
    /// Kept at 4.5:1 or better on the panel and its cards, even over a white window.
    static let secondary = Color(.sRGB, red: 235 / 255, green: 235 / 255, blue: 245 / 255, opacity: 0.78)
    static let ok = Color(hex: "#90E89C")
    static let card = Color.white.opacity(0.05)
    static let raised = Color.white.opacity(0.09)
    static let line = Color.white.opacity(0.08)
    static let wallpaper = LinearGradient(colors: [Color(hex: "#1D5BD6"), Color(hex: "#0F2A66"), Color(hex: "#7B2FBF")],
                                          startPoint: .bottomLeading, endPoint: .topTrailing)
}

/// Blur of whatever is behind the window under a dark layer. Opaque with Reduce Transparency or Increase Contrast.
struct PanelBackground: View {
    var radius: CGFloat = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let solid = reduceTransparency || contrast == .increased
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            if !solid { BehindWindowBlur(radius: radius) }
            shape.fill(Color(hex: "#1E1E20").opacity(solid ? 1 : 0.88))
        }
    }
}

private struct BehindWindowBlur: NSViewRepresentable {
    let radius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.state = .active
        if radius > 0 {
            // The blur is drawn by the window server, so SwiftUI clipping does not round it.
            let cap = (radius * 1.6).rounded(.up)
            let mask = NSImage(size: NSSize(width: cap * 2 + 1, height: cap * 2 + 1), flipped: false) { rect in
                NSBezierPath(cgPath: RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath).fill()
                return true
            }
            mask.capInsets = NSEdgeInsets(top: cap, left: cap, bottom: cap, right: cap)
            view.maskImage = mask
        }
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// A white glyph on a small gradient square.
struct IconTile: View {
    struct Art {
        let glyph: Text
        let top: String
        let bottom: String

        init(_ symbol: String, _ top: String, _ bottom: String) {
            self.init(glyph: Text(Image(systemName: symbol)), top, bottom)
        }

        init(glyph: Text, _ top: String, _ bottom: String) {
            self.glyph = glyph
            self.top = top
            self.bottom = bottom
        }
    }

    let art: Art
    var size: CGFloat = 26

    var body: some View {
        art.glyph
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [Color(hex: art.top), Color(hex: art.bottom)], startPoint: .top, endPoint: .bottom),
                        in: .rect(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Capsule button, also used for the segments of a choice.
struct PillButtonStyle: ButtonStyle {
    var fill = PanelStyle.raised
    var height: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .frame(minHeight: height)
            .capsuleChip(fill, h: 13, v: 0)
            .brightness(configuration.isPressed ? 0.12 : 0)
    }
}

/// The system switch ignored the accent tint and drew on and off in the same grey, so this draws it.
/// VoiceOver still gets a real switch, and the button keeps keyboard focus.
struct BlueSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule()
                .fill(configuration.isOn ? PanelStyle.accent : .white.opacity(0.16))
                .frame(width: 40, height: 24)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).padding(2).shadow(radius: 1, y: 1)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isOn)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}
