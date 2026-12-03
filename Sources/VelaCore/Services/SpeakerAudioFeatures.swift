import Accelerate
import Foundation

/// Log-mel filterbank, MFCC and utterance-embedding extraction built on Accelerate (no model, 0 KB).
/// Not thread-safe: own one instance per queue.
public final class SpeakerAudioFeatures {
    public struct Config: Sendable, Equatable {
        public var sampleRate: Double = 16_000
        public var frameLength = 400 // 25 ms
        public var hop = 160         // 10 ms
        public var fftSize = 512
        public var melBands = 40
        public var mfccCount = 20
        public var lowFreq = 20.0
        public var highFreq = 7_600.0
        public var preEmphasis: Float = 0.97
        /// Kaldi-style int16 scaling keeps log energies in the range neural front-ends were trained on.
        public var waveformScale: Float = 1
        public init() {}
    }

    public static let mfccEmbeddingDimension = 80 // mean+std of 20 MFCC and 20 deltas

    public let config: Config
    private let log2n: vDSP_Length
    private let fftSetup: FFTSetup
    private var window: [Float]
    private var filters: [[(bin: Int, weight: Float)]] = []
    private var dct: [[Float]] = []

    public init(config: Config = Config()) {
        self.config = config
        let log2n = vDSP_Length(log2(Double(config.fftSize)))
        self.log2n = log2n
        self.fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        var w = [Float](repeating: 0, count: config.frameLength)
        // Povey window (Hann^0.85), the Kaldi default.
        for i in 0..<config.frameLength {
            let h = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(config.frameLength - 1))
            w[i] = Float(pow(h, 0.85))
        }
        window = w
        buildFilters()
        buildDCT()
    }

    deinit { vDSP_destroy_fftsetup(fftSetup) }

    private static func hzToMel(_ hz: Double) -> Double { 1127 * log(1 + hz / 700) }
    private static func melToHz(_ mel: Double) -> Double { 700 * (exp(mel / 1127) - 1) }

    private func buildFilters() {
        let bins = config.fftSize / 2
        let lowMel = Self.hzToMel(config.lowFreq)
        let highMel = Self.hzToMel(min(config.highFreq, config.sampleRate / 2))
        let step = (highMel - lowMel) / Double(config.melBands + 1)
        let binHz = config.sampleRate / Double(config.fftSize)
        filters = (0..<config.melBands).map { m in
            let left = lowMel + Double(m) * step
            let center = left + step
            let right = center + step
            var taps: [(Int, Float)] = []
            for k in 0..<bins {
                let mel = Self.hzToMel(Double(k) * binHz)
                var w = 0.0
                if mel > left && mel <= center { w = (mel - left) / (center - left) }
                else if mel > center && mel < right { w = (right - mel) / (right - center) }
                if w > 0 { taps.append((k, Float(w))) }
            }
            return taps
        }
    }

    private func buildDCT() {
        // DCT-II rows 1...mfccCount (c0 is loudness, not identity, so it is skipped).
        let n = config.melBands
        dct = (1...config.mfccCount).map { c in
            (0..<n).map { m in Float(cos(Double.pi * Double(c) * (Double(m) + 0.5) / Double(n)) * sqrt(2.0 / Double(n))) }
        }
    }

    /// Number of frames `logMel` yields for the given sample count.
    public func frameCount(forSamples count: Int) -> Int {
        count < config.frameLength ? 0 : 1 + (count - config.frameLength) / config.hop
    }

    /// Per-frame log energy in dB relative to full scale (for voice-activity gating).
    public func frameEnergiesDB(_ samples: [Float]) -> [Float] {
        let frames = frameCount(forSamples: samples.count)
        guard frames > 0 else { return [] }
        return samples.withUnsafeBufferPointer { p in
            (0..<frames).map { f in
                var ms: Float = 0
                vDSP_measqv(p.baseAddress! + f * config.hop, 1, &ms, vDSP_Length(config.frameLength))
                return 10 * log10(max(ms, 1e-12))
            }
        }
    }

    /// Row-major `[frames][melBands]` natural-log mel energies.
    public func logMel(_ samples: [Float]) -> [[Float]] {
        let frames = frameCount(forSamples: samples.count)
        guard frames > 0 else { return [] }
        let n = config.fftSize
        let half = n / 2
        var padded = [Float](repeating: 0, count: n)
        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        var power = [Float](repeating: 0, count: half)
        var out: [[Float]] = []
        out.reserveCapacity(frames)
        for f in 0..<frames {
            let start = f * config.hop
            for i in 0..<config.frameLength { padded[i] = samples[start + i] * config.waveformScale }
            for i in config.frameLength..<n { padded[i] = 0 }
            // Remove DC, pre-emphasis, window.
            var mean: Float = 0
            vDSP_meanv(padded, 1, &mean, vDSP_Length(config.frameLength))
            var prev = padded[0] - mean
            var first = true
            for i in 0..<config.frameLength {
                let x = padded[i] - mean
                let y = first ? x * (1 - config.preEmphasis) : x - config.preEmphasis * prev
                first = false
                prev = x
                padded[i] = y * window[i]
            }
            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    padded.withUnsafeBufferPointer { pp in
                        pp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                    vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(half))
                }
            }
            // zrip output is scaled by 2; power therefore by 4.
            var quarter: Float = 0.25
            vDSP_vsmul(power, 1, &quarter, &power, 1, vDSP_Length(half))
            var row = [Float](repeating: 0, count: config.melBands)
            for m in 0..<config.melBands {
                var e: Float = 0
                for (bin, w) in filters[m] { e += power[bin] * w }
                row[m] = log(max(e, 1.1920929e-7))
            }
            out.append(row)
        }
        return out
    }

    /// `[frames][mfccCount]`, c1...cN of the log-mel spectrum.
    public func mfcc(fromLogMel mel: [[Float]]) -> [[Float]] {
        mel.map { row in
            dct.map { basis in
                var acc: Float = 0
                vDSP_dotpr(basis, 1, row, 1, &acc, vDSP_Length(row.count))
                return acc
            }
        }
    }

    /// Regression deltas over +-2 frames (edge frames replicate).
    public static func deltas(_ x: [[Float]]) -> [[Float]] {
        guard let width = x.first?.count else { return [] }
        let n = x.count
        return (0..<n).map { t in
            var row = [Float](repeating: 0, count: width)
            for k in 1...2 {
                let a = x[min(n - 1, t + k)]
                let b = x[max(0, t - k)]
                for d in 0..<width { row[d] += Float(k) * (a[d] - b[d]) }
            }
            for d in 0..<width { row[d] /= 10 }
            return row
        }
    }

    /// Indices of speech frames: above an absolute floor and within `rangeDB` of the loud frames.
    public static func voicedMask(energiesDB: [Float], floorDB: Float = -55, rangeDB: Float = 28) -> [Bool] {
        guard !energiesDB.isEmpty else { return [] }
        let sorted = energiesDB.sorted()
        let p90 = sorted[min(sorted.count - 1, Int(Float(sorted.count) * 0.9))]
        let threshold = max(floorDB, p90 - rangeDB)
        return energiesDB.map { $0 > threshold }
    }

    /// L2-normalise in place; returns false for an (almost) zero vector.
    @discardableResult
    public static func l2Normalize(_ v: inout [Float]) -> Bool {
        var ss: Float = 0
        vDSP_svesq(v, 1, &ss, vDSP_Length(v.count))
        guard ss > 1e-12 else { return false }
        var inv = 1 / sqrt(ss)
        vDSP_vsmul(v, 1, &inv, &v, 1, vDSP_Length(v.count))
        return true
    }

    public struct VoicedAudio: Sendable {
        public var embedding: [Float]
        public var voicedSeconds: Double
    }

    /// Mean+std (80-d, unnormalised) of MFCC and deltas over voiced frames.
    /// Returns nil when there is less than `minVoicedFrames` of speech.
    public func mfccEmbedding(samples: [Float], minVoicedFrames: Int = 30) -> VoicedAudio? {
        let energies = frameEnergiesDB(samples)
        let mask = Self.voicedMask(energiesDB: energies)
        let voicedCount = mask.filter { $0 }.count
        guard voicedCount >= minVoicedFrames else { return nil }
        let coeffs = mfcc(fromLogMel: logMel(samples))
        guard coeffs.count == mask.count else { return nil }
        let deltas = Self.deltas(coeffs)
        let width = config.mfccCount * 2
        var sum = [Float](repeating: 0, count: width)
        var sumSq = [Float](repeating: 0, count: width)
        for t in 0..<coeffs.count where mask[t] {
            for d in 0..<config.mfccCount {
                let a = coeffs[t][d], b = deltas[t][d]
                sum[d] += a; sumSq[d] += a * a
                sum[config.mfccCount + d] += b; sumSq[config.mfccCount + d] += b * b
            }
        }
        let n = Float(voicedCount)
        var mean = [Float](repeating: 0, count: width)
        var std = [Float](repeating: 0, count: width)
        for d in 0..<width {
            mean[d] = sum[d] / n
            std[d] = sqrt(max(0, sumSq[d] / n - mean[d] * mean[d]))
        }
        return VoicedAudio(embedding: mean + std, voicedSeconds: Double(voicedCount) * Double(config.hop) / config.sampleRate)
    }

    /// Voiced-span trimmed copy of the audio (first to last speech frame), used to feed neural models.
    public func trimmedToSpeech(_ samples: [Float]) -> (samples: [Float], voicedSeconds: Double)? {
        let mask = Self.voicedMask(energiesDB: frameEnergiesDB(samples))
        guard let first = mask.firstIndex(of: true), let last = mask.lastIndex(of: true) else { return nil }
        let voiced = mask.filter { $0 }.count
        let start = first * config.hop
        let end = min(samples.count, last * config.hop + config.frameLength)
        return (Array(samples[start..<end]), Double(voiced) * Double(config.hop) / config.sampleRate)
    }

    /// Averages `ratio` input samples per output sample (box low-pass then decimate) from interleaved-agnostic channels.
    public static func downmixAndResample(
        channels: [UnsafePointer<Float>], frames: Int, sampleRate: Double, target: Double = 16_000
    ) -> [Float] {
        guard frames > 0, !channels.isEmpty, sampleRate > 0 else { return [] }
        var mono = [Float](repeating: 0, count: frames)
        for ch in channels { vDSP_vadd(mono, 1, ch, 1, &mono, 1, vDSP_Length(frames)) }
        if channels.count > 1 {
            var scale = 1 / Float(channels.count)
            vDSP_vsmul(mono, 1, &scale, &mono, 1, vDSP_Length(frames))
        }
        if abs(sampleRate - target) < 1 { return mono }
        let ratio = sampleRate / target
        let outCount = Int(Double(frames) / ratio)
        guard outCount > 0 else { return [] }
        var out = [Float](repeating: 0, count: outCount)
        mono.withUnsafeBufferPointer { p in
            for i in 0..<outCount {
                let a = Int(Double(i) * ratio)
                let b = max(a + 1, min(frames, Int(Double(i + 1) * ratio)))
                var m: Float = 0
                vDSP_meanv(p.baseAddress! + a, 1, &m, vDSP_Length(b - a))
                out[i] = m
            }
        }
        return out
    }
}
