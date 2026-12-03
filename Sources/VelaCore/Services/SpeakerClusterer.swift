import Accelerate
import Foundation

/// Embedding-agnostic online speaker clustering with a final re-clustering pass.
/// Not thread-safe; `SpeakerDiarizationService` serialises access on its queue.
public struct SpeakerClusterer: Sendable {
    /// Population statistics used to standardise raw (non-neural) embeddings before cosine comparison.
    public struct Prior: Sendable, Equatable {
        public var mean: [Float]
        public var std: [Float]
        /// Pseudo-observation count: how many real utterances it takes to outweigh the prior.
        public var weight: Float
        public init(mean: [Float], std: [Float], weight: Float = 6) {
            self.mean = mean
            self.std = std
            self.weight = weight
        }
    }

    public struct Params: Sendable, Equatable {
        public var threshold: Float = 0.5
        /// How far the adaptive per-cluster threshold may drop below `threshold`.
        public var adaptiveSlack: Float = 0.12
        public var maxSpeakers = 8
        /// Voiced seconds below which a segment inherits the previous speaker instead of voting.
        public var minDuration: Double = 1.2
        public var maxUtterances = 2_000
        public var prior: Prior?
        public init() {}
    }

    public struct Utterance: Sendable, Equatable {
        public let id: Int
        public let raw: [Float]
        public let duration: Double
        public var label: Int
        public let isShort: Bool
    }

    private struct Cluster: Sendable {
        var label: Int
        var centroid: [Float]
        var weight: Float
        var count: Int
        var simMean: Float = 0
        var simM2: Float = 0
        var simCount = 0
    }

    public var params: Params
    public private(set) var utterances: [Utterance] = []
    private var clusters: [Cluster] = []
    private var nextID = 0
    private var nextLabel = 1
    private var statCount: Float = 0
    private var statMean: [Float] = []
    private var statM2: [Float] = []

    public init(params: Params = Params()) { self.params = params }

    public static func labelName(_ label: Int) -> String { "Speaker \(label)" }

    public var speakerCount: Int { clusters.count }
    public var lastLabel: Int? { utterances.last?.label }

    public mutating func reset() {
        utterances.removeAll()
        clusters.removeAll()
        nextID = 0
        nextLabel = 1
        statCount = 0
        statMean = []
        statM2 = []
    }

    // MARK: - Standardisation

    static let maxAdapt: Float = 0.5

    private func whitening() -> (mean: [Float], scale: [Float])? {
        guard let prior = params.prior else { return nil }
        let dim = prior.mean.count
        let n = statCount
        // The meeting's own statistics may take over at most `maxAdapt`: a single-voice meeting has almost no
        // variance of its own, and whitening by it would blow intra-speaker noise up into fake speakers.
        let a = min(Self.maxAdapt, n / (n + prior.weight))
        var mean = prior.mean
        var scale = [Float](repeating: 1, count: dim)
        for d in 0..<dim {
            let runMean = statMean.isEmpty ? prior.mean[d] : statMean[d]
            mean[d] = prior.mean[d] * (1 - a) + runMean * a
            let runVar = n > 1 ? statM2[d] / (n - 1) : prior.std[d] * prior.std[d]
            let variance = prior.std[d] * prior.std[d] * (1 - a) + runVar * a
            scale[d] = 1 / max(sqrt(variance), 1e-4)
        }
        return (mean, scale)
    }

    private static func prepared(_ raw: [Float], whitening: (mean: [Float], scale: [Float])?) -> [Float] {
        var v = raw
        if let w = whitening {
            // Clip so out-of-distribution dimensions (e.g. a perfectly stationary tone) cannot dominate the cosine.
            for d in 0..<v.count { v[d] = min(4, max(-4, (v[d] - w.mean[d]) * w.scale[d])) }
        }
        SpeakerAudioFeatures.l2Normalize(&v)
        return v
    }

    private static func dot(_ a: [Float], _ b: [Float]) -> Float {
        var r: Float = 0
        vDSP_dotpr(a, 1, b, 1, &r, vDSP_Length(a.count))
        return r
    }

    private mutating func observe(_ raw: [Float]) {
        if statMean.isEmpty {
            statMean = [Float](repeating: 0, count: raw.count)
            statM2 = [Float](repeating: 0, count: raw.count)
        }
        statCount += 1
        for d in 0..<raw.count {
            let delta = raw[d] - statMean[d]
            statMean[d] += delta / statCount
            statM2[d] += delta * (raw[d] - statMean[d])
        }
    }

    // MARK: - Online assignment

    /// Assigns an utterance with a usable embedding. `duration` is voiced seconds.
    public mutating func assign(raw: [Float], duration: Double) -> (id: Int, label: Int) {
        let id = nextID
        nextID += 1
        let isShort = duration < params.minDuration

        if isShort {
            let label = lastLabel ?? nearestLabel(raw) ?? openCluster(raw, duration: duration)
            append(Utterance(id: id, raw: raw, duration: duration, label: label, isShort: true))
            return (id, label)
        }

        observe(raw)
        let w = whitening()
        let v = Self.prepared(raw, whitening: w)
        var best: Int?
        var bestSim: Float = -2
        for (i, c) in clusters.enumerated() {
            let s = Self.dot(v, Self.prepared(c.centroid, whitening: w))
            if s > bestSim { bestSim = s; best = i }
        }
        let weight = Float(min(duration, 10))
        if let i = best, bestSim >= effectiveThreshold(clusters[i]) {
            update(i, with: raw, weight: weight, sim: bestSim)
            let label = clusters[i].label
            append(Utterance(id: id, raw: raw, duration: duration, label: label, isShort: false))
            return (id, label)
        }
        if clusters.count < params.maxSpeakers {
            let label = openCluster(raw, duration: duration)
            append(Utterance(id: id, raw: raw, duration: duration, label: label, isShort: false))
            return (id, label)
        }
        let i = best ?? 0
        update(i, with: raw, weight: weight, sim: bestSim)
        let label = clusters[i].label
        append(Utterance(id: id, raw: raw, duration: duration, label: label, isShort: false))
        return (id, label)
    }

    private func effectiveThreshold(_ c: Cluster) -> Float {
        guard c.simCount >= 3 else { return params.threshold }
        let sd = sqrt(c.simM2 / Float(c.simCount - 1))
        let adaptive = c.simMean - 2.5 * sd
        return min(params.threshold, max(params.threshold - params.adaptiveSlack, adaptive))
    }

    private func nearestLabel(_ raw: [Float]) -> Int? {
        guard !clusters.isEmpty else { return nil }
        let w = whitening()
        let v = Self.prepared(raw, whitening: w)
        return clusters.max { Self.dot(v, Self.prepared($0.centroid, whitening: w)) < Self.dot(v, Self.prepared($1.centroid, whitening: w)) }?.label
    }

    private mutating func openCluster(_ raw: [Float], duration: Double) -> Int {
        let label = nextLabel
        nextLabel += 1
        clusters.append(Cluster(label: label, centroid: raw, weight: Float(min(duration, 10)), count: 1))
        return label
    }

    private mutating func update(_ i: Int, with raw: [Float], weight: Float, sim: Float) {
        var c = clusters[i]
        let total = c.weight + weight
        let a = weight / total
        for d in 0..<raw.count { c.centroid[d] += (raw[d] - c.centroid[d]) * a }
        c.weight = total
        c.count += 1
        c.simCount += 1
        let delta = sim - c.simMean
        c.simMean += delta / Float(c.simCount)
        c.simM2 += delta * (sim - c.simMean)
        clusters[i] = c
    }

    private mutating func append(_ u: Utterance) {
        utterances.append(u)
        if utterances.count > params.maxUtterances {
            utterances.removeFirst(utterances.count - params.maxUtterances)
        }
    }

    // MARK: - Final pass

    /// Agglomerative re-clustering over every stored utterance. Returns `utteranceID -> label`, with labels kept
    /// aligned to the online ones wherever clusters overlap so user-assigned names stay valid.
    public mutating func recluster() -> [Int: Int] {
        let longs = utterances.filter { !$0.isShort }
        guard !longs.isEmpty else { return Dictionary(uniqueKeysWithValues: utterances.map { ($0.id, $0.label) }) }

        // Recompute population statistics from the whole meeting.
        statCount = 0; statMean = []; statM2 = []
        for u in longs { observe(u.raw) }
        let w = whitening()

        // Seeds: singletons, or online groups for very long meetings (keeps the matrix small).
        var members: [[Int]] // indices into `longs`
        if longs.count <= 400 {
            members = longs.indices.map { [$0] }
        } else {
            var byLabel: [Int: [Int]] = [:]
            for (i, u) in longs.enumerated() { byLabel[u.label, default: []].append(i) }
            members = byLabel.keys.sorted().map { byLabel[$0]! }
        }
        func weight(_ i: Int) -> Float { Float(min(longs[i].duration, 10)) }
        func centroid(of idx: [Int]) -> [Float] {
            var sum = [Float](repeating: 0, count: longs[0].raw.count)
            var total: Float = 0
            for i in idx {
                let wi = weight(i)
                total += wi
                for d in 0..<sum.count { sum[d] += longs[i].raw[d] * wi }
            }
            for d in 0..<sum.count { sum[d] /= max(total, 1e-6) }
            return sum
        }
        var cents = members.map { Self.prepared(centroid(of: $0), whitening: w) }
        var alive = Array(repeating: true, count: members.count)
        var sim = [[Float]](repeating: [Float](repeating: -2, count: members.count), count: members.count)
        for i in 0..<members.count { for j in (i + 1)..<max(i + 1, members.count) {
            let s = Self.dot(cents[i], cents[j]); sim[i][j] = s; sim[j][i] = s
        } }
        var aliveCount = members.count
        while aliveCount > 1 {
            var bi = -1, bj = -1
            var best: Float = -3
            for i in 0..<members.count where alive[i] {
                for j in (i + 1)..<max(i + 1, members.count) where alive[j] && sim[i][j] > best {
                    best = sim[i][j]; bi = i; bj = j
                }
            }
            guard bi >= 0, best >= params.threshold || aliveCount > params.maxSpeakers else { break }
            members[bi] += members[bj]
            alive[bj] = false
            aliveCount -= 1
            cents[bi] = Self.prepared(centroid(of: members[bi]), whitening: w)
            for k in 0..<members.count where alive[k] && k != bi {
                let s = Self.dot(cents[bi], cents[k]); sim[bi][k] = s; sim[k][bi] = s
            }
        }
        let finalGroups = members.indices.filter { alive[$0] }.map { members[$0] }

        // Align final groups with online labels by duration-weighted overlap (greedy).
        var overlap: [(group: Int, label: Int, secs: Double)] = []
        for (g, group) in finalGroups.enumerated() {
            var perLabel: [Int: Double] = [:]
            for i in group { perLabel[longs[i].label, default: 0] += longs[i].duration }
            for (label, secs) in perLabel { overlap.append((g, label, secs)) }
        }
        overlap.sort { $0.secs > $1.secs }
        var groupLabel: [Int: Int] = [:]
        var taken = Set<Int>()
        for o in overlap where groupLabel[o.group] == nil && !taken.contains(o.label) {
            groupLabel[o.group] = o.label
            taken.insert(o.label)
        }
        var fresh = (clusters.map(\.label).max() ?? 0) + 1
        for g in finalGroups.indices where groupLabel[g] == nil {
            while taken.contains(fresh) { fresh += 1 }
            groupLabel[g] = fresh
            taken.insert(fresh)
        }

        var labelOfUtterance: [Int: Int] = [:]
        for (g, group) in finalGroups.enumerated() {
            for i in group { labelOfUtterance[longs[i].id] = groupLabel[g]! }
        }
        // Short segments inherit the previous utterance's final label.
        var previous: Int? = nil
        var result: [Int: Int] = [:]
        for u in utterances {
            let label: Int
            if let l = labelOfUtterance[u.id] { label = l }
            else { label = previous ?? u.label }
            result[u.id] = label
            previous = label
        }
        // Leading short utterances (no previous) take the first long utterance's label.
        if let firstLong = utterances.first(where: { !$0.isShort }), let l = result[firstLong.id] {
            for u in utterances {
                if !u.isShort { break }
                result[u.id] = l
            }
        }

        // Rebuild online state so later calls stay consistent with the final labels.
        for i in utterances.indices { utterances[i].label = result[utterances[i].id] ?? utterances[i].label }
        clusters = finalGroups.enumerated().map { g, group in
            var c = Cluster(label: groupLabel[g]!, centroid: centroid(of: group),
                            weight: group.reduce(0) { $0 + weight($1) }, count: group.count)
            c.simCount = 0
            return c
        }
        nextLabel = max(nextLabel, (clusters.map(\.label).max() ?? 0) + 1)
        return result
    }
}
