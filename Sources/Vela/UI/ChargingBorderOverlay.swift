import SwiftUI

/// Contained, zero-overflow charging border system for the notch edge:
/// 1. On charger plug-in (for ~4.5s): border thickens cleanly and a tight, high-voltage lightning bolt
///    travels strictly along the notch edge, then fades off automatically.
/// 2. While charging below 100%: a sleek, static (0% CPU) progress line traces the notch edge
///    proportional to the current battery percentage, disappearing automatically at 100%.
struct ChargingBorderOverlay: View {
    let bottomCornerRadius: CGFloat
    let isThunderActive: Bool
    let chargeProgress: Double?
    let surgeTrigger: Int

    @State private var surgePulse: Double = 0

    var body: some View {
        ZStack {
            // Static percentage-based edge progress indicator (0% CPU, shown while charging < 100%)
            if let progress = chargeProgress, !isThunderActive {
                NotchEdgeProgressLine(bottomCornerRadius: bottomCornerRadius, progress: progress)
                    .transition(.opacity)
            }

            // Brief ~4.5s plug-in thunder bolt traveling strictly along the thickened border edge
            if isThunderActive {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    let tick = Int(floor(t * 18.0))
                    // Smoothly sweeps the lightning bolt head around the U-shaped border edge
                    let headFraction = (t * 0.72).truncatingRemainder(dividingBy: 1.0)

                    Canvas { context, size in
                        let strokeInset: CGFloat = 1.5
                        let rect = CGRect(
                            x: strokeInset,
                            y: 0,
                            width: max(20, size.width - strokeInset * 2),
                            height: max(14, size.height - strokeInset)
                        )
                        let radius = min(bottomCornerRadius, rect.width * 0.45, rect.height * 0.65)
                        let perimeter = Self.sampleNotchPerimeter(rect: rect, bottomRadius: radius, samples: 84)
                        guard perimeter.count > 4 else { return }

                        let smoothTrack = Self.smoothPath(from: perimeter)

                        // 1. Thickened charged border track (contained cleanly on the edge)
                        context.stroke(
                            smoothTrack,
                            with: .color(Color(hex: "#2563EB").opacity(0.45 + surgePulse * 0.35)),
                            style: StrokeStyle(lineWidth: 2.8 + surgePulse * 0.8, lineCap: .round, lineJoin: .round)
                        )

                        // 2. Traveling high-voltage lightning bolt strictly ON the thickened border edge
                        let arcSpan = max(18, Int(Double(perimeter.count) * 0.42))
                        let startIdx = Int(headFraction * Double(perimeter.count - 1))

                        let primaryBolt = Self.buildContainedEdgeBolt(
                            along: perimeter,
                            startIndex: startIdx,
                            length: arcSpan,
                            seed: tick &* 7919 &+ 17,
                            maxJitter: 0.95 // Tight micro-crackle inside the thickened border, zero overflow
                        )
                        Self.drawContainedBolt(primaryBolt, in: &context, intensity: 0.95 + surgePulse * 0.05)

                        // 3. Opposite-phase trailing spark along the edge
                        let secondStart = (startIdx + perimeter.count / 2) % perimeter.count
                        let secondaryBolt = Self.buildContainedEdgeBolt(
                            along: perimeter,
                            startIndex: secondStart,
                            length: max(12, arcSpan / 2),
                            seed: tick &* 3571 &+ 61,
                            maxJitter: 0.75
                        )
                        Self.drawContainedBolt(secondaryBolt, in: &context, intensity: 0.75)
                    }
                }
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: bottomCornerRadius,
                        bottomTrailingRadius: bottomCornerRadius,
                        topTrailingRadius: 0,
                        style: .continuous
                    )
                )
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

    // MARK: - Contained Edge Lightning Drawing

    private struct PerimeterSample {
        let point: CGPoint
        let normal: CGPoint
    }

    private static func drawContainedBolt(_ path: Path, in context: inout GraphicsContext, intensity: Double) {
        // Electric blue edge glow (tight blur so it stays on the border)
        var glowCtx = context
        glowCtx.addFilter(.blur(radius: 1.4))
        glowCtx.stroke(
            path,
            with: .color(Color(hex: "#38BDF8").opacity(0.95 * intensity)),
            style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .miter)
        )

        // Crisp white-hot lightning filament traveling on the border
        context.stroke(
            path,
            with: .color(Color.white.opacity(0.98 * intensity)),
            style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .miter)
        )
    }

    private static func buildContainedEdgeBolt(
        along perimeter: [PerimeterSample],
        startIndex: Int,
        length: Int,
        seed: Int,
        maxJitter: CGFloat
    ) -> Path {
        var path = Path()
        let total = perimeter.count
        guard total > 2, length > 1 else { return path }

        var isFirst = true
        var prevIdx = -1

        for step in 0..<length {
            let idx = (startIndex + step) % total
            // Avoid drawing a diagonal chord when wrapping from right top back to left top
            if prevIdx != -1 && idx < prevIdx {
                isFirst = true
            }
            prevIdx = idx

            let sample = perimeter[idx]
            let isEnd = (step == 0 || step == length - 1)
            let jitter: CGFloat = isEnd ? 0 : CGFloat(Self.hashSigned(seed &+ step &* 131)) * maxJitter
            // Keep displacement strictly inward/on-edge so it never overflows outside the notch
            let clampedJitter = min(0.35, jitter)

            let pt = CGPoint(
                x: sample.point.x + sample.normal.x * clampedJitter,
                y: sample.point.y + sample.normal.y * clampedJitter
            )

            if isFirst {
                path.move(to: pt)
                isFirst = false
            } else {
                path.addLine(to: pt)
            }
        }
        return path
    }

    private static func sampleNotchPerimeter(rect: CGRect, bottomRadius r: CGFloat, samples: Int) -> [PerimeterSample] {
        let leftHeight = max(1, rect.height - r)
        let arcLen = CGFloat.pi * 0.5 * r
        let bottomWidth = max(1, rect.width - 2 * r)
        let totalLen = leftHeight + arcLen + bottomWidth + arcLen + leftHeight

        var result: [PerimeterSample] = []
        result.reserveCapacity(samples + 1)

        for i in 0...samples {
            let d = (CGFloat(i) / CGFloat(samples)) * totalLen

            if d <= leftHeight {
                let pt = CGPoint(x: rect.minX, y: rect.minY + d)
                result.append(PerimeterSample(point: pt, normal: CGPoint(x: -1, y: 0)))
            } else if d <= leftHeight + arcLen {
                let t = (d - leftHeight) / max(0.001, arcLen)
                let angle = CGFloat.pi - t * (CGFloat.pi * 0.5)
                let cx = rect.minX + r
                let cy = rect.maxY - r
                let nx = cos(angle)
                let ny = sin(angle)
                result.append(PerimeterSample(point: CGPoint(x: cx + r * nx, y: cy + r * ny), normal: CGPoint(x: nx, y: ny)))
            } else if d <= leftHeight + arcLen + bottomWidth {
                let t = d - (leftHeight + arcLen)
                let pt = CGPoint(x: rect.minX + r + t, y: rect.maxY)
                result.append(PerimeterSample(point: pt, normal: CGPoint(x: 0, y: 1)))
            } else if d <= leftHeight + arcLen + bottomWidth + arcLen {
                let t = (d - (leftHeight + arcLen + bottomWidth)) / max(0.001, arcLen)
                let angle = (CGFloat.pi * 0.5) - t * (CGFloat.pi * 0.5)
                let cx = rect.maxX - r
                let cy = rect.maxY - r
                let nx = cos(angle)
                let ny = sin(angle)
                result.append(PerimeterSample(point: CGPoint(x: cx + r * nx, y: cy + r * ny), normal: CGPoint(x: nx, y: ny)))
            } else {
                let t = d - (leftHeight + arcLen + bottomWidth + arcLen)
                let pt = CGPoint(x: rect.maxX, y: (rect.maxY - r) - t)
                result.append(PerimeterSample(point: pt, normal: CGPoint(x: 1, y: 0)))
            }
        }
        return result
    }

    private static func smoothPath(from samples: [PerimeterSample]) -> Path {
        var path = Path()
        guard let first = samples.first else { return path }
        path.move(to: first.point)
        for s in samples.dropFirst() {
            path.addLine(to: s.point)
        }
        return path
    }

    private static func hashSigned(_ n: Int) -> Double {
        var x = UInt64(bitPattern: Int64(n))
        x = (x ^ (x >> 30)) &* 0xbf58476d1ce4e5b9
        x = (x ^ (x >> 27)) &* 0x94d049bb133111eb
        x = x ^ (x >> 31)
        return (Double(x & 0xFFFF_FFFF) / Double(UInt32.max)) * 2.0 - 1.0
    }
}

/// Static, 0% CPU percentage progress line along the U-shaped notch edge while charging below 100%.
private struct NotchEdgeProgressLine: View {
    let bottomCornerRadius: CGFloat
    let progress: Double

    private var fillColor: Color {
        if progress < 0.20 { return Color(hex: "#FBBF24") }
        return Color(hex: "#38BDF8")
    }

    var body: some View {
        NotchUTrackShape(bottomCornerRadius: bottomCornerRadius)
            .trim(from: 0, to: CGFloat(progress))
            .stroke(
                LinearGradient(
                    colors: [fillColor.opacity(0.65), Color(hex: "#7DD3FC"), Color.white.opacity(0.9)],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
            )
            .animation(.easeInOut(duration: 0.45), value: progress)
    }
}

/// Open U-shaped contour tracing the left, bottom, and right edges of the notch.
private struct NotchUTrackShape: Shape {
    let bottomCornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let inset: CGFloat = 1.0
        let r = min(bottomCornerRadius, (rect.width - inset * 2) * 0.45, (rect.height - inset) * 0.65)
        let leftX = rect.minX + inset
        let rightX = rect.maxX - inset
        let bottomY = rect.maxY - inset

        var path = Path()
        path.move(to: CGPoint(x: leftX, y: rect.minY))
        path.addLine(to: CGPoint(x: leftX, y: bottomY - r))
        path.addArc(
            center: CGPoint(x: leftX + r, y: bottomY - r),
            radius: r,
            startAngle: .degrees(180),
            endAngle: .degrees(90),
            clockwise: true
        )
        path.addLine(to: CGPoint(x: rightX - r, y: bottomY))
        path.addArc(
            center: CGPoint(x: rightX - r, y: bottomY - r),
            radius: r,
            startAngle: .degrees(90),
            endAngle: .degrees(0),
            clockwise: true
        )
        path.addLine(to: CGPoint(x: rightX, y: rect.minY))
        return path
    }
}
