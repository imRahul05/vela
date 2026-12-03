@preconcurrency import AVFoundation
import Foundation

public enum DiarizationMode: String, Decodable, Sendable, CaseIterable {
    case acoustic = "Acoustic (0 KB)"
    case neuralModel = "Neural CoreML (opt-in)"
}

/// Which speaker a finished remote turn belongs to, plus the utterance handle used by the end-of-meeting re-clustering.
public struct SpeakerTag: Sendable, Equatable {
    public let label: String
    public let utteranceID: Int?
    public init(label: String, utteranceID: Int?) {
        self.label = label
        self.utteranceID = utteranceID
    }
}

/// On-device diarization for the remote (system audio) stream.
/// - Default: Accelerate MFCC+delta mean/std embedding per turn (0 KB download).
/// - Optional: CAM++ CoreML embedding (opt-in download, see `SpeakerNeuralModelCatalog`).
/// All audio processing runs on a private serial queue; the turn audio buffer is capped (30 s).
public final class SpeakerDiarizationService: @unchecked Sendable {
    public static let modelsDirectoryURL: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Vela/models", isDirectory: true)
    }()

    public static let maxTurnSeconds = 30
    public static let sampleRate = 16_000.0

    private let queue = DispatchQueue(label: "com.local.vela.diarization", qos: .utility)
    private var clusterer: SpeakerClusterer
    private var turnSamples: [Float] = []
    private var backend: SpeakerBackend = .mfcc
    private var neural: SpeakerNeuralModel?
    private let mfccFeatures = SpeakerAudioFeatures()
    private lazy var neuralFeatures: SpeakerAudioFeatures = {
        var c = SpeakerAudioFeatures.Config()
        c.melBands = 80
        c.highFreq = 8_000
        c.waveformScale = 32_768
        return SpeakerAudioFeatures(config: c)
    }()

    public init(params: SpeakerClusterer.Params? = nil) {
        var p = params ?? SpeakerClusterer.Params()
        if params == nil { p.prior = SpeakerPrior.mfcc }
        clusterer = SpeakerClusterer(params: p)
    }

    public static var hasLocalNeuralModel: Bool { SpeakerNeuralModelCatalog.resolvedModelURL() != nil }

    public static var neuralOptedIn: Bool {
        UserDefaults.standard.bool(forKey: SpeakerNeuralModelCatalog.userDefaultsKey)
    }

    /// Prepares a fresh meeting. Falls back to MFCC when the neural model is not opted in, missing, or fails to load.
    @discardableResult
    public func reset(optedInToNeural: Bool = SpeakerDiarizationService.neuralOptedIn, modelURL: URL? = nil) -> SpeakerBackend {
        queue.sync {
            turnSamples.removeAll(keepingCapacity: false)
            var params = clusterer.params
            let selected = SpeakerBackend.select(optedIn: optedInToNeural, modelURL: optedInToNeural ? (modelURL ?? SpeakerNeuralModelCatalog.resolvedModelURL()) : nil)
            if case .neural(let url) = selected, let model = SpeakerNeuralModel(contentsOf: url) {
                neural = model
                backend = selected
                // Neural embeddings share a large common component; centre on the meeting's own mean (uniform scale).
                params.prior = SpeakerClusterer.Prior(
                    mean: [Float](repeating: 0, count: SpeakerNeuralModelCatalog.embeddingSize),
                    std: [Float](repeating: 1, count: SpeakerNeuralModelCatalog.embeddingSize),
                    weight: 3
                )
                params.threshold = SpeakerPrior.neuralThreshold
            } else {
                neural = nil
                backend = .mfcc
                params.prior = SpeakerPrior.mfcc
                params.threshold = SpeakerPrior.mfccThreshold
            }
            clusterer = SpeakerClusterer(params: params)
            return backend
        }
    }

    public var activeBackend: SpeakerBackend { queue.sync { backend } }

    /// Test/harness hook: replace clustering parameters before a run.
    public func configure(_ params: SpeakerClusterer.Params) {
        queue.sync { clusterer = SpeakerClusterer(params: params) }
    }

    /// Feeds a remote PCM buffer. The buffer is downmixed and resampled to 16 kHz mono synchronously
    /// (the capture callback owns it), then appended on the diarization queue.
    public func ingestAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData else { return }
        let channels = (0..<Int(buffer.format.channelCount)).map { UnsafePointer(data[$0]) }
        let mono = SpeakerAudioFeatures.downmixAndResample(
            channels: channels, frames: Int(buffer.frameLength), sampleRate: buffer.format.sampleRate
        )
        guard !mono.isEmpty else { return }
        queue.async { [self] in appendSamples(mono) }
    }

    /// Test/harness hook: feed 16 kHz mono samples directly.
    public func ingestSamples(_ samples: [Float]) {
        queue.async { [self] in appendSamples(samples) }
    }

    private func appendSamples(_ samples: [Float]) {
        turnSamples.append(contentsOf: samples)
        let cap = Self.maxTurnSeconds * Int(Self.sampleRate)
        if turnSamples.count > cap { turnSamples.removeFirst(turnSamples.count - cap) }
    }

    /// Labels the audio gathered since the previous call, then clears the turn buffer.
    public func identifyCurrentSpeaker() -> SpeakerTag {
        queue.sync {
            let samples = turnSamples
            turnSamples.removeAll(keepingCapacity: true)
            return identifyLocked(samples: samples)
        }
    }

    /// Harness hook: identify an explicit 16 kHz segment without touching the live buffer.
    public func identify(samples: [Float]) -> SpeakerTag {
        queue.sync { identifyLocked(samples: samples) }
    }

    private func identifyLocked(samples: [Float]) -> SpeakerTag {
        if let (embedding, seconds) = embedLocked(samples) {
            let (id, label) = clusterer.assign(raw: embedding, duration: seconds)
            return SpeakerTag(label: SpeakerClusterer.labelName(label), utteranceID: id)
        }
        // No usable speech: keep the previous speaker.
        return SpeakerTag(label: SpeakerClusterer.labelName(clusterer.lastLabel ?? 1), utteranceID: nil)
    }

    private func embedLocked(_ samples: [Float]) -> (embedding: [Float], seconds: Double)? {
        if let neural, case .neural = backend {
            guard let trimmed = neuralFeatures.trimmedToSpeech(samples), trimmed.voicedSeconds >= 0.3 else { return nil }
            var mel = neuralFeatures.logMel(trimmed.samples)
            guard !mel.isEmpty else { return nil }
            // Cepstral mean normalisation over time, as the model was trained.
            let width = mel[0].count
            var mean = [Float](repeating: 0, count: width)
            for row in mel { for d in 0..<width { mean[d] += row[d] } }
            for d in 0..<width { mean[d] /= Float(mel.count) }
            for t in mel.indices { for d in 0..<width { mel[t][d] -= mean[d] } }
            if var e = neural.embed(logMel: mel) {
                SpeakerAudioFeatures.l2Normalize(&e)
                return (e, trimmed.voicedSeconds)
            }
            return nil
        }
        guard let v = mfccFeatures.mfccEmbedding(samples: samples) else { return nil }
        return (v.embedding, v.voicedSeconds)
    }

    /// Pure entry point: assign an already computed embedding.
    public func assign(embedding: [Float], duration: Double) -> SpeakerTag {
        queue.sync {
            let (id, label) = clusterer.assign(raw: embedding, duration: duration)
            return SpeakerTag(label: SpeakerClusterer.labelName(label), utteranceID: id)
        }
    }

    /// Final pass: re-cluster the whole meeting. Returns `utteranceID -> "Speaker N"`.
    public func recluster() -> [Int: String] {
        queue.sync {
            clusterer.recluster().mapValues { SpeakerClusterer.labelName($0) }
        }
    }

    public var speakerCount: Int { queue.sync { clusterer.speakerCount } }
}

/// Population statistics for the MFCC embedding so the very first utterances of a meeting are already comparable.
/// Values are generated by `scripts/` tooling from a bank of synthetic voices (see the PR notes); they only scale
/// dimensions and are blended with the meeting's own statistics as it progresses.
public enum SpeakerPrior {
    public static let mfccThreshold: Float = 0.6
    public static let neuralThreshold: Float = 0.6
    public static let mfcc: SpeakerClusterer.Prior? = SpeakerPriorData.mfcc
}
