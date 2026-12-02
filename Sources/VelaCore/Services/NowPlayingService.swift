import AppKit
import Foundation

public enum NowPlayingCommand: Sendable, Equatable {
    case play, pause, toggle, next, previous
    case seek(TimeInterval)
}

public enum NowPlayingWingLayout: String, Sendable, CaseIterable, Identifiable {
    case artAndBars, leftOnly, rightOnly
    public var id: String { rawValue }
}

public enum NowPlayingIndicator: String, Sendable, CaseIterable, Identifiable {
    case stillBars, movingBars, glyph
    public var id: String { rawValue }
}

public enum NowPlayingServiceStatus: Sendable, Equatable {
    case stopped, running, unavailable
}

public struct NowPlayingInfo: Sendable, Equatable {
    public var title: String
    public var artist: String?
    public var album: String?
    public var duration: TimeInterval
    public var elapsedAtSample: TimeInterval
    public var sampleDate: Date
    public var rate: Double
    public var isPlaying: Bool
    public var sourcePID: Int?
    public var sourceBundleID: String?
    public var sourceAppName: String?
    public var artworkData: Data?

    public init(
        title: String, artist: String? = nil, album: String? = nil, duration: TimeInterval = 0,
        elapsedAtSample: TimeInterval = 0, sampleDate: Date = Date(), rate: Double = 1, isPlaying: Bool = false,
        sourcePID: Int? = nil, sourceBundleID: String? = nil, sourceAppName: String? = nil, artworkData: Data? = nil
    ) {
        self.title = title; self.artist = artist; self.album = album; self.duration = duration
        self.elapsedAtSample = elapsedAtSample; self.sampleDate = sampleDate; self.rate = rate
        self.isPlaying = isPlaying; self.sourcePID = sourcePID; self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName; self.artworkData = artworkData
    }

    /// Extrapolated playback position, clamped to 0...duration (when duration is known).
    public func elapsed(at now: Date) -> TimeInterval {
        var value = elapsedAtSample
        if isPlaying { value += now.timeIntervalSince(sampleDate) * rate }
        if duration > 0 { value = min(value, duration) }
        return max(0, value)
    }
}

/// One decoded line from the helper's stdout.
public struct NowPlayingSample: Sendable, Equatable {
    public var title: String
    public var artist: String?
    public var album: String?
    public var duration: TimeInterval
    public var elapsed: TimeInterval
    public var timestamp: Date
    public var rate: Double
    public var playing: Bool
    public var pid: Int?
    public var artworkData: Data?

    public init(
        title: String, artist: String? = nil, album: String? = nil, duration: TimeInterval, elapsed: TimeInterval,
        timestamp: Date, rate: Double, playing: Bool, pid: Int? = nil, artworkData: Data? = nil
    ) {
        self.title = title; self.artist = artist; self.album = album; self.duration = duration
        self.elapsed = elapsed; self.timestamp = timestamp; self.rate = rate; self.playing = playing
        self.pid = pid; self.artworkData = artworkData
    }
}

/// One app that currently has a Now Playing session (Chrome, Brave, Music...). No artwork: only the system
/// "current" player's artwork is streamed.
public struct NowPlayingPlayer: Sendable, Equatable, Identifiable {
    public var bundleID: String
    public var name: String
    public var pid: Int?
    public var title: String
    public var artist: String?
    public var duration: TimeInterval
    public var elapsedAtSample: TimeInterval
    public var sampleDate: Date
    public var rate: Double
    public var isPlaying: Bool
    /// True for the player MediaRemote currently considers "the" now-playing app.
    public var isCurrent: Bool
    public var id: String { bundleID }

    public init(
        bundleID: String, name: String, pid: Int? = nil, title: String, artist: String? = nil,
        duration: TimeInterval = 0, elapsedAtSample: TimeInterval = 0, sampleDate: Date = Date(),
        rate: Double = 1, isPlaying: Bool = false, isCurrent: Bool = false
    ) {
        self.bundleID = bundleID; self.name = name; self.pid = pid; self.title = title; self.artist = artist
        self.duration = duration; self.elapsedAtSample = elapsedAtSample; self.sampleDate = sampleDate
        self.rate = rate; self.isPlaying = isPlaying; self.isCurrent = isCurrent
    }

    public func elapsed(at now: Date) -> TimeInterval {
        var value = elapsedAtSample
        if isPlaying { value += now.timeIntervalSince(sampleDate) * rate }
        if duration > 0 { value = min(value, duration) }
        return max(0, value)
    }
}

public enum NowPlayingLine: Sendable, Equatable {
    case empty
    case sample(NowPlayingSample)
    case unavailable
}

public enum NowPlayingParser {
    private struct Payload: Decodable {
        var title: String?
        var artist: String?
        var album: String?
        var duration: Double?
        var elapsed: Double?
        var timestamp: Double?
        var rate: Double?
        var playing: Bool?
        var pid: Int?
        var artwork: String?
        var empty: Bool?
        var error: String?
        var players: [Lossy<PlayerPayload>]?
    }

    /// Lets one malformed player entry be dropped without discarding the whole line.
    private struct Lossy<T: Decodable>: Decodable {
        var value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    private struct PlayerPayload: Decodable {
        var bundle: String
        var name: String?
        var pid: Int?
        var title: String
        var artist: String?
        var duration: Double?
        var elapsed: Double?
        var timestamp: Double?
        var rate: Double?
        var playing: Bool?
        var current: Bool?
    }

    /// Players carried by a helper line (empty for malformed lines or lines without a `players` array).
    /// Entries missing bundle/title are ignored; result is de-duplicated by bundle id (first wins).
    public static func decodePlayers(_ line: String) -> [NowPlayingPlayer] {
        guard let data = line.data(using: .utf8),
              let p = try? JSONDecoder().decode(Payload.self, from: data),
              p.error == nil, let raw = p.players else { return [] }
        var seen = Set<String>()
        var out: [NowPlayingPlayer] = []
        for entry in raw {
            guard let e = entry.value, !e.bundle.isEmpty, !e.title.isEmpty, seen.insert(e.bundle).inserted else { continue }
            let playing = e.playing ?? false
            out.append(NowPlayingPlayer(
                bundleID: e.bundle,
                name: (e.name?.isEmpty == false ? e.name : nil) ?? e.bundle,
                pid: (e.pid ?? 0) > 0 ? e.pid : nil,
                title: e.title, artist: e.artist,
                duration: max(0, e.duration ?? 0), elapsedAtSample: max(0, e.elapsed ?? 0),
                sampleDate: e.timestamp.map { Date(timeIntervalSince1970: $0) } ?? Date(),
                rate: e.rate ?? (playing ? 1 : 0), isPlaying: playing, isCurrent: e.current ?? false
            ))
        }
        return out
    }

    /// Returns nil for malformed / unrecognised lines (never throws).
    public static func decodeLine(_ line: String) -> NowPlayingLine? {
        guard let data = line.data(using: .utf8),
              let p = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
        if p.error != nil { return .unavailable }
        if p.empty == true { return .empty }
        guard let title = p.title, !title.isEmpty else { return nil }
        let playing = p.playing ?? false
        let art = p.artwork.flatMap { Data(base64Encoded: $0) }.flatMap { $0.isEmpty ? nil : $0 }
        return .sample(NowPlayingSample(
            title: title,
            artist: p.artist,
            album: p.album,
            duration: max(0, p.duration ?? 0),
            elapsed: max(0, p.elapsed ?? 0),
            timestamp: p.timestamp.map { Date(timeIntervalSince1970: $0) } ?? Date(),
            rate: p.rate ?? (playing ? 1 : 0),
            playing: playing,
            pid: (p.pid ?? 0) > 0 ? p.pid : nil,
            artworkData: art
        ))
    }

    /// Artwork rule: a line without artwork keeps the previous artwork only while title and artist are unchanged.
    public static func merge(_ sample: NowPlayingSample, previous: NowPlayingInfo?) -> NowPlayingInfo {
        var artwork = sample.artworkData
        if artwork == nil, let previous, previous.title == sample.title, previous.artist == sample.artist {
            artwork = previous.artworkData
        }
        var info = NowPlayingInfo(
            title: sample.title, artist: sample.artist, album: sample.album, duration: sample.duration,
            elapsedAtSample: sample.elapsed, sampleDate: sample.timestamp, rate: sample.rate,
            isPlaying: sample.playing, sourcePID: sample.pid, artworkData: artwork
        )
        if let previous, previous.sourcePID == info.sourcePID {
            info.sourceBundleID = previous.sourceBundleID
            info.sourceAppName = previous.sourceAppName
        }
        return info
    }
}

/// Event-driven system-wide Now Playing source. MediaRemote only answers Apple platform binaries, so a tiny
/// dylib is loaded into `/usr/bin/perl`, which streams one JSON line per change. No polling timers.
@MainActor
public final class NowPlayingService {
    public private(set) var status: NowPlayingServiceStatus = .stopped
    public private(set) var current: NowPlayingInfo?
    /// Every app with a Now Playing session, in `NowPlayingPresentation.ordered` order.
    public private(set) var players: [NowPlayingPlayer] = []
    public var onUpdate: ((NowPlayingInfo?) -> Void)?
    public var onPlayersUpdate: (([NowPlayingPlayer]) -> Void)?
    public var onStatusChange: ((NowPlayingServiceStatus) -> Void)?

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var readerTask: Task<Void, Never>?
    private var restartTask: Task<Void, Never>?
    private var generation = 0
    private var rapidFailures = 0
    private var backoffSeconds: Double = 1
    private var startedAt: Date?
    private var wantsRunning = false

    public init() {}

    public nonisolated static var dylibURL: URL? {
        let url = Bundle.main.resourceURL?.appendingPathComponent("VelaNowPlaying.dylib")
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    private nonisolated static let loaderScript =
        "use DynaLoader; my $h = DynaLoader::dl_load_file($ARGV[0],0) or die DynaLoader::dl_error(); my $s = DynaLoader::dl_find_symbol($h,'vela_np_run') or die 'no symbol'; my $f = DynaLoader::dl_install_xsub('main::run',$s); &$f;"

    public func start() {
        guard !wantsRunning else { return }
        wantsRunning = true
        rapidFailures = 0
        backoffSeconds = 1
        launch()
    }

    public func stop() {
        wantsRunning = false
        restartTask?.cancel()
        restartTask = nil
        generation += 1
        teardownProcess()
        if current != nil {
            current = nil
            onUpdate?(nil)
        }
        updatePlayers([])
        setStatus(.stopped)
    }

    /// Environment for a one-shot helper command. `target` (a bundle id) routes it to that app instead of the
    /// system "current" player.
    public nonisolated static func commandEnvironment(_ command: NowPlayingCommand, target: String? = nil) -> [String: String] {
        var env = ["VELA_NP_MODE": "command"]
        switch command {
        case .play: env["VELA_NP_CMD"] = "play"
        case .pause: env["VELA_NP_CMD"] = "pause"
        case .toggle: env["VELA_NP_CMD"] = "toggle"
        case .next: env["VELA_NP_CMD"] = "next"
        case .previous: env["VELA_NP_CMD"] = "previous"
        case .seek(let t):
            env["VELA_NP_CMD"] = "seek"
            env["VELA_NP_SEEK"] = String(max(0, t))
        }
        if let target, !target.isEmpty { env["VELA_NP_TARGET"] = target }
        return env
    }

    public func send(_ command: NowPlayingCommand, target: String? = nil) {
        guard let dylib = Self.dylibURL else { return }
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "VELA_NP_TARGET")
        env.merge(Self.commandEnvironment(command, target: target)) { _, new in new }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        proc.arguments = ["-e", Self.loaderScript, dylib.path]
        proc.environment = env
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }

    // MARK: - Process lifecycle

    private func launch() {
        guard wantsRunning else { return }
        guard let dylib = Self.dylibURL else {
            setStatus(.unavailable)
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        proc.arguments = ["-e", Self.loaderScript, dylib.path]
        var env = ProcessInfo.processInfo.environment
        env["VELA_NP_MODE"] = "stream"
        proc.environment = env
        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        generation += 1
        let gen = generation
        proc.terminationHandler = { [weak self] _ in
            Task { @MainActor [weak self] in self?.processExited(generation: gen) }
        }
        do {
            try proc.run()
        } catch {
            setStatus(.unavailable)
            return
        }
        process = proc
        NowPlayingHelperPID.set(proc.processIdentifier)
        stdinHandle = inPipe.fileHandleForWriting
        startedAt = Date()
        setStatus(.running)

        let reader = outPipe.fileHandleForReading
        readerTask = Task.detached { [weak self] in
            do {
                for try await line in reader.bytes.lines {
                    guard let parsed = NowPlayingParser.decodeLine(line) else { continue }
                    let players = NowPlayingParser.decodePlayers(line)
                    await self?.handle(parsed, players: players, generation: gen)
                }
            } catch {}
        }
    }

    private func teardownProcess() {
        readerTask?.cancel()
        readerTask = nil
        try? stdinHandle?.close()
        stdinHandle = nil
        if let proc = process, proc.isRunning { proc.terminate() }
        process = nil
        NowPlayingHelperPID.set(0)
    }

    private func processExited(generation gen: Int) {
        guard gen == generation, wantsRunning else { return }
        teardownProcess()
        if status == .unavailable { return }
        if let startedAt, Date().timeIntervalSince(startedAt) > 20 {
            rapidFailures = 0
            backoffSeconds = 1
        }
        rapidFailures += 1
        if rapidFailures >= 5 {
            setStatus(.unavailable)
            return
        }
        let delay = backoffSeconds
        backoffSeconds = min(backoffSeconds * 2, 30)
        restartTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.launch()
        }
    }

    private func updatePlayers(_ new: [NowPlayingPlayer]) {
        let ordered = NowPlayingPresentation.ordered(new)
        guard ordered != players else { return }
        players = ordered
        onPlayersUpdate?(ordered)
    }

    private func handle(_ line: NowPlayingLine, players decoded: [NowPlayingPlayer], generation gen: Int) {
        guard gen == generation else { return }
        if case .unavailable = line {} else { updatePlayers(decoded) }
        switch line {
        case .unavailable:
            teardownProcess()
            setStatus(.unavailable)
        case .empty:
            if current != nil {
                current = nil
                onUpdate?(nil)
            }
        case .sample(let sample):
            var info = NowPlayingParser.merge(sample, previous: current)
            if info.sourceBundleID == nil, let pid = info.sourcePID,
               let app = NSRunningApplication(processIdentifier: pid_t(pid)) {
                info.sourceBundleID = app.bundleIdentifier
                info.sourceAppName = app.localizedName
            }
            if info != current {
                current = info
                onUpdate?(info)
            }
        }
    }

    private func setStatus(_ new: NowPlayingServiceStatus) {
        guard new != status else { return }
        status = new
        onStatusChange?(new)
    }
}
