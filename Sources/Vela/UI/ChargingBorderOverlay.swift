import SwiftUI

/// Shared single source of truth for dynamic battery-percentage colors across border, fill, and shadow.
enum BatteryFillTheme {
    static func accentColor(for percent: Int) -> Color {
        if percent >= 50 { return Color(hex: "#34D399") }
        if percent > 20 { return Color(hex: "#FBBF24") }
        return Color(hex: "#F87171")
    }

    static func gradientColors(for percent: Int) -> [Color] {
        if percent >= 50 {
            return [Color(hex: "#047857"), Color(hex: "#10B981"), Color(hex: "#34D399")]
        }
        if percent > 20 {
            return [Color(hex: "#B45309"), Color(hex: "#D97706"), Color(hex: "#FBBF24")]
        }
        return [Color(hex: "#991B1B"), Color(hex: "#DC2626"), Color(hex: "#F87171")]
    }
}

/// Contained, zero-overflow charging border system that traces the exact active notch geometry
/// (concave ears for `.notch`, crisp corners for `.square`, full pill for `.pill`) in lockstep
/// with SwiftUI's morph spring — completely steady, zero shaking, 0% CPU.
struct ChargingBorderOverlay: View {
    let topEarRadius: CGFloat
    let topCornerRadius: CGFloat
    let bottomCornerRadius: CGFloat
    let isThunderActive: Bool
    let chargeProgress: Double?
    var batteryLevel: Int? = nil

    private var trackShape: NotchChargeTrackShape {
        NotchChargeTrackShape(
            topEarRadius: topEarRadius,
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomCornerRadius
        )
    }

    private var dynamicChargeColor: Color {
        let pct = batteryLevel ?? Int((chargeProgress ?? 1.0) * 100)
        return BatteryFillTheme.accentColor(for: pct)
    }

    var body: some View {
        ZStack {
            // 1. Static percentage-based edge progress indicator (0% CPU, shown while charging < 100%)
            if let progress = chargeProgress, !isThunderActive {
                trackShape
                    .trim(from: 0, to: CGFloat(min(max(progress, 0.02), 1.0)))
                    .stroke(
                        dynamicChargeColor.opacity(0.75),
                        style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
                    )
                    .animation(.easeInOut(duration: 0.45), value: progress)
                    .transition(.opacity)
            }

            // 2. Calm, steady dynamic-color rim glow during the ~4.5s plug-in moment (no shaking/racing)
            if isThunderActive {
                trackShape
                    .stroke(
                        dynamicChargeColor.opacity(0.65),
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                    )
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Open contour tracing the exact left, bottom, and right edge of `NotchEarShape`
/// (including outward-flaring concave top ears in `.notch` mode, sharp corners in `.square`,
/// and full rounded contour in `.pill`).
struct NotchChargeTrackShape: Shape {
    let topEarRadius: CGFloat
    let topCornerRadius: CGFloat
    let bottomCornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let inset: CGFloat = 1.1
        let r = rect.insetBy(dx: inset, dy: inset)
        guard r.width > 16, r.height > 10 else { return Path() }

        // Floating Pill mode: trace full rounded contour cleanly
        if topCornerRadius > 0 {
            return RoundedRectangle(cornerRadius: max(0, bottomCornerRadius - inset), style: .continuous).path(in: r)
        }

        // Concave Notch mode: match NotchEarShape's exact outward-flaring top ears & bottom corners
        if topEarRadius > 0, r.width > topEarRadius * 2 + 12, r.height > topEarRadius + 8 {
            let ear = min(topEarRadius, r.height * 0.35)
            let br = min(bottomCornerRadius, min((r.width - ear * 2) * 0.45, r.height - ear))

            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: rect.minY + 0.5))
            p.addQuadCurve(
                to: CGPoint(x: r.minX + ear, y: rect.minY + ear),
                control: CGPoint(x: r.minX + ear, y: rect.minY + 0.5)
            )
            p.addLine(to: CGPoint(x: r.minX + ear, y: r.maxY - br))
            p.addQuadCurve(
                to: CGPoint(x: r.minX + ear + br, y: r.maxY),
                control: CGPoint(x: r.minX + ear, y: r.maxY)
            )
            p.addLine(to: CGPoint(x: r.maxX - ear - br, y: r.maxY))
            p.addQuadCurve(
                to: CGPoint(x: r.maxX - ear, y: r.maxY - br),
                control: CGPoint(x: r.maxX - ear, y: r.maxY)
            )
            p.addLine(to: CGPoint(x: r.maxX - ear, y: rect.minY + ear))
            p.addQuadCurve(
                to: CGPoint(x: r.maxX, y: rect.minY + 0.5),
                control: CGPoint(x: r.maxX - ear, y: rect.minY + 0.5)
            )
            return p
        }

        // Square mode: crisp open U-shape
        let br = min(bottomCornerRadius, r.width * 0.45, r.height * 0.65)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: rect.minY + 0.5))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - br))
        p.addQuadCurve(
            to: CGPoint(x: r.minX + br, y: r.maxY),
            control: CGPoint(x: r.minX, y: r.maxY)
        )
        p.addLine(to: CGPoint(x: r.maxX - br, y: r.maxY))
        p.addQuadCurve(
            to: CGPoint(x: r.maxX, y: r.maxY - br),
            control: CGPoint(x: r.maxX, y: r.maxY)
        )
        p.addLine(to: CGPoint(x: r.maxX, y: rect.minY + 0.5))
        return p
    }
}

/// Full-Notch Liquid Battery Fill (Concept 1): transforms the entire collapsed Notch into a clean,
/// native-feeling left-to-right liquid battery meter for ~4.5s on charger plug-in or low battery (<=20%).
/// Pure SwiftUI shapes — ~0 KB size impact and 0% CPU once dismissed.
struct FullNotchBatteryFillView: View {
    let batteryLevel: Int?
    let isPluggedIn: Bool
    let timeToFullMinutes: Int?
    let notchHeight: CGFloat
    var earInset: CGFloat = 0
    let surgeTrigger: Int

    @State private var animatedFraction: CGFloat = 0
    @State private var lowPulse: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var clampedPercent: Int {
        min(100, max(0, batteryLevel ?? 100))
    }

    private var targetFraction: CGFloat {
        CGFloat(clampedPercent) / 100.0
    }

    private var isLowBatteryAlert: Bool {
        !isPluggedIn && clampedPercent <= 20
    }

    private var gradientColors: [Color] {
        BatteryFillTheme.gradientColors(for: isLowBatteryAlert ? 14 : clampedPercent)
    }

    private var formattedTimeLeft: String? {
        guard isPluggedIn, clampedPercent < 100, let mins = timeToFullMinutes, mins > 0 else { return nil }
        let hours = mins / 60
        let rem = mins % 60
        if hours > 0 {
            return rem > 0 ? "\(hours)h \(rem)m left" : "\(hours)h left"
        }
        return "\(mins)m left"
    }

    private var captionText: String {
        if isLowBatteryAlert {
            return "Low Battery · Connect Charger"
        }
        if clampedPercent >= 100 {
            return "Fully Charged"
        }
        if let timeLeft = formattedTimeLeft {
            return "Charging · \(timeLeft)"
        }
        if clampedPercent <= 20 {
            return "Charging · Low"
        }
        return "Charging"
    }

    var body: some View {
        ZStack(alignment: .leading) {
            // Full-area left-to-right liquid fill across the entire Notch width & height
            GeometryReader { geo in
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: gradientColors,
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(0, geo.size.width * animatedFraction), height: geo.size.height)
                    .opacity(isLowBatteryAlert ? (lowPulse ? 0.62 : 0.92) : 1.0)
            }

            // Crisp text overlay (no lightning logo — clean % in right wing + status caption below camera)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Text("\(clampedPercent)%")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.45), radius: 2, y: 0.5)
                        .fixedSize()
                        .padding(.trailing, 12 + earInset)
                }
                .frame(height: notchHeight)

                HStack {
                    Spacer(minLength: 0)
                    Text(captionText)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.95))
                        .shadow(color: .black.opacity(0.45), radius: 2, y: 0.5)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(height: 16)
            }
        }
        .onAppear {
            triggerFill()
        }
        .onChange(of: surgeTrigger) { _, _ in
            triggerFill()
        }
        .onChange(of: clampedPercent) { _, _ in
            withAnimation(reduceMotion ? VelaMotion.fade : .easeOut(duration: 0.45)) {
                animatedFraction = targetFraction
            }
        }
    }

    private func triggerFill() {
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            animatedFraction = 0
            lowPulse = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            // Reduce Motion: short crossfade to the level instead of the sweep; no repeating low-battery pulse.
            withAnimation(reduceMotion ? VelaMotion.fade : .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.85)) {
                animatedFraction = targetFraction
            }
            if isLowBatteryAlert && !reduceMotion {
                withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                    lowPulse = true
                }
            }
        }
    }
}
