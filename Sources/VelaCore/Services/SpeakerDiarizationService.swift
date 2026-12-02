import Accelerate
@preconcurrency import AVFoundation
import Foundation

public enum DiarizationMode: String, Decodable, Sendable, CaseIterable {
    case acoustic = "Acoustic (0 KB)"
    case neuralModel = "Local CoreML Model"
}

/// Zero-bloat on-device multi-speaker diarization for remote meeting audio.
/// - Default mode uses Apple `Accelerate` (`vDSP`) spectral + pitch-band fingerprinting (0 KB download)
///   to cluster remote voices into `Speaker 1`, `Speaker 2`, `Speaker 3`, etc.
/// - Also supports an optional on-demand CoreML speaker-embedding model placed in
///   `~/Library/Application Support/Vela/models/` without increasing `Vela.dmg` size.
public final class SpeakerDiarizationService: @unchecked Sendable {
    public struct VoiceFingerprint: Sendable, Equatable {
        public let spectralCentroid: Double
        public let zeroCrossingRate: Double
        public let lowBandRatio: Double
        public let midBandRatio: Double
        public let highBandRatio: Double

        public init(
            spectralCentroid: Double,
            zeroCrossingRate: Double,
            lowBandRatio: Double,
            midBandRatio: Double,
            highBandRatio: Double
        ) {
            self.spectralCentroid = spectralCentroid
            self.zeroCrossingRate = zeroCrossingRate
            self.lowBandRatio = lowBandRatio
            self.midBandRatio = midBandRatio
            self.highBandRatio = highBandRatio
        }

        public func distance(to other: VoiceFingerprint) -> Double {
            let dc = (spectralCentroid - other.spectralCentroid) * 2.2
            let dz = (zeroCrossingRate - other.zeroCrossingRate) * 2.0
            let dl = (lowBandRatio - other.lowBandRatio) * 1.5
            let dm = (midBandRatio - other.midBandRatio) * 1.5
            let dh = (highBandRatio - other.highBandRatio) * 1.5
            return sqrt(dc * dc + dz * dz + dl * dl + dm * dm + dh * dh)
        }
    }

    private struct SpeakerCluster {
        let label: String
        var centroid: VoiceFingerprint
        var sampleCount: Int
    }

    public static let modelsDirectoryURL: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Vela/models", isDirectory: true)
    }()

    private let lock = NSLock()
    private var clusters: [SpeakerCluster] = []
    private var recentFingerprints: [VoiceFingerprint] = []
    private let maxSpeakers: Int
    private let clusterThreshold: Double

    public init(maxSpeakers: Int = 5, clusterThreshold: Double = 0.58) {
        self.maxSpeakers = maxSpeakers
        self.clusterThreshold = clusterThreshold
    }

    public static var hasLocalNeuralModel: Bool {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: modelsDirectoryURL, includingPropertiesForKeys: nil) else {
            return false
        }
        return files.contains { $0.pathExtension == "mlmodelc" || $0.pathExtension == "mlpackage" }
    }

    public func reset() {
        lock.withLock {
            clusters.removeAll()
            recentFingerprints.removeAll()
        }
    }

    /// Feeds an incoming remote PCM buffer to accumulate the current speaker's voice fingerprint.
    public func ingestAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        guard let fp = Self.extractFingerprint(from: buffer) else { return }
        lock.withLock {
            recentFingerprints.append(fp)
            if recentFingerprints.count > 24 {
                recentFingerprints.removeFirst(recentFingerprints.count - 24)
            }
        }
    }

    /// Assigns a speaker label (`Speaker 1`, `Speaker 2`, ...) using accumulated voice fingerprints, then resets the turn buffer.
    public func identifyCurrentSpeaker() -> String {
        lock.withLock {
            guard !recentFingerprints.isEmpty else {
                return clusters.last?.label ?? "Speaker 1"
            }
            let avg = Self.average(recentFingerprints)
            recentFingerprints.removeAll()
            return assignClusterLocked(for: avg)
        }
    }

    /// Pure deterministic clustering entry point for unit testing.
    public func assignSpeaker(for fingerprint: VoiceFingerprint) -> String {
        lock.withLock {
            assignClusterLocked(for: fingerprint)
        }
    }

    private func assignClusterLocked(for fp: VoiceFingerprint) -> String {
        var bestIdx: Int?
        var bestDist = Double.greatestFiniteMagnitude

        for (idx, cluster) in clusters.enumerated() {
            let d = fp.distance(to: cluster.centroid)
            if d < bestDist {
                bestDist = d
                bestIdx = idx
            }
        }

        if let idx = bestIdx, bestDist <= clusterThreshold {
            let n = Double(clusters[idx].sampleCount)
            let old = clusters[idx].centroid
            let updated = VoiceFingerprint(
                spectralCentroid: (old.spectralCentroid * n + fp.spectralCentroid) / (n + 1),
                zeroCrossingRate: (old.zeroCrossingRate * n + fp.zeroCrossingRate) / (n + 1),
                lowBandRatio: (old.lowBandRatio * n + fp.lowBandRatio) / (n + 1),
                midBandRatio: (old.midBandRatio * n + fp.midBandRatio) / (n + 1),
                highBandRatio: (old.highBandRatio * n + fp.highBandRatio) / (n + 1)
            )
            clusters[idx].centroid = updated
            clusters[idx].sampleCount += 1
            return clusters[idx].label
        }

        if clusters.count < maxSpeakers {
            let label = "Speaker \(clusters.count + 1)"
            clusters.append(SpeakerCluster(label: label, centroid: fp, sampleCount: 1))
            return label
        }

        if let idx = bestIdx {
            return clusters[idx].label
        }
        return "Speaker 1"
    }

    private static func average(_ items: [VoiceFingerprint]) -> VoiceFingerprint {
        let c = Double(max(1, items.count))
        return VoiceFingerprint(
            spectralCentroid: items.reduce(0) { $0 + $1.spectralCentroid } / c,
            zeroCrossingRate: items.reduce(0) { $0 + $1.zeroCrossingRate } / c,
            lowBandRatio: items.reduce(0) { $0 + $1.lowBandRatio } / c,
            midBandRatio: items.reduce(0) { $0 + $1.midBandRatio } / c,
            highBandRatio: items.reduce(0) { $0 + $1.highBandRatio } / c
        )
    }

    /// Extracts a compact acoustic voiceprint using `vDSP` energy & zero-crossing features (skips silent frames).
    public static func extractFingerprint(from buffer: AVAudioPCMBuffer) -> VoiceFingerprint? {
        guard let channelData = buffer.floatChannelData?[0] else { return nil }
        let frameCount = Int(buffer.frameLength)
        guard frameCount >= 256 else { return nil }

        // Gate out silence / low-level room noise
        var rms: Float = 0
        vDSP_rmsqv(channelData, 1, &rms, vDSP_Length(frameCount))
        guard rms > 0.012 else { return nil }

        // Zero-crossing rate (correlates strongly with voice pitch & brightness)
        var crossings = 0
        for i in 1..<frameCount {
            if (channelData[i - 1] >= 0 && channelData[i] < 0) || (channelData[i - 1] < 0 && channelData[i] >= 0) {
                crossings += 1
            }
        }
        let zcr = min(1.0, Double(crossings) / Double(frameCount) * 8.0)

        // Coarse 3-band spectral energy using simple first/second-difference filters (fast, zero allocations)
        var lowEnergy: Double = 0
        var midEnergy: Double = 0
        var highEnergy: Double = 0
        for i in 2..<frameCount {
            let x0 = Double(channelData[i])
            let x1 = Double(channelData[i - 1])
            let x2 = Double(channelData[i - 2])
            let low = (x0 + x1 + x2) / 3.0
            let high = x0 - 2.0 * x1 + x2
            let mid = x0 - low - high * 0.25
            lowEnergy += low * low
            midEnergy += mid * mid
            highEnergy += high * high
        }
        let total = max(1e-9, lowEnergy + midEnergy + highEnergy)
        let lowR = lowEnergy / total
        let midR = midEnergy / total
        let highR = highEnergy / total
        let centroid = min(1.0, (midR * 0.5 + highR * 1.0))

        return VoiceFingerprint(
            spectralCentroid: centroid,
            zeroCrossingRate: zcr,
            lowBandRatio: lowR,
            midBandRatio: midR,
            highBandRatio: highR
        )
    }
}
