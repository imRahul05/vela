import SwiftUI

/// Contained, zero-overflow charging border system that traces the exact active notch geometry
/// (concave ears for `.notch`, crisp corners for `.square`, full pill for `.pill`) in lockstep
/// with SwiftUI's morph spring — zero drift during width/height transitions.
struct ChargingBorderOverlay: View {
    let topEarRadius: CGFloat
    let topCornerRadius: CGFloat
    let bottomCornerRadius: CGFloat
    let isThunderActive: Bool
    let chargeProgress: Double?
    let surgeTrigger: Int
    var isFullyCharged: Bool = false

    @State private var surgePulse: Double = 0

    private var thunderBaseColor: Color {
        isFullyCharged ? Color(hex: "#10B981") : Color(hex: "#2563EB")
    }

    private var thunderGlowColor: Color {
        isFullyCharged ? Color(hex: "#34D399") : Color(hex: "#38BDF8")
    }

    private var trackShape: NotchChargeTrackShape {
        NotchChargeTrackShape(
            topEarRadius: topEarRadius,
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomCornerRadius
        )
    }

    var body: some View {
        ZStack {
            // 1. Static percentage-based edge progress indicator (0% CPU, shown while charging < 100%)
            if let progress = chargeProgress, !isThunderActive {
                let fillColor: Color = progress < 0.20 ? Color(hex: "#FBBF24") : Color(hex: "#38BDF8")
                trackShape
                    .trim(from: 0, to: CGFloat(min(max(progress, 0.02), 1.0)))
                    .stroke(
                        LinearGradient(
                            colors: [fillColor.opacity(0.65), Color(hex: "#7DD3FC"), Color.white.opacity(0.92)],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
                    )
                    .animation(.easeInOut(duration: 0.45), value: progress)
                    .transition(.opacity)
            }

            // 2. Brief ~4.5s plug-in electric pulse strictly locked to the exact notch contour
            if isThunderActive {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    let phase = (t * 0.68).truncatingRemainder(dividingBy: 1.0)
                    let span: CGFloat = 0.34
                    let startA = CGFloat(phase)
                    let endA = min(1.0, startA + span)
                    let wrapEnd = max(0.0, (startA + span) - 1.0)

                    ZStack {
                        // Subtle charged rim track
                        trackShape
                            .stroke(
                                thunderBaseColor.opacity(0.42 + surgePulse * 0.35),
                                style: StrokeStyle(lineWidth: 2.4 + surgePulse * 0.7, lineCap: .round, lineJoin: .round)
                            )

                        // Primary traveling electric glow + crisp white core
                        electricArc(from: startA, to: endA)
                        if wrapEnd > 0.01 {
                            electricArc(from: 0, to: wrapEnd)
                        }
                    }
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .onChange(of: surgeTrigger) { _, _ in
            surgePulse = 1.0
            withAnimation(.easeOut(duration: 0.8)) {
                surgePulse = 0.0
            }
        }
    }

    @ViewBuilder
    private func electricArc(from start: CGFloat, to end: CGFloat) -> some View {
        trackShape
            .trim(from: start, to: end)
            .stroke(
                thunderGlowColor.opacity(0.92),
                style: StrokeStyle(lineWidth: 3.0, lineCap: .round, lineJoin: .round)
            )
            .blur(radius: 1.4)

        trackShape
            .trim(from: start, to: end)
            .stroke(
                Color.white.opacity(0.96),
                style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round)
            )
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

/// Dynamic-Island-style charging drop-down shown briefly (~4.5s) below the collapsed hardware notch on plug-in.
/// Pure SwiftUI vector shapes & springs — ~0 KB size impact and 0% CPU once dismissed.
struct ChargingDropDownView: View {
    let batteryLevel: Int?
    let timeToFullMinutes: Int?
    let surgeTrigger: Int
    let animateMotion: Bool

    @State private var animatedFraction: CGFloat = 0
    @State private var shimmerPhase: CGFloat = -0.35

    private var clampedPercent: Int {
        min(100, max(0, batteryLevel ?? 100))
    }

    private var targetFraction: CGFloat {
        CGFloat(clampedPercent) / 100.0
    }

    private var isFull: Bool {
        clampedPercent >= 100
    }

    private var isLow: Bool {
        clampedPercent <= 20
    }

    private var barColors: [Color] {
        if isFull {
            return [Color(hex: "#10B981"), Color(hex: "#34D399"), Color(hex: "#6EE7B7")]
        }
        if isLow {
            return [Color(hex: "#F97316"), Color(hex: "#FBBF24")]
        }
        return [Color(hex: "#10B981"), Color(hex: "#34D399"), Color(hex: "#38BDF8")]
    }

    private var glowColor: Color {
        if isFull { return Color(hex: "#34D399") }
        if isLow { return Color(hex: "#F59E0B") }
        return Color(hex: "#34D399")
    }

    private var formattedTimeLeft: String? {
        guard !isFull, let mins = timeToFullMinutes, mins > 0 else { return nil }
        let hours = mins / 60
        let rem = mins % 60
        if hours > 0 {
            return rem > 0 ? "\(hours)h \(rem)m left" : "\(hours)h left"
        }
        return "\(mins)m left"
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 7) {
                NotchBotDoodleView(
                    status: .working,
                    accentHex: "#34D399",
                    compact: false,
                    isCharging: true,
                    animateMotion: animateMotion
                )

                HStack(spacing: 4) {
                    Text(isFull ? "Fully Charged" : "Charging")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(isFull ? Color(hex: "#6EE7B7") : .white.opacity(0.92))
                        .lineLimit(1)

                    if let timeLeft = formattedTimeLeft {
                        Text("· \(timeLeft)")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.48))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                HStack(spacing: 3) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 9.5, weight: .black))
                        .foregroundStyle(glowColor)
                        .shadow(color: glowColor.opacity(0.75), radius: 3)

                    Text("\(clampedPercent)%")
                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(isFull ? Color(hex: "#6EE7B7") : .white)
                        .fixedSize()
                }
            }

            // Sleek animated progress bar
            GeometryReader { geo in
                let fillWidth = max(6, geo.size.width * animatedFraction)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.11))

                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: barColors,
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: fillWidth)
                        .overlay(
                            // Subtle charging energy sweep across the filled bar
                            GeometryReader { fillGeo in
                                LinearGradient(
                                    colors: [.clear, Color.white.opacity(isFull ? 0.38 : 0.55), .clear],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: max(24, fillGeo.size.width * 0.28))
                                .offset(x: shimmerPhase * fillGeo.size.width)
                            }
                            .clipShape(Capsule())
                        )
                        .shadow(color: glowColor.opacity(isFull ? 0.7 : 0.55), radius: isFull ? 5 : 4)
                }
            }
            .frame(height: 5.5)
        }
        .padding(.horizontal, 14)
        .padding(.top, 2)
        .padding(.bottom, 9)
        .onAppear {
            triggerFillAnimation()
        }
        .onChange(of: surgeTrigger) { _, _ in
            triggerFillAnimation()
        }
        .onChange(of: clampedPercent) { _, _ in
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                animatedFraction = targetFraction
            }
        }
    }

    private func triggerFillAnimation() {
        animatedFraction = 0.04
        shimmerPhase = -0.35
        withAnimation(.spring(response: 0.72, dampingFraction: 0.84).delay(0.06)) {
            animatedFraction = targetFraction
        }
        withAnimation(.easeInOut(duration: 1.55).repeatCount(2, autoreverses: false).delay(0.35)) {
            shimmerPhase = 1.25
        }
    }
}
