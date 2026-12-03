import CoreML
import CryptoKit
import Foundation

/// Which embedding backend a meeting uses.
public enum SpeakerBackend: Equatable, Sendable {
    case mfcc
    case neural(URL)

    /// Neural only when the user opted in AND a usable model is on disk; otherwise the built-in MFCC embedding.
    public static func select(optedIn: Bool, modelURL: URL?) -> SpeakerBackend {
        if optedIn, let modelURL { return .neural(modelURL) }
        return .mfcc
    }
}

/// Opt-in, not-bundled speaker-embedding model: CAM++ (Apache-2.0, 3D-Speaker / Alibaba DAMO) converted to
/// CoreML by `aufklarer/CamPlusPlus-Speaker-CoreML`. Files are pinned to one Hugging Face commit and verified by SHA-256.
public enum SpeakerNeuralModelCatalog {
    public struct RemoteFile: Sendable, Equatable {
        public let path: String
        public let bytes: Int
        public let sha256: String
    }

    public static let modelName = "CamPlusPlus.mlmodelc"
    public static let repository = "aufklarer/CamPlusPlus-Speaker-CoreML"
    public static let revision = "c3cbd83f0c1028cf753b3e3e67639854218206a1"
    public static let license = "Apache-2.0"
    public static let inputFrames = 500
    public static let inputBands = 80
    public static let embeddingSize = 192
    public static let userDefaultsKey = "vela.diarization.neuralOptIn"

    public static let files: [RemoteFile] = [
        RemoteFile(path: "coremldata.bin", bytes: 381, sha256: "8a92c38810ab12796c1c9c6ff49a47fc3c539dc73fd55f79ae6084c995695b1b"),
        RemoteFile(path: "metadata.json", bytes: 2015, sha256: "fab69ba7f236533e3cbb1163f071d8655ef994a6c52ea0e15a17d622e79543a3"),
        RemoteFile(path: "model.mil", bytes: 755_748, sha256: "bae40fe39195bf878cc28e65eca8924d1a558aa892914fa14a3530b194ed228d"),
        RemoteFile(path: "analytics/coremldata.bin", bytes: 243, sha256: "078a62ad867e7b005f4a8a4b4326291b3b6cc88956550a219914d48209998592"),
        RemoteFile(path: "weights/weight.bin", bytes: 13_932_672, sha256: "c877516a45280e1f2d8834a905a65a9a45c4007ee3a7b2983b4ebe4586fa2ab2")
    ]

    public static var totalBytes: Int { files.reduce(0) { $0 + $1.bytes } }
    public static var approximateMegabytes: Int { Int((Double(totalBytes) / 1_000_000).rounded()) }

    public static func url(for file: RemoteFile) -> URL {
        URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(modelName)/\(file.path)")!
    }

    public static func installedDirectory(in root: URL = SpeakerDiarizationService.modelsDirectoryURL) -> URL {
        root.appendingPathComponent(modelName, isDirectory: true)
    }

    /// Cheap presence + size check (full hashes are verified at download time).
    public static func isInstalled(in root: URL = SpeakerDiarizationService.modelsDirectoryURL) -> Bool {
        let dir = installedDirectory(in: root)
        return files.allSatisfy { f in
            let attrs = try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(f.path).path)
            return (attrs?[.size] as? NSNumber)?.intValue == f.bytes
        }
    }

    /// The model to use: the pinned download if installed, else a user-provided `.mlmodelc`/`.mlpackage` dropped in the folder.
    public static func resolvedModelURL(in root: URL = SpeakerDiarizationService.modelsDirectoryURL) -> URL? {
        if isInstalled(in: root) { return installedDirectory(in: root) }
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return files.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .first { $0.pathExtension == "mlmodelc" || $0.pathExtension == "mlpackage" }
    }
}

public enum SpeakerModelChecksum {
    public static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func matches(_ actualHex: String, expected: String) -> Bool {
        actualHex.lowercased() == expected.lowercased()
    }
}

public enum SpeakerModelDownloadError: Error, LocalizedError, Sendable {
    case badStatus(Int)
    case checksumMismatch(String)
    case sizeMismatch(String)

    public var errorDescription: String? {
        switch self {
        case .badStatus(let code): return "Model server answered HTTP \(code)."
        case .checksumMismatch(let f): return "Downloaded file failed its integrity check (\(f))."
        case .sizeMismatch(let f): return "Downloaded file has an unexpected size (\(f))."
        }
    }
}

/// Downloads the pinned model files into a staging folder, verifies every SHA-256, then moves the folder into place.
public enum SpeakerNeuralModelDownloader {
    public static func download(
        into root: URL = SpeakerDiarizationService.modelsDirectoryURL,
        session: URLSession = .shared,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let staging = root.appendingPathComponent(".download-\(UUID().uuidString)", isDirectory: true)
        let stagedModel = staging.appendingPathComponent(SpeakerNeuralModelCatalog.modelName, isDirectory: true)
        try fm.createDirectory(at: stagedModel, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let total = Double(SpeakerNeuralModelCatalog.totalBytes)
        var done = 0.0
        for file in SpeakerNeuralModelCatalog.files {
            let dest = stagedModel.appendingPathComponent(file.path)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: dest.path, contents: nil)
            let handle = try FileHandle(forWritingTo: dest)
            var hasher = SHA256()
            var written = 0
            do {
                let (bytes, response) = try await session.bytes(from: SpeakerNeuralModelCatalog.url(for: file))
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    throw SpeakerModelDownloadError.badStatus(http.statusCode)
                }
                var chunk = Data()
                chunk.reserveCapacity(1 << 16)
                for try await byte in bytes {
                    chunk.append(byte)
                    if chunk.count >= 1 << 16 {
                        hasher.update(data: chunk)
                        try handle.write(contentsOf: chunk)
                        written += chunk.count
                        progress(min(1, (done + Double(written)) / total))
                        chunk.removeAll(keepingCapacity: true)
                    }
                }
                if !chunk.isEmpty {
                    hasher.update(data: chunk)
                    try handle.write(contentsOf: chunk)
                    written += chunk.count
                }
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            guard written == file.bytes else { throw SpeakerModelDownloadError.sizeMismatch(file.path) }
            let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard SpeakerModelChecksum.matches(hex, expected: file.sha256) else {
                throw SpeakerModelDownloadError.checksumMismatch(file.path)
            }
            done += Double(file.bytes)
            progress(min(1, done / total))
        }

        let final = SpeakerNeuralModelCatalog.installedDirectory(in: root)
        if fm.fileExists(atPath: final.path) { try fm.removeItem(at: final) }
        try fm.moveItem(at: stagedModel, to: final)
        progress(1)
    }

    public static func remove(from root: URL = SpeakerDiarizationService.modelsDirectoryURL) {
        try? FileManager.default.removeItem(at: SpeakerNeuralModelCatalog.installedDirectory(in: root))
    }
}

/// Loaded CoreML speaker-embedding model (expects `[1, 500, 80]` log-mel features, outputs `[1, N]`).
public final class SpeakerNeuralModel: @unchecked Sendable {
    private let model: MLModel
    private let inputName: String
    private let inputType: MLMultiArrayDataType

    /// Accepts a compiled `.mlmodelc` directly, or compiles a `.mlpackage`/`.mlmodel` first.
    public init?(contentsOf url: URL) {
        let compiled: URL
        if url.pathExtension == "mlmodelc" {
            compiled = url
        } else if let c = try? MLModel.compileModel(at: url) {
            compiled = c
        } else {
            return nil
        }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        guard let model = try? MLModel(contentsOf: compiled, configuration: config),
              let input = model.modelDescription.inputDescriptionsByName.first(where: {
                  $0.value.multiArrayConstraint?.shape.map(\.intValue) == [1, SpeakerNeuralModelCatalog.inputFrames, SpeakerNeuralModelCatalog.inputBands]
              }),
              let constraint = input.value.multiArrayConstraint,
              model.modelDescription.outputDescriptionsByName.values.contains(where: { $0.multiArrayConstraint != nil })
        else { return nil }
        self.model = model
        self.inputName = input.key
        self.inputType = constraint.dataType
    }

    /// Embedding from 80-band log-mel frames (already mean-normalised). Short input is tiled to 500 frames,
    /// long input is averaged over up to three 500-frame windows.
    public func embed(logMel frames: [[Float]]) -> [Float]? {
        let target = SpeakerNeuralModelCatalog.inputFrames
        guard frames.count >= 20 else { return nil }
        var windows: [[[Float]]] = []
        if frames.count <= target {
            windows = [(0..<target).map { frames[$0 % frames.count] }]
        } else {
            let count = min(3, frames.count / target)
            let stride = count > 1 ? (frames.count - target) / (count - 1) : 0
            windows = (0..<count).map { Array(frames[($0 * stride)..<($0 * stride + target)]) }
        }
        var sum: [Float] = []
        for window in windows {
            guard let e = run(window) else { continue }
            if sum.isEmpty { sum = e } else { for i in 0..<e.count { sum[i] += e[i] } }
        }
        return sum.isEmpty ? nil : sum
    }

    private func run(_ window: [[Float]]) -> [Float]? {
        let bands = SpeakerNeuralModelCatalog.inputBands
        guard let array = try? MLMultiArray(shape: [1, NSNumber(value: window.count), NSNumber(value: bands)], dataType: inputType) else { return nil }
        for (t, row) in window.enumerated() {
            for b in 0..<bands { array[t * bands + b] = NSNumber(value: row[b]) }
        }
        guard let provider = try? MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: array)]),
              let out = try? model.prediction(from: provider),
              let name = out.featureNames.first(where: { out.featureValue(for: $0)?.multiArrayValue != nil }),
              let result = out.featureValue(for: name)?.multiArrayValue
        else { return nil }
        return (0..<result.count).map { result[$0].floatValue }
    }
}
