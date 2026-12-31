import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// Pure helpers for the notch share shelf and the on-demand LocalDrop engine.
/// Kept free of AppKit/WebKit so `VelaSelfTest` can check them.
public enum ShareShelfLogic {
    /// The live LocalDrop deployment. Users can point Vela at their own server (Settings → defaults key below).
    public static let defaultServer = "https://localdrop.up.railway.app"
    public static let serverDefaultsKey = "vela.localdrop.server"
    public static let shelfEnabledKey = "vela.shareShelf.enabled"
    public static let alwaysReadyKey = "vela.localdrop.alwaysReady"
    /// Last "linked" state the LocalDrop page reported, so the shelf can say so before the page is loaded.
    public static let linkedKey = "vela.localdrop.linked"

    /// How long "Receive" keeps the Mac visible to other devices.
    public static let receiveWindow: TimeInterval = 10 * 60
    /// LocalDrop shuts itself down after this long with nothing to do (no transfer, no receive window, shelf closed).
    public static let idleShutdown: TimeInterval = 2 * 60
    /// Files above this size are never copied into the web view's memory (fallback route only).
    public static let fallbackMaxBytes: Int64 = 256 * 1024 * 1024

    /// Only https servers, or plain http on this Mac for local development. Returns the origin URL (no path, query or fragment).
    public static func normalizedServer(_ raw: String?) -> URL? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if !text.contains("://") {
            let isLocal = text.hasPrefix("localhost") || text.hasPrefix("127.0.0.1")
            text = (isLocal ? "http://" : "https://") + text
        }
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

    // MARK: Link with my browser (everything here comes from the page, so it is checked)

    /// Exactly "123-456": ASCII digits only.
    public static func isLinkCode(_ code: String) -> Bool {
        let bytes = Array(code.utf8)
        return bytes.count == 7 && bytes.enumerated().allSatisfy { i, b in i == 3 ? b == UInt8(ascii: "-") : (48...57).contains(b) }
    }

    /// The link that makes the default browser join this Mac, e.g. `https://…/#link=482-913`.
    /// The code sits in the fragment, so it is not sent to the server with the page request.
    public static func browserLink(server: URL, code: String) -> URL? {
        guard isLinkCode(code), var comps = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return nil }
        comps.path = "/"
        comps.query = nil
        comps.fragment = "link=\(code)"
        return comps.url
    }

    /// The two-digit number both sides show before a link is approved.
    public static func linkCheckNumber(_ raw: Any?) -> Int? {
        guard let value = (raw as? NSNumber)?.doubleValue, value == value.rounded(), (10...99).contains(value) else { return nil }
        return Int(value)
    }

    /// One short line from untrusted text: no line breaks, control or direction-override characters.
    public static func shortLabel(_ raw: Any?, max: Int, fallback: String) -> String {
        let banned = CharacterSet.controlCharacters.union(.newlines)
        let kept = String.UnicodeScalarView(((raw as? String) ?? "").unicodeScalars.filter { !banned.contains($0) }.prefix(max))
        let text = String(kept).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? fallback : text
    }

    /// LocalDrop servers from before a command existed answer it with "Unknown command: …".
    public static func isUnknownCommand(_ message: String?) -> Bool {
        message?.contains("Unknown command") == true
    }

    /// Plain words for `link-ended`.
    public static func linkEndedText(_ reason: String) -> (title: String, detail: String) {
        switch reason {
        case "declined": return ("Link declined", "Nothing was linked.")
        case "cancelled": return ("Link cancelled", "Nothing was linked.")
        case "expired": return ("The code expired", "Press \u{201C}Link with my browser\u{201D} to try again.")
        case "left": return ("Your browser left", "Press \u{201C}Link with my browser\u{201D} to try again.")
        default: return ("Linking stopped", "Nothing was linked.")
        }
    }

    // MARK: Key session

    /// After a transfer, with nothing left to send, a key session ends once it has been this quiet.
    public static let keyQuietWindow: TimeInterval = 10 * 60

    /// When a key session ends by itself. While files wait (or move) it lasts as long as the key,
    /// because people open links late.
    public static func keyDeadline(expires: Date, lastTransfer: Date?, queued: Int, busy: Bool) -> Date {
        guard let lastTransfer, queued == 0, !busy else { return expires }
        return min(expires, lastTransfer.addingTimeInterval(keyQuietWindow))
    }

    /// New files join the ones still waiting; nothing waiting is replaced.
    public static func queued(_ waiting: [URL], adding files: [URL]) -> [URL] {
        files.reduce(into: waiting) { list, url in
            if !list.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) { list.append(url) }
        }
    }

    /// Who gets the waiting files without being asked: the first device that isn't in `served`.
    /// `connected` holds device identities, which survive a browser switching tabs.
    public static func keyAutoTarget(connected: [String], served: Set<String>) -> String? {
        connected.first { !served.contains($0) }
    }

    public enum KeyEnd: Equatable, Sendable {
        case byUser, expired, quiet
        /// The link no longer reaches this Mac.
        case lost
        /// No key could be made.
        case failed
    }

    /// What to say when a key session ends; nil when there is nothing the user needs to know.
    public static func keyEndedText(_ reason: KeyEnd, unsent: Int) -> (title: String, detail: String)? {
        let nothing = "Nothing was sent."
        switch reason {
        case .byUser, .quiet: return nil
        case .expired: return unsent > 0 ? ("The link expired", nothing) : nil
        case .lost: return ("The link stopped working", unsent > 0 ? nothing : "Make a new key to share again.")
        case .failed: return ("Couldn't make a link", "\(nothing) Check your connection and try again.")
        }
    }

    /// The still mark beside the collapsed notch while a key session is live.
    public static func keyIndicator(code: String?, progress: Double?, reconnecting: Bool) -> (symbol: String, text: String) {
        if let progress { return ("arrow.up", "\(Int((min(max(progress, 0), 1) * 100).rounded()))%") }
        return (reconnecting ? "wifi.slash" : "key.fill", code ?? "…")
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

    /// Sizes and speeds come from other people's devices: a made-up one must not overflow a sum and stop the app.
    public static func byteCount(_ raw: Any?) -> Double {
        guard let value = (raw as? NSNumber)?.doubleValue, value.isFinite else { return 0 }
        return min(max(value, 0), 1_125_899_906_842_624) // 1 PB
    }

    /// File names come from other people's devices: keep only a safe last path component.
    public static func sanitizedFileName(_ raw: String) -> String {
        var name = (raw as NSString).lastPathComponent
        let banned = CharacterSet(charactersIn: "/:\\\u{0}").union(.controlCharacters).union(.newlines)
        let joiners: ClosedRange<Unicode.Scalar> = "\u{200C}"..."\u{200D}" // inside family emoji and Persian words
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: name.unicodeScalars.map { banned.contains($0) && !joiners.contains($0) ? "_" : $0 })
        name = String(scalars)
        while let first = name.first, first == "." || first.isWhitespace { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespaces)
        // Disks count bytes, not characters (255 at most), and " 2" may still be added.
        if name.utf8.count > 180 {
            let ext = String((name as NSString).pathExtension.prefix(16))
            var stem = (name as NSString).deletingPathExtension
            while stem.utf8.count > 160 - min(ext.utf8.count, 64) { stem.removeLast() }
            name = ext.isEmpty ? stem : "\(stem).\(ext)"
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

    // MARK: Share Shelf App Connectors (WhatsApp, Telegram, Mail/Gmail, Slack, Discord, Signal, Teams)

    public struct ShareConnectorDescriptor: Sendable, Equatable {
        public let id: String
        public let title: String
        public let bundleIdentifiers: [String]
        public let preferDirectOpen: Bool

        public init(id: String, title: String, bundleIdentifiers: [String], preferDirectOpen: Bool) {
            self.id = id
            self.title = title
            self.bundleIdentifiers = bundleIdentifiers
            self.preferDirectOpen = preferDirectOpen
        }
    }

    /// Ordered list of messaging connectors auto-discovered when installed on this Mac.
    public static let knownAppConnectors: [ShareConnectorDescriptor] = [
        ShareConnectorDescriptor(
            id: "whatsapp",
            title: "WhatsApp",
            bundleIdentifiers: ["net.whatsapp.WhatsApp", "desktop.WhatsApp"],
            preferDirectOpen: true
        ),
        ShareConnectorDescriptor(
            id: "telegram",
            title: "Telegram",
            bundleIdentifiers: ["ru.keepcoder.Telegram", "org.telegram.desktop"],
            preferDirectOpen: true
        ),
        ShareConnectorDescriptor(
            id: "slack",
            title: "Slack",
            bundleIdentifiers: ["com.tinyspeck.slackmacgap"],
            preferDirectOpen: false
        ),
        ShareConnectorDescriptor(
            id: "discord",
            title: "Discord",
            bundleIdentifiers: ["com.hnc.Discord"],
            preferDirectOpen: false
        ),
        ShareConnectorDescriptor(
            id: "signal",
            title: "Signal",
            bundleIdentifiers: ["org.whispersystems.signal-desktop"],
            preferDirectOpen: false
        ),
        ShareConnectorDescriptor(
            id: "teams",
            title: "Teams",
            bundleIdentifiers: ["com.microsoft.teams2", "com.microsoft.teams"],
            preferDirectOpen: false
        )
    ]

    /// Bundle IDs of browsers that may be registered as the system `mailto:` handler (e.g. Gmail in Chrome).
    public static let browserBundleIDs: Set<String> = [
        "com.google.chrome",
        "com.google.chrome.canary",
        "com.apple.safari",
        "company.thebrowser.browser",
        "com.brave.browser",
        "org.mozilla.firefox",
        "com.microsoft.edgemac",
        "com.operasoftware.opera",
        "com.vivaldi.vivaldi",
        "app.zen-browser.zen",
        "com.kagi.kagimacos"
    ]

    public static let gmailComposeURL = URL(string: "https://mail.google.com/mail/?view=cm&fs=1")!

    public static func isBrowserBundleID(_ bundleID: String?) -> Bool {
        guard let normalized = bundleID?.lowercased(), !normalized.isEmpty else { return false }
        return browserBundleIDs.contains(normalized)
    }

    /// Display label for the dynamic Mail tile based on the user's real default `mailto:` handler.
    public static func mailTileTitle(defaultHandlerBundleID: String?, appName: String?) -> String {
        guard let id = defaultHandlerBundleID?.lowercased(), !id.isEmpty else { return "Mail" }
        if id == "com.apple.mail" { return "Mail" }
        if isBrowserBundleID(id) {
            return id.contains("chrome") ? "Gmail" : "Mail"
        }
        let trimmed = appName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Mail" : trimmed
    }

    /// Checks whether every file extension conforms to at least one `LSItemContentTypes` UTI declared by an app.
    public static func declaredContentTypesAccept(fileExtensions: [String], declaredIdentifiers: [String]) -> Bool {
        guard !fileExtensions.isEmpty, !declaredIdentifiers.isEmpty else { return false }
        let declaredTypes = declaredIdentifiers.compactMap { UTType($0) }
        guard !declaredTypes.isEmpty else { return false }
        if declaredTypes.contains(where: { $0 == .data || $0 == .item || $0 == .content }) {
            return true
        }
        return fileExtensions.allSatisfy { ext in
            guard !ext.isEmpty, let fileType = UTType(filenameExtension: ext) else { return false }
            return declaredTypes.contains { fileType.conforms(to: $0) }
        }
    }
}
