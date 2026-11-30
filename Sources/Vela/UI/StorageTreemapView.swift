import AppKit
import SwiftUI
import VelaCore

/// Finviz / stock-market-style proportional Storage Treemap.
/// Tiles every scanned cache & personal folder proportionally by byte size:
/// - Emerald Green = Safe to clean caches/logs
/// - Deep Crimson / Coral Red = Huge personal space hogs (≥ 2 GB or top blocks)
/// - Warm Amber = Medium-large blocks (300 MB – 2 GB)
/// - Cool Sky / Slate = Smaller folders (< 300 MB)
struct StorageTreemapView: View {
    let nodes: [StorageSpaceNode]
    let onSelectNode: (StorageSpaceNode) -> Void

    @State private var hoveredId: String?

    private struct TreemapTile: Identifiable {
        let id: String
        let node: StorageSpaceNode
        let rect: CGRect
    }

    var body: some View {
        GeometryReader { geo in
            let tiles = Self.layoutTreemap(
                nodes: Array(nodes.prefix(18)),
                in: CGRect(origin: .zero, size: geo.size)
            )

            ZStack(alignment: .topLeading) {
                ForEach(tiles) { tile in
                    let isHovered = hoveredId == tile.id
                    let palette = Self.tilePalette(for: tile.node)
                    let w = max(0, tile.rect.width - 4)
                    let h = max(0, tile.rect.height - 4)

                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        palette.fill.opacity(isHovered ? 0.92 : 0.78),
                                        palette.fill.opacity(isHovered ? 0.72 : 0.52)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(
                                        isHovered ? Color.white.opacity(0.65) : palette.border.opacity(0.45),
                                        lineWidth: isHovered ? 1.2 : 0.75
                                    )
                            )

                        // Adaptive label density based on tile size
                        if w > 64 && h > 40 {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 4) {
                                    Text(tile.node.name)
                                        .font(.system(size: w > 130 ? 12 : 10, weight: .medium, design: .monospaced))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)

                                    Spacer(minLength: 2)

                                    if w > 120 && h > 56 {
                                        Text(tile.node.kind.rawValue)
                                            .font(.system(size: 8.5, weight: .regular, design: .monospaced))
                                            .foregroundStyle(.white.opacity(0.85))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(Color.black.opacity(0.28), in: Capsule())
                                    }
                                }

                                Text(CleanerService.formatBytes(tile.node.bytes))
                                    .font(.system(size: w > 130 ? 13.5 : 10.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.95))

                                if h > 76 && w > 110 {
                                    Spacer(minLength: 0)
                                    Text("\(tile.node.itemCount) items · Click to inspect")
                                        .font(.system(size: 8.5, weight: .regular, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.72))
                                        .lineLimit(1)
                                }
                            }
                            .padding(w > 110 ? 10 : 6)
                        } else if w > 34 && h > 22 {
                            Text(CleanerService.formatBytes(tile.node.bytes))
                                .font(.system(size: 8.5, weight: .regular, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.9))
                                .lineLimit(1)
                                .padding(4)
                        }
                    }
                    .frame(width: w, height: h)
                    .offset(x: tile.rect.minX + 2, y: tile.rect.minY + 2)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        hoveredId = hovering ? tile.id : (hoveredId == tile.id ? nil : hoveredId)
                    }
                    .onTapGesture {
                        onSelectNode(tile.node)
                    }
                    .help("\(tile.node.name) — \(CleanerService.formatBytes(tile.node.bytes)) (\(tile.node.kind.rawValue)) · Click to inspect")
                }
            }
        }
    }

    // MARK: - Market Heatmap Color Palette

    private static func tilePalette(for node: StorageSpaceNode) -> (fill: Color, border: Color) {
        switch node.kind {
        case .safeCache:
            // Market Green: safe to reclaim right away!
            return (Color(hex: "#059669"), Color(hex: "#34D399"))
        case .reviewInstaller:
            return (Color(hex: "#D97706"), Color(hex: "#FBBF24"))
        case .videos, .images, .personalFolder:
            // Market Red / Amber / Sky heat based on actual size
            if node.bytes >= 2_000_000_000 { // ≥ 2 GB: deep market red
                return (Color(hex: "#B91C1C"), Color(hex: "#F87171"))
            } else if node.bytes >= 300_000_000 { // 300 MB – 2 GB: amber-orange
                return (Color(hex: "#B45309"), Color(hex: "#FBBF24"))
            } else { // < 300 MB: calm steel-blue
                return (Color(hex: "#1E3A5F"), Color(hex: "#60A5FA"))
            }
        }
    }

    // MARK: - Recursive Proportional Binary-Split Treemap

    private static func layoutTreemap(nodes: [StorageSpaceNode], in rect: CGRect) -> [TreemapTile] {
        guard !nodes.isEmpty, rect.width > 4, rect.height > 4 else { return [] }
        if nodes.count == 1 {
            return [TreemapTile(id: nodes[0].id, node: nodes[0], rect: rect)]
        }

        let total = nodes.reduce(Int64(0)) { $0 + max(1, $1.bytes) }
        guard total > 0 else { return [] }

        // Split nodes into two balanced weight halves so tiles stay near-square
        var running: Int64 = 0
        var splitIndex = 1
        let half = total / 2
        for i in 0..<(nodes.count - 1) {
            running += max(1, nodes[i].bytes)
            splitIndex = i + 1
            if running >= half { break }
        }

        let firstHalf = Array(nodes[0..<splitIndex])
        let secondHalf = Array(nodes[splitIndex...])
        let firstWeight = Double(firstHalf.reduce(Int64(0)) { $0 + max(1, $1.bytes) })
        let ratio = CGFloat(firstWeight / Double(total))

        let rectA: CGRect
        let rectB: CGRect
        if rect.width >= rect.height {
            let wA = rect.width * ratio
            rectA = CGRect(x: rect.minX, y: rect.minY, width: wA, height: rect.height)
            rectB = CGRect(x: rect.minX + wA, y: rect.minY, width: rect.width - wA, height: rect.height)
        } else {
            let hA = rect.height * ratio
            rectA = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: hA)
            rectB = CGRect(x: rect.minX, y: rect.minY + hA, width: rect.width, height: rect.height - hA)
        }

        return layoutTreemap(nodes: firstHalf, in: rectA) + layoutTreemap(nodes: secondHalf, in: rectB)
    }
}
