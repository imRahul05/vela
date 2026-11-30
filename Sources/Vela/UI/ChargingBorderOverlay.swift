import SwiftUI

/// Contained, zero-overflow charging border system that traces the exact active notch geometry
/// (concave ears for `.notch`, crisp corners for `.square`, full pill for `.pill`) in lockstep
/// with SwiftUI's morph spring — completely steady, zero shaking, 0% CPU.
struct ChargingBorderOverlay: View {
    let topEarRadius: CGFloat
    let topCornerRadius: CGFloat
    let bottomCornerRadius: CGFloat
    let isThunderActive: Bool
    let chargeProgress: Double?
    let surgeTrigger: Int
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
        if pct >= 50 { return Color(hex: "#34D399") }
        if pct > 20 { return Color(hex: "#FBBF24") }
        return Color(hex: "#F87171")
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

/// Compact, steady full-width dotted progress strip shown briefly (~4.5s) in the subtle bottom
/// extension below the collapsed hardware notch when the charger is plugged in.
/// Lights up sequentially left-to-right across the entire notch width with dynamic percentage colors.
struct ChargingDropDownView: View {
    let batteryLevel: Int?
    let surgeTrigger: Int

    @State private var litDotCount: Int = 0

    private let totalDots = 24

    private var clampedPercent: Int {
        min(100, max(0, batteryLevel ?? 100))
    }

    private var targetDots: Int {
        max(1, Int(round((Double(clampedPercent) / 100.0) * Double(totalDots))))
    }

    private var activeDotColor: Color {
        if clampedPercent >= 50 {
            return Color(hex: "#34D399") // Crisp emerald green (full green at 100%)
        }
        if clampedPercent > 20 {
            return Color(hex: "#FBBF24") // Warm amber
        }
        return Color(hex: "#F87171") // Low-battery coral red
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<totalDots, id: \.self) { index in
                let isLit = index < litDotCount
                Circle()
                    .fill(isLit ? activeDotColor : Color.white.opacity(0.14))
                    .frame(width: 4.5, height: 4.5)
                    .shadow(color: isLit ? activeDotColor.opacity(0.65) : .clear, radius: 2.5)
                    .animation(
                        .easeOut(duration: 0.18).delay(Double(index) * 0.025),
                        value: litDotCount
                    )

                if index < totalDots - 1 {
                    Spacer(minLength: 2)
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .onAppear {
            animateDots()
        }
        .onChange(of: surgeTrigger) { _, _ in
            animateDots()
        }
        .onChange(of: clampedPercent) { _, _ in
            litDotCount = targetDots
        }
    }

    private func animateDots() {
        litDotCount = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            litDotCount = targetDots
        }
    }
}
