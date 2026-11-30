import SwiftUI
import VelaCore

/// Expressive, minimalist geometric Vela status glyph.
/// Only animates when status is active (`working` / `needsAttention`) to keep idle CPU at 0%.
public struct StatusGlyphView: View {
    public let status: AgentStatus
    public var accentHex: String? = nil
    public var size: CGFloat = 14

    @State private var pulse = false

    public init(status: AgentStatus, accentHex: String? = nil, size: CGFloat = 14) {
        self.status = status
        self.accentHex = accentHex
        self.size = size
    }

    private var tint: Color {
        switch status {
        case .idle:
            return Color.white.opacity(0.45)
        case .working:
            return accentHex.map(Color.init(hex:)) ?? Color(hex: "#6EA8FF")
        case .needsAttention:
            return Color(hex: "#FBBF24")
        case .done:
            return Color(hex: "#34D399")
        case .error:
            return Color(hex: "#F87171")
        }
    }

    private var shouldAnimate: Bool {
        status == .working || status == .needsAttention
    }

    public var body: some View {
        ZStack {
            if shouldAnimate {
                Circle()
                    .fill(tint.opacity(pulse ? 0.08 : 0.32))
                    .frame(width: size * 1.65, height: size * 1.65)
                    .scaleEffect(pulse ? 1.18 : 0.86)
            }

            Circle()
                .fill(
                    RadialGradient(
                        colors: [tint, tint.opacity(0.65)],
                        center: .topLeading,
                        startRadius: 1,
                        endRadius: size
                    )
                )
                .frame(width: size * 0.68, height: size * 0.68)
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5)
                )
        }
        .frame(width: size * 1.7, height: size * 1.7)
        .onAppear { updateAnimation() }
        .onChange(of: status) { _, _ in updateAnimation() }
    }

    private func updateAnimation() {
        if shouldAnimate {
            withAnimation(.easeInOut(duration: status == .needsAttention ? 0.9 : 1.4).repeatForever(autoreverses: true)) {
                pulse = true
            }
        } else {
            withAnimation(.easeOut(duration: 0.25)) {
                pulse = false
            }
        }
    }
}

/// Represents one live agent group in the collapsed notch wing (1 icon per agent + optional ×N count pill).
public struct LiveBotBadge: Identifiable, Equatable, Sendable {
    public let id: String
    public let adapterId: String
    public let status: AgentStatus
    public let accentHex: String
    public let count: Int
    public let phaseDelay: Double

    public init(
        id: String,
        adapterId: String = "",
        status: AgentStatus,
        accentHex: String,
        count: Int = 1,
        phaseDelay: Double = 0
    ) {
        self.id = id
        self.adapterId = adapterId.isEmpty ? id : adapterId
        self.status = status
        self.accentHex = accentHex
        self.count = max(1, count)
        self.phaseDelay = phaseDelay
    }
}

/// Renders 1–3 grouped agent bot faces side-by-side (`[AG ×3] [CC]`) with optional `+K` overflow pill.
public struct MultiAgentNotchBotsView: View {
    public let bots: [LiveBotBadge]
    public var overflowCount: Int = 0
    public var isCharging: Bool = false
    public var animateMotion: Bool = true
    public var onTapBot: ((LiveBotBadge) -> Void)? = nil

    public init(
        bots: [LiveBotBadge],
        overflowCount: Int = 0,
        isCharging: Bool = false,
        animateMotion: Bool = true,
        onTapBot: ((LiveBotBadge) -> Void)? = nil
    ) {
        self.bots = bots
        self.overflowCount = overflowCount
        self.isCharging = isCharging
        self.animateMotion = animateMotion
        self.onTapBot = onTapBot
    }

    public var body: some View {
        HStack(spacing: 5) {
            ForEach(bots.prefix(3)) { bot in
                HStack(spacing: 3) {
                    ZStack {
                        if bot.count > 1 {
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .fill(Color(hex: bot.accentHex).opacity(0.14))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                        .strokeBorder(Color(hex: bot.accentHex).opacity(0.45), lineWidth: 0.75)
                                )
                                .frame(width: bots.count > 1 ? 18 : 22, height: bots.count > 1 ? 12 : 14)
                                .offset(x: 2, y: -1.5)
                        }

                        NotchBotDoodleView(
                            status: bot.status,
                            accentHex: bot.accentHex,
                            compact: bots.count > 1,
                            phaseDelay: bot.phaseDelay,
                            isCharging: isCharging,
                            animateMotion: animateMotion
                        )
                        .id("\(bot.id)-\(animateMotion)")
                    }

                    if bot.count > 1 {
                        Text("×\(String(bot.count))")
                            .font(.system(size: 8.5, weight: .bold, design: .rounded))
                            .foregroundStyle(bot.status == .needsAttention ? Color(hex: "#FBBF24") : Color(hex: bot.accentHex))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(
                                (bot.status == .needsAttention ? Color(hex: "#FBBF24") : Color(hex: bot.accentHex)).opacity(0.16),
                                in: Capsule()
                            )
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    onTapBot?(bot)
                }
            }

            if overflowCount > 0 {
                Text("+\(String(overflowCount))")
                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background(Color.white.opacity(0.14), in: Capsule())
            }
        }
    }
}

/// Compact animated red recording waveform pill shown in the collapsed Notch whenever Meeting Transcriber is active.
public struct MeetingRecWaveView: View {
    public let audioLevel: Double

    @State private var pulse = false

    public init(audioLevel: Double) {
        self.audioLevel = audioLevel
    }

    public var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Color(hex: "#EF4444"))
                .frame(width: 6, height: 6)
                .shadow(color: Color(hex: "#EF4444").opacity(pulse ? 0.9 : 0.35), radius: pulse ? 4 : 1)
                .scaleEffect(pulse ? 1.15 : 0.85)

            HStack(spacing: 1.5) {
                ForEach(0..<4, id: \.self) { idx in
                    let base: CGFloat = idx == 1 || idx == 2 ? 7 : 4.5
                    let boost = CGFloat(audioLevel) * (idx % 2 == 0 ? 5.5 : 7.5)
                    Capsule()
                        .fill(Color(hex: "#FCA5A5"))
                        .frame(width: 2, height: min(12, max(3, base + boost)))
                }
            }
            .animation(.easeOut(duration: 0.1), value: audioLevel)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Color(hex: "#EF4444").opacity(0.18), in: Capsule())
        .overlay(Capsule().strokeBorder(Color(hex: "#EF4444").opacity(0.45), lineWidth: 0.75))
        .onAppear {
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

/// Cute, minimalist glowing bot doodle that lives in the notch wing while any agent is working, charging, or alerting.
/// Zero CPU when idle (only animates during active `working`, `needsAttention`, or `isCharging` states).
public struct NotchBotDoodleView: View {
    public let status: AgentStatus
    public var accentHex: String? = nil
    public var compact: Bool = false
    public var phaseDelay: Double = 0
    public var isCharging: Bool = false
    public var animateMotion: Bool = true

    @State private var lookShift: CGFloat = 0
    @State private var bob: CGFloat = 0
    @State private var chargeGlow: Bool = false

    public init(
        status: AgentStatus,
        accentHex: String? = nil,
        compact: Bool = false,
        phaseDelay: Double = 0,
        isCharging: Bool = false,
        animateMotion: Bool = true
    ) {
        self.status = status
        self.accentHex = accentHex
        self.compact = compact
        self.phaseDelay = phaseDelay
        self.isCharging = isCharging
        self.animateMotion = animateMotion
    }

    private var eyeColor: Color {
        if isCharging {
            return Color(hex: "#34D399")
        }
        switch status {
        case .working:
            return accentHex.map(Color.init(hex:)) ?? Color(hex: "#6EA8FF")
        case .needsAttention:
            return Color(hex: "#FBBF24")
        case .done:
            return Color(hex: "#34D399")
        case .error:
            return Color(hex: "#F87171")
        case .idle:
            return Color.white.opacity(0.65)
        }
    }

    private var borderColor: Color {
        if isCharging {
            return Color(hex: "#34D399")
        }
        // Keep the agent's signature accent visible even when waiting for input
        if status == .needsAttention, let hex = accentHex {
            return Color(hex: hex)
        }
        return eyeColor
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: compact ? 4.5 : 5.5, style: .continuous)
                .fill(borderColor.opacity(isCharging ? (chargeGlow ? 0.36 : 0.20) : (status == .idle ? 0.12 : 0.22)))
                .overlay(
                    RoundedRectangle(cornerRadius: compact ? 4.5 : 5.5, style: .continuous)
                        .strokeBorder(borderColor.opacity(isCharging ? 0.95 : (status == .idle ? 0.35 : 0.85)), lineWidth: isCharging ? 1.1 : 0.9)
                )
                .shadow(color: isCharging ? Color(hex: "#34D399").opacity(chargeGlow ? 0.85 : 0.35) : .clear, radius: chargeGlow ? 5 : 2)
                .frame(width: compact ? 18 : 22, height: compact ? 12 : 14)

            if isCharging {
                // Supercharged electric green lightning eyes!
                HStack(spacing: compact ? 2 : 3) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: compact ? 6.5 : 7.5, weight: .black))
                        .foregroundStyle(Color(hex: "#6EE7B7"))
                    Image(systemName: "bolt.fill")
                        .font(.system(size: compact ? 6.5 : 7.5, weight: .black))
                        .foregroundStyle(Color(hex: "#6EE7B7"))
                }
                .scaleEffect(chargeGlow ? 1.12 : 0.94)
            } else {
                HStack(spacing: compact ? 3 : 4) {
                    eyeView
                    eyeView
                }
                .offset(x: (status == .working && animateMotion) ? lookShift : 0)
            }
        }
        .offset(y: (animateMotion && (status == .working || isCharging)) ? bob : 0)
        .onAppear { syncAnimation() }
        .onChange(of: status) { _, _ in syncAnimation() }
        .onChange(of: isCharging) { _, _ in syncAnimation() }
        .onChange(of: animateMotion) { _, _ in syncAnimation() }
    }

    @ViewBuilder
    private var eyeView: some View {
        switch status {
        case .done:
            // Happy crescent / bright dot
            Capsule()
                .fill(eyeColor)
                .frame(width: 4.5, height: 2.2)
        case .needsAttention:
            Circle()
                .fill(eyeColor)
                .frame(width: 4.2, height: 4.2)
        case .error:
            RoundedRectangle(cornerRadius: 1)
                .fill(eyeColor)
                .frame(width: 4.2, height: 2.0)
        default:
            Capsule()
                .fill(eyeColor)
                .frame(width: 3.2, height: status == .working ? 5.2 : 3.2)
        }
    }

    private func syncAnimation() {
        var instant = Transaction()
        instant.disablesAnimations = true

        guard animateMotion else {
            withTransaction(instant) {
                lookShift = 0
                bob = 0
                chargeGlow = false
            }
            return
        }

        if isCharging {
            withTransaction(instant) {
                lookShift = 0
            }
            withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
                chargeGlow = true
            }
            withAnimation(.easeInOut(duration: 0.65).repeatForever(autoreverses: true)) {
                bob = -1.2
            }
        } else {
            chargeGlow = false
            if status == .working {
                withTransaction(instant) {
                    lookShift = -1.5
                    bob = 0
                }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true).delay(phaseDelay)) {
                    lookShift = 1.8
                }
                withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true).delay(phaseDelay)) {
                    bob = -1.1
                }
            } else {
                withTransaction(instant) {
                    lookShift = 0
                    bob = 0
                }
            }
        }
    }
}

private struct ParallelAgentPipView: View {
    let color: Color
    let delay: Double

    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 6, height: 6)
            .overlay(
                Circle()
                    .strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5)
            )
            .shadow(color: color.opacity(pulse ? 0.85 : 0.28), radius: pulse ? 3 : 1)
            .scaleEffect(pulse ? 1.12 : 0.84)
            .opacity(pulse ? 1.0 : 0.62)
            .onAppear {
                withAnimation(
                    .easeInOut(duration: 1.0)
                        .repeatForever(autoreverses: true)
                        .delay(delay)
                ) {
                    pulse = true
                }
            }
    }
}

public extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: UInt64
        switch cleaned.count {
        case 6:
            (r, g, b) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default:
            (r, g, b) = (110, 168, 255)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            opacity: 1.0
        )
    }
}
