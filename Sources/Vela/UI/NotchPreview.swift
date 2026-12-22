import SwiftUI
import VelaCore

enum NotchScene {
    case hover, hub, peek, idle, charge, tab, music, ask, done, dnd, shelf
}

/// A still miniature of the notch showing what the last changed setting does.
struct NotchPreview: View {
    let store: VelaStore
    let scene: NotchScene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shown: NotchScene {
        switch scene {
        case .hover: store.hoverAction == .expand ? .hub : store.hoverAction == .peek ? .peek : .idle
        case .shelf where !ShareShelfModel.shared.shelfEnabled: .idle
        default: scene
        }
    }

    private var size: CGSize {
        switch shown {
        case .hub:
            CGSize(width: 370 + min(max(store.notchWidthOffset, -50), 120), height: 118 + min(max(store.notchHeightOffset, -10), 14))
        case .ask where store.approvalPromptStyle == .expanded: CGSize(width: 340, height: 138)
        case .ask, .peek, .done, .tab: CGSize(width: 330, height: 26)
        case .shelf: CGSize(width: 350, height: 108)
        case .dnd: CGSize(width: 290, height: 26)
        case .charge: CGSize(width: 260, height: 26)
        case .music: CGSize(width: 240, height: 26)
        default: CGSize(width: 210, height: 26)
        }
    }

    private var caption: String {
        func onOff(_ on: Bool) -> String { on ? "on" : "off" }
        switch scene {
        case .hover:
            return "On hover: " + (store.hoverAction == .expand ? "Vela opens" : store.hoverAction == .peek ? "one line" : "nothing happens")
        case .hub:
            return "Size: \(store.activeNotchSizePreset?.displayName ?? "Custom"), batteries \(onOff(store.showHeaderBatteries))"
        case .idle: return "Shape: \(store.notchShapeStyle.displayName)"
        case .charge: return "Charging border: \(onOff(store.chargingBorderEnabled))"
        case .tab: return "Active browser tab: \(onOff(store.activeTabPeekEnabled))"
        case .music: return store.nowPlayingStyle == .bubble ? "Music: separate bubble" : "Music: in the notch"
        case .ask: return "Approval: " + (store.approvalPromptStyle == .compact ? "Compact" : "Expanded")
        case .done: return "A finished task"
        case .dnd: return "Do Not Disturb is \(onOff(store.isDoNotDisturb))"
        case .shelf: return ShareShelfModel.shared.shelfEnabled ? "When you drag a file here" : "Share Shelf is off"
        case .peek: return ""
        }
    }

    var body: some View {
        let size = size
        let style = store.notchShapeStyle
        let radius: CGFloat = style == .square ? 4 : size.height > 30 ? 20 : 13
        let shape = NotchEarShape(topEarRadius: style == .notch ? 6 : 0, topCornerRadius: style == .pill ? radius : 0, bottomCornerRadius: radius)
        let glow = shown == .charge && store.chargingBorderEnabled
        let morph = VelaMotion.morph(reduceMotion: reduceMotion)

        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(hex: "#2A59C4"), Color(hex: "#171A2C"), Color(hex: "#6D35AD")],
                           startPoint: .bottomLeading, endPoint: .topTrailing)
            content
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(.black, in: shape)
                .clipShape(shape)
                .overlay { if glow { shape.stroke(.green, lineWidth: 2).shadow(color: .green, radius: 8) } }
                .overlay(alignment: .trailing) {
                    if shown == .music && store.nowPlayingStyle == .bubble {
                        HStack(spacing: 8) { art; indicator }.capsuleChip(.black, h: 10, v: 4).offset(x: 68)
                    }
                }
                .padding(.top, style == .pill ? 6 : 0)
        }
        .frame(height: 164)
        .overlay(alignment: .bottomLeading) {
            Text(caption).font(.system(size: 11.5, weight: .medium)).capsuleChip(.black.opacity(0.5), h: 10, v: 3).padding(11)
        }
        .clipShape(.rect(cornerRadius: 16))
        .foregroundStyle(.white)
        .font(.system(size: 10.5, weight: .semibold))
        .animation(morph, value: size)
        .animation(morph, value: style)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Notch preview. \(caption)")
    }

    private var art: some View {
        LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing)
            .frame(width: 16, height: 16)
            .clipShape(.rect(cornerRadius: 5))
    }

    private var indicator: some View {
        Image(systemName: store.nowPlayingIndicator == .stillBars ? "chart.bar.fill" : store.nowPlayingIndicator == .movingBars ? "waveform" : "music.note")
            .foregroundStyle(.orange)
    }

    @ViewBuilder private var content: some View {
        switch shown {
        case .hub:
            VStack(spacing: 7) {
                HStack(spacing: 5) {
                    Text("Vela").font(.system(size: 11, weight: .bold))
                    Spacer()
                    if store.showHeaderBatteries {
                        ForEach(["Mac 82%", "AirPods 64%"], id: \.self) { Text($0).capsuleChip(.white.opacity(0.14), h: 7, v: 1) }
                    }
                }
                session("Claude Code", "Running tests", .orange)
                session("Codex", "Writing a migration", .blue)
            }
            .padding(.horizontal, 16)
            .padding(.top, 9)
        case .ask where store.approvalPromptStyle == .expanded:
            VStack(alignment: .leading, spacing: 8) {
                Text("Claude Code wants to run a command")
                Text("npm test").font(.system(size: 10.5, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .roundedFill(.white.opacity(0.1), radius: 7, h: 9, v: 5)
                HStack { Spacer(); answers }
            }
            .padding(.horizontal, 20)
            .padding(.top, 32)
        case .shelf:
            HStack(spacing: 8) {
                ForEach(["AirDrop", "Messages", "LocalDrop"], id: \.self) { name in
                    Text(name).frame(maxWidth: .infinity, minHeight: 52)
                        .background(name == "LocalDrop" ? Color.blue.opacity(0.35) : .white.opacity(0.12), in: .rect(cornerRadius: 10))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 34)
        case .ask: line { Text("Run npm test?"); Spacer(); answers }
        case .music where store.nowPlayingStyle == .inNotch:
            line {
                if store.nowPlayingWingLayout != .rightOnly { art }
                Spacer()
                if store.nowPlayingWingLayout != .leftOnly { indicator }
            }
        case .peek: status(.orange, "Claude Code", "Running tests")
        case .done: status(.green, "Claude Code", "All 24 tests passed")
        case .tab: status(.blue, "Safari", store.activeTabPeekEnabled ? "github.com" : "Hidden")
        case .dnd: status(store.isDoNotDisturb ? .red : .green, "", store.isDoNotDisturb ? "Alerts paused" : "Alerts on")
        case .charge: status(.green, "", "82%")
        default: status(.orange, "", "2")
        }
    }

    private var answers: some View {
        HStack(spacing: 5) {
            Text("Deny").capsuleChip(.white.opacity(0.18), h: 9, v: 2)
            Text("Allow").capsuleChip(.blue, h: 9, v: 2)
        }
    }

    private func line(@ViewBuilder _ items: () -> some View) -> some View {
        HStack(spacing: 7, content: items).padding(.horizontal, 14).frame(height: 26)
    }

    private func status(_ dot: Color, _ left: String, _ right: String) -> some View {
        line {
            Circle().fill(dot).frame(width: 8, height: 8)
            Text(left)
            Spacer()
            Text(right).foregroundStyle(.white.opacity(0.8))
        }
    }

    private func session(_ name: String, _ task: String, _ dot: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(dot).frame(width: 8, height: 8)
            Text(name)
            Text(task).foregroundStyle(.white.opacity(0.7))
            Spacer()
        }
        .roundedFill(.white.opacity(0.1), radius: 9, h: 9, v: 6)
    }
}
