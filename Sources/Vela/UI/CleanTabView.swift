import SwiftUI
import VelaCore

struct CleanTabView: View {
    @Bindable var store: VelaStore
    let onOpenDetailedInspector: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            // 1. Overall Mac Storage Bar + Vela Footprint
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    if let disk = store.diskSpace {
                        Text("\(CleanerService.formatBytes(disk.availableBytes)) free of \(CleanerService.formatBytes(disk.totalBytes))")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.9))
                    } else {
                        Text("Mac Storage")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    Spacer()
                    if let fp = store.velaFootprint {
                        Text("Vela: \(CleanerService.formatBytes(fp.totalDiskBytes))")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color(hex: "#6EA8FF"))
                    }
                }

                if let disk = store.diskSpace {
                    GeometryReader { geo in
                        let usedW = max(6, geo.size.width * disk.usedFraction)
                        let reclaimFraction = min(disk.usedFraction, Double(store.totalReclaimableBytes) / Double(disk.totalBytes))
                        let reclaimW = max(store.totalReclaimableBytes > 0 ? 4 : 0, geo.size.width * reclaimFraction)
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.09))
                            Capsule()
                                .fill(Color(hex: "#6EA8FF").opacity(0.75))
                                .frame(width: usedW)
                            if reclaimW > 0 {
                                Capsule()
                                    .fill(Color(hex: "#34D399"))
                                    .frame(width: reclaimW)
                                    .offset(x: max(0, usedW - reclaimW))
                            }
                        }
                    }
                    .frame(height: 5)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // 2. Refined On-Device Summary
            if let summary = store.cleanerSummary {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: store.aiAvailable ? "sparkles" : "info.circle")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: "#93C5FD"))
                        .padding(.top, 2)
                    Text(summary)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 4)
            }

            // 3. Top Categories Preview (Compact)
            if !store.cleanerResults.isEmpty {
                VStack(spacing: 4) {
                    ForEach(store.cleanerResults.prefix(3)) { item in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(item.rule.riskLevel == "safe" ? Color(hex: "#34D399") : Color(hex: "#FBBF24"))
                                .frame(width: 6, height: 6)
                            Text(item.rule.name)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.88))
                                .lineLimit(1)
                            Spacer()
                            Text(CleanerService.formatBytes(item.totalBytes))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.8))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }

            // 4. Footer Actions: Quick Scan + Open Full Detailed Inspector Window
            HStack(spacing: 8) {
                Button {
                    Task { await store.runCleanerScan() }
                } label: {
                    HStack(spacing: 4) {
                        if store.isScanningCleaner {
                            ProgressView().controlSize(.mini).tint(.white)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        Text(store.isScanningCleaner ? "Scanning…" : (store.cleanerResults.isEmpty ? "Scan Mac" : "Re-Scan"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.1), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(store.isScanningCleaner)

                Spacer()

                Button(action: onOpenDetailedInspector) {
                    HStack(spacing: 4) {
                        Text(store.totalReclaimableBytes > 0
                             ? "Inspect \(CleanerService.formatBytes(store.totalReclaimableBytes)) →"
                             : "Inspect Details →")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
        .onAppear {
            store.refreshVelaFootprint()
        }
    }
}
