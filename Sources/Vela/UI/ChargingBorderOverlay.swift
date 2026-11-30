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

    @State private var surgePulse: Double = 0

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
                                Color(hex: "#2563EB").opacity(0.42 + surgePulse * 0.35),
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
                Color(hex: "#38BDF8").opacity(0.92),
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
private struct NotchChargeTrackShape: Shape {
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
