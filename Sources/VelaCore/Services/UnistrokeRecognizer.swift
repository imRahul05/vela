import CoreGraphics
import Foundation

/// Pure-Swift `$1 Unistroke Recognizer` for matching drawn shapes on the MacBook trackpad.
/// Uses bounded angular search (`±35°`) so shapes like `V`, `Z`, `M`, `O`, and `>` stay distinct
/// while tolerating natural wrist tilt. 0 KB ML model, < 0.1 ms per match.
public struct UnistrokeRecognizer: Sendable {
    public struct Point: Codable, Sendable, Equatable {
        public var x: Double
        public var y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }

        public init(_ cgPoint: CGPoint) {
            self.x = Double(cgPoint.x)
            self.y = Double(cgPoint.y)
        }
    }

    public struct Template: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        public let points: [Point]

        public init(id: String, name: String, rawPoints: [Point]) {
            self.id = id
            self.name = name
            self.points = UnistrokeRecognizer.normalize(rawPoints)
        }
    }

    public struct Match: Sendable, Equatable {
        public let templateId: String
        public let name: String
        public let score: Double
    }

    private static let sampleCount = 64
    private static let squareSize: Double = 250.0
    private static let halfDiagonal = 0.5 * sqrt(squareSize * squareSize + squareSize * squareSize)
    private static let maxAngleRad: Double = 35.0 * .pi / 180.0
    private static let anglePrecisionRad: Double = 2.0 * .pi / 180.0
    private static let phi: Double = 0.5 * (-1.0 + sqrt(5.0))

    public let templates: [Template]

    public init(templates: [Template] = Self.defaultTemplates) {
        self.templates = templates
    }

    /// Recognizes a drawn stroke against registered templates.
    /// Returns `nil` when the stroke is too short or below `minimumScore`.
    public func recognize(_ rawPoints: [Point], minimumScore: Double = 0.68) -> Match? {
        guard rawPoints.count >= 6, pathLength(rawPoints) >= 0.08, !templates.isEmpty else {
            return nil
        }
        let candidate = Self.normalize(rawPoints)
        var bestDistance = Double.infinity
        var bestTemplate: Template?

        for template in templates {
            let d = Self.distanceAtBestAngle(candidate, template.points, -Self.maxAngleRad, Self.maxAngleRad, Self.anglePrecisionRad)
            if d < bestDistance {
                bestDistance = d
                bestTemplate = template
            }
        }

        guard let winner = bestTemplate else { return nil }
        let score = max(0, min(1, 1.0 - (bestDistance / Self.halfDiagonal)))
        guard score >= minimumScore else { return nil }
        return Match(templateId: winner.id, name: winner.name, score: score)
    }

    // MARK: - Default Templates (trackpad y increases upward: 0 = bottom, 1 = top)

    public static let defaultTemplates: [Template] = [
        // Circle (counter-clockwise & clockwise so either direction matches cleanly)
        Template(id: "circle", name: "Circle", rawPoints: (0...32).map { i in
            let theta = Double(i) / 32.0 * 2.0 * .pi
            return Point(x: 0.5 + 0.35 * cos(theta), y: 0.5 + 0.35 * sin(theta))
        }),
        Template(id: "circle", name: "Circle", rawPoints: (0...32).map { i in
            let theta = -Double(i) / 32.0 * 2.0 * .pi
            return Point(x: 0.5 + 0.35 * cos(theta), y: 0.5 + 0.35 * sin(theta))
        }),
        // V shape (top-left -> bottom-center -> top-right)
        Template(id: "vee", name: "V", rawPoints: [
            Point(x: 0.2, y: 0.85),
            Point(x: 0.35, y: 0.5),
            Point(x: 0.5, y: 0.15),
            Point(x: 0.65, y: 0.5),
            Point(x: 0.8, y: 0.85)
        ]),
        // Z shape (top-left -> top-right -> bottom-left -> bottom-right)
        Template(id: "zee", name: "Z", rawPoints: [
            Point(x: 0.2, y: 0.85),
            Point(x: 0.8, y: 0.85),
            Point(x: 0.5, y: 0.5),
            Point(x: 0.2, y: 0.15),
            Point(x: 0.8, y: 0.15)
        ]),
        // M shape (bottom-left -> top-left -> middle -> top-right -> bottom-right)
        Template(id: "em", name: "M", rawPoints: [
            Point(x: 0.15, y: 0.15),
            Point(x: 0.25, y: 0.85),
            Point(x: 0.5, y: 0.45),
            Point(x: 0.75, y: 0.85),
            Point(x: 0.85, y: 0.15)
        ]),
        // > chevron / play arrow (top-left -> right-center -> bottom-left)
        Template(id: "play", name: "Play", rawPoints: [
            Point(x: 0.25, y: 0.85),
            Point(x: 0.55, y: 0.68),
            Point(x: 0.8, y: 0.5),
            Point(x: 0.55, y: 0.32),
            Point(x: 0.25, y: 0.15)
        ])
    ]

    // MARK: - Geometry Pipeline

    public static func normalize(_ rawPoints: [Point]) -> [Point] {
        guard rawPoints.count >= 2 else { return rawPoints }
        let resampled = resample(rawPoints, n: sampleCount)
        let scaled = scaleToSquare(resampled, size: squareSize)
        return translateToOrigin(scaled)
    }

    private static func resample(_ input: [Point], n: Int) -> [Point] {
        var pts = input
        let totalLen = pathLength(pts)
        guard totalLen > 1e-6 else { return Array(repeating: pts[0], count: n) }
        let interval = totalLen / Double(n - 1)
        var accumulated = 0.0
        var out: [Point] = [pts[0]]
        var i = 1
        while i < pts.count {
            let d = distance(pts[i - 1], pts[i])
            if accumulated + d >= interval {
                let t = (interval - accumulated) / max(d, 1e-9)
                let q = Point(
                    x: pts[i - 1].x + t * (pts[i].x - pts[i - 1].x),
                    y: pts[i - 1].y + t * (pts[i].y - pts[i - 1].y)
                )
                out.append(q)
                pts.insert(q, at: i)
                accumulated = 0.0
            } else {
                accumulated += d
            }
            i += 1
        }
        while out.count < n {
            out.append(pts[pts.count - 1])
        }
        return Array(out.prefix(n))
    }

    private static func scaleToSquare(_ pts: [Point], size: Double) -> [Point] {
        var minX = Double.infinity, maxX = -Double.infinity
        var minY = Double.infinity, maxY = -Double.infinity
        for p in pts {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        let width = max(maxX - minX, 1e-4)
        let height = max(maxY - minY, 1e-4)
        let scale = size / max(width, height)
        return pts.map { Point(x: ($0.x - minX) * scale, y: ($0.y - minY) * scale) }
    }

    private static func translateToOrigin(_ pts: [Point]) -> [Point] {
        let c = centroid(pts)
        return pts.map { Point(x: $0.x - c.x, y: $0.y - c.y) }
    }

    private static func rotateBy(_ pts: [Point], radians: Double) -> [Point] {
        let c = centroid(pts)
        let cosA = cos(radians)
        let sinA = sin(radians)
        return pts.map { p in
            let dx = p.x - c.x
            let dy = p.y - c.y
            return Point(x: dx * cosA - dy * sinA + c.x, y: dx * sinA + dy * cosA + c.y)
        }
    }

    private static func distanceAtBestAngle(_ pts: [Point], _ tmpl: [Point], _ aIn: Double, _ bIn: Double, _ threshold: Double) -> Double {
        var a = aIn
        var b = bIn
        var x1 = phi * a + (1.0 - phi) * b
        var f1 = pathDistance(rotateBy(pts, radians: x1), tmpl)
        var x2 = (1.0 - phi) * a + phi * b
        var f2 = pathDistance(rotateBy(pts, radians: x2), tmpl)
        while abs(b - a) > threshold {
            if f1 < f2 {
                b = x2; x2 = x1; f2 = f1
                x1 = phi * a + (1.0 - phi) * b
                f1 = pathDistance(rotateBy(pts, radians: x1), tmpl)
            } else {
                a = x1; x1 = x2; f1 = f2
                x2 = (1.0 - phi) * a + phi * b
                f2 = pathDistance(rotateBy(pts, radians: x2), tmpl)
            }
        }
        return min(f1, f2)
    }

    private static func pathDistance(_ a: [Point], _ b: [Point]) -> Double {
        let count = min(a.count, b.count)
        guard count > 0 else { return .infinity }
        var sum = 0.0
        for i in 0..<count { sum += distance(a[i], b[i]) }
        return sum / Double(count)
    }

    private static func centroid(_ pts: [Point]) -> Point {
        guard !pts.isEmpty else { return Point(x: 0, y: 0) }
        var sx = 0.0, sy = 0.0
        for p in pts { sx += p.x; sy += p.y }
        return Point(x: sx / Double(pts.count), y: sy / Double(pts.count))
    }

    private func pathLength(_ pts: [Point]) -> Double {
        Self.pathLength(pts)
    }

    private static func pathLength(_ pts: [Point]) -> Double {
        guard pts.count >= 2 else { return 0 }
        var sum = 0.0
        for i in 1..<pts.count { sum += distance(pts[i - 1], pts[i]) }
        return sum
    }

    private static func distance(_ a: Point, _ b: Point) -> Double {
        hypot(b.x - a.x, b.y - a.y)
    }
}
