import CoreGraphics
import Foundation

/// Pure helpers for the notch share shelf and the on-demand LocalDrop engine.
/// Kept free of AppKit/WebKit so `VelaSelfTest` can check them.
public enum ShareShelfLogic {
    /// The live LocalDrop deployment. Users can point Vela at their own server (Settings → defaults key below).
    public static let defaultServer = "https://localdrop.up.railway.app"
    public static let serverDefaultsKey = "vela.localdrop.server"
    public static let shelfEnabledKey = "vela.shareShelf.enabled"
    public static let alwaysReadyKey = "vela.localdrop.alwaysReady"

    /// How long "Receive" keeps the Mac visible to other devices.
    public static let receiveWindow: TimeInterval = 10 * 60
    /// LocalDrop shuts itself down after this long with nothing to do (no transfer, no receive window, shelf closed).
    public static let idleShutdown: TimeInterval = 2 * 60
    /// Files above this size are never copied into the web view's memory (fallback route only).
    public static let fallbackMaxBytes: Int64 = 256 * 1024 * 1024

    /// Only https servers, or plain http on this Mac for local development. Returns the origin URL (no path, query or fragment).
    public static func normalizedServer(_ raw: String?) -> URL? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let comps = URLComponents(string: text),
              let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased(), !host.isEmpty,
              comps.user == nil, comps.password == nil else { return nil }
        let isLocal = host == "localhost" || host == "127.0.0.1"
        guard scheme == "https" || (scheme == "http" && isLocal) else { return nil }
        var origin = URLComponents()
        origin.scheme = scheme
        origin.host = host
        origin.port = comps.port
        return origin.url
    }

    public static func resolvedServer(_ stored: String?) -> URL {
        normalizedServer(stored) ?? URL(string: defaultServer)!
    }

    /// The page Vela loads in its hidden web view.
    public static func embedURL(server: URL) -> URL {
        var comps = URLComponents(url: server, resolvingAgainstBaseURL: false) ?? URLComponents()
        comps.path = "/"
        comps.queryItems = [URLQueryItem(name: "embed", value: "vela")]
        return comps.url ?? server
    }

    /// The link another device opens to join a pairing key, e.g. `https://…/?key=482-913`.
    public static func keyLink(server: URL, key: String) -> URL {
        var comps = URLComponents(url: server, resolvingAgainstBaseURL: false) ?? URLComponents()
        comps.path = "/"
        comps.queryItems = [URLQueryItem(name: "key", value: key)]
        return comps.url ?? server
    }

    /// True when `scheme://host:port` of `url` is exactly the server's origin.
    public static func isSameOrigin(_ url: URL?, as server: URL) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return false }
        return scheme == server.scheme?.lowercased()
            && host == server.host?.lowercased()
            && effectivePort(url) == effectivePort(server)
    }

    public static func isSameOrigin(scheme: String, host: String, port: Int, as server: URL) -> Bool {
        let p = port == 0 ? defaultPort(for: scheme) : port
        return scheme.lowercased() == server.scheme?.lowercased()
            && host.lowercased() == server.host?.lowercased()
            && p == effectivePort(server)
    }

    private static func defaultPort(for scheme: String) -> Int { scheme.lowercased() == "http" ? 80 : 443 }

    private static func effectivePort(_ url: URL) -> Int {
        url.port ?? defaultPort(for: url.scheme ?? "https")
    }

    /// File names come from other people's devices: keep only a safe last path component.
    public static func sanitizedFileName(_ raw: String) -> String {
        var name = (raw as NSString).lastPathComponent
        let banned = CharacterSet(charactersIn: "/:\\\u{0}").union(.controlCharacters).union(.newlines)
        name = String(name.unicodeScalars.map { banned.contains($0) ? "_" : Character($0) })
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespaces)
        if name.count > 180 {
            let ext = (name as NSString).pathExtension
            let stem = String((name as NSString).deletingPathExtension.prefix(160))
            name = ext.isEmpty ? stem : "\(stem).\(ext.prefix(16))"
        }
        return name.isEmpty ? "LocalDrop file" : name
    }

    /// `report.pdf`, `report 2.pdf`, `report 3.pdf`… inside `folder`, never overwriting.
    public static func uniqueDestination(for name: String, in folder: URL, exists: (URL) -> Bool) -> URL {
        let safe = sanitizedFileName(name)
        var candidate = folder.appendingPathComponent(safe)
        guard exists(candidate) else { return candidate }
        let ext = (safe as NSString).pathExtension
        let stem = (safe as NSString).deletingPathExtension
        for n in 2...9_999 {
            let next = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            candidate = folder.appendingPathComponent(next)
            if !exists(candidate) { return candidate }
        }
        return folder.appendingPathComponent("\(UUID().uuidString)-\(safe)")
    }

    /// The zone in which a dragged file opens the shelf: a box hanging under the top-centre of the screen.
    /// Coordinates are AppKit screen points (origin bottom-left).
    public static func dragZone(screenFrame: CGRect, notchWidth: CGFloat) -> CGRect {
        let width = max(notchWidth, 180) + 320
        let height: CGFloat = 120
        return CGRect(x: screenFrame.midX - width / 2, y: screenFrame.maxY - height, width: width, height: height)
    }

    /// "9:58 left"
    public static func countdownText(until end: Date, now: Date = Date()) -> String {
        let remaining = max(0, Int(end.timeIntervalSince(now).rounded(.up)))
        return String(format: "%d:%02d left", remaining / 60, remaining % 60)
    }

    public static func byteText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    /// Two letters for a device tile: "Swift Falcon" → "SF", "pixel" → "PI".
    public static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" }).filter { !$0.isEmpty }
        if words.count >= 2 { return (String(words[0].prefix(1)) + String(words[1].prefix(1))).uppercased() }
        return String(name.prefix(2)).uppercased()
    }
}
