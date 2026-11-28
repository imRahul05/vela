import AppKit
import Foundation

public struct InstalledBrowser: Identifiable, Sendable, Equatable, Hashable {
    public let id: String        // Bundle identifier
    public let name: String      // Display name (e.g., "Google Chrome", "Brave Browser", "DuckDuckGo", "Safari")
    public let appURL: URL
    public let supportsTabPeek: Bool

    public init(id: String, name: String, appURL: URL, supportsTabPeek: Bool = false) {
        self.id = id
        self.name = name
        self.appURL = appURL
        self.supportsTabPeek = supportsTabPeek
    }
}

public struct ActiveBrowserTab: Sendable, Equatable {
    public let browserId: String
    public let title: String
    public let url: URL?

    public init(browserId: String, title: String, url: URL?) {
        self.browserId = browserId
        self.title = title
        self.url = url
    }
}

/// Discovers all installed macOS browsers dynamically and handles zero-permission launching,
/// URL routing, per-browser web search, and opt-in on-demand active-tab peeking.
@MainActor
public final class BrowserService {
    private static let chromiumBundleIds: Set<String> = [
        "com.google.Chrome",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "company.thebrowser.Browser",
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera"
    ]

    private static let safariBundleId = "com.apple.Safari"

    private static let preferredOrder: [String] = [
        "com.google.Chrome",
        "com.brave.Browser",
        "com.duckduckgo.macos.browser",
        "com.apple.Safari",
        "company.thebrowser.Browser",
        "org.mozilla.firefox"
    ]

    public init() {}

    /// Dynamically discovers every installed web browser registered to handle HTTPS URLs.
    public func discoverInstalledBrowsers() -> [InstalledBrowser] {
        guard let probeURL = URL(string: "https://example.com") else { return [] }
        let appURLs = NSWorkspace.shared.urlsForApplications(toOpen: probeURL)

        var seenIds = Set<String>()
        var browsers: [InstalledBrowser] = []

        for appURL in appURLs {
            guard let bundle = Bundle(url: appURL),
                  let bundleId = bundle.bundleIdentifier,
                  !seenIds.contains(bundleId) else {
                continue
            }
            // Filter out non-browser helpers if any
            let lowerId = bundleId.lowercased()
            if lowerId.contains("webkit") || lowerId.contains("helper") {
                continue
            }
            seenIds.insert(bundleId)

            let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? appURL.deletingPathExtension().lastPathComponent

            let supportsPeek = Self.chromiumBundleIds.contains(bundleId) || bundleId == Self.safariBundleId

            browsers.append(InstalledBrowser(
                id: bundleId,
                name: displayName,
                appURL: appURL,
                supportsTabPeek: supportsPeek
            ))
        }

        return browsers.sorted { lhs, rhs in
            let lIdx = Self.preferredOrder.firstIndex(of: lhs.id) ?? Int.max
            let rIdx = Self.preferredOrder.firstIndex(of: rhs.id) ?? Int.max
            if lIdx != rIdx { return lIdx < rIdx }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public func icon(for browser: InstalledBrowser) -> NSImage {
        let img = NSWorkspace.shared.icon(forFile: browser.appURL.path)
        img.size = NSSize(width: 24, height: 24)
        return img
    }

    public func findBrowser(matching query: String, in browsers: [InstalledBrowser]) -> InstalledBrowser? {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return browsers.first }
        return browsers.first(where: {
            $0.name.lowercased().contains(needle) || $0.id.lowercased().contains(needle)
        })
    }

    /// Launches or activates the chosen browser.
    public func launchOrFocus(_ browser: InstalledBrowser) {
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == browser.id }) {
            running.activate(options: [.activateAllWindows])
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: browser.appURL, configuration: config)
    }

    /// Opens an explicit URL inside the chosen browser.
    public func open(url: URL, in browser: InstalledBrowser) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: browser.appURL, configuration: config)
    }

    /// Parses user input (either a URL/localhost address or a search query) and opens it in the target browser.
    @discardableResult
    public func openInput(_ rawInput: String, in browser: InstalledBrowser) -> URL? {
        guard let url = Self.resolveURL(from: rawInput, browserBundleId: browser.id) else {
            return nil
        }
        open(url: url, in: browser)
        return url
    }

    /// Pure URL / search resolver (also unit-tested without launching apps).
    public nonisolated static func resolveURL(from rawInput: String, browserBundleId: String) -> URL? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Already has a scheme (http://, https://, file://, etc.)
        if let direct = URL(string: trimmed), let scheme = direct.scheme, !scheme.isEmpty,
           (scheme == "http" || scheme == "https" || scheme == "file") {
            return direct
        }

        // Localhost or IP:port shorthand (e.g., "localhost:3000", "127.0.0.1:8080")
        let lower = trimmed.lowercased()
        if !trimmed.contains(" ") && (lower.hasPrefix("localhost") || lower.hasPrefix("127.0.0.1")) {
            return URL(string: "http://\(trimmed)")
        }

        // Domain-like shorthand (e.g., "github.com", "docs.swift.org/path")
        if !trimmed.contains(" ") && trimmed.contains(".") {
            return URL(string: "https://\(trimmed)")
        }

        // Otherwise build a search URL (DuckDuckGo for DuckDuckGo browser, Google for others)
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
        if browserBundleId.lowercased().contains("duckduckgo") {
            return URL(string: "https://duckduckgo.com/?q=\(encoded)")
        }
        return URL(string: "https://www.google.com/search?q=\(encoded)")
    }

    /// Focuses any running app matching one of the provided bundle identifiers (or app name).
    @discardableResult
    public func focusApp(bundleIds: [String], fallbackName: String? = nil) -> Bool {
        let running = NSWorkspace.shared.runningApplications
        for bundleId in bundleIds {
            if let app = running.first(where: { $0.bundleIdentifier?.lowercased() == bundleId.lowercased() }) {
                app.activate(options: [.activateAllWindows])
                return true
            }
        }
        if let fallbackName, !fallbackName.isEmpty {
            let needle = fallbackName.lowercased()
            if let app = running.first(where: {
                ($0.localizedName?.lowercased().contains(needle) == true)
                    || ($0.bundleIdentifier?.lowercased().contains(needle) == true)
            }) {
                app.activate(options: [.activateAllWindows])
                return true
            }
        }
        return false
    }

    /// Opt-in, strictly on-demand active tab peek for running Chromium browsers and Safari.
    /// Never polled in the background; only runs when the user explicitly enables it and opens the Browsers tab.
    public func fetchActiveTab(for browser: InstalledBrowser) -> ActiveBrowserTab? {
        guard browser.supportsTabPeek else { return nil }
        let isRunning = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == browser.id }
        guard isRunning else { return nil }

        let scriptSource: String
        if browser.id == Self.safariBundleId {
            scriptSource = """
            tell application id "\(browser.id)"
                if (count of windows) > 0 then
                    set t to current tab of front window
                    return (name of t) & "|||" & (URL of t)
                end if
            end tell
            """
        } else {
            scriptSource = """
            tell application id "\(browser.id)"
                if (count of windows) > 0 then
                    set t to active tab of front window
                    return (title of t) & "|||" & (URL of t)
                end if
            end tell
            """
        }

        var errorDict: NSDictionary?
        guard let script = NSAppleScript(source: scriptSource),
              let result = script.executeAndReturnError(&errorDict).stringValue else {
            return nil
        }

        let parts = result.components(separatedBy: "|||")
        guard let title = parts.first, !title.isEmpty else { return nil }
        let url = parts.count > 1 ? URL(string: parts[1]) : nil
        return ActiveBrowserTab(browserId: browser.id, title: title, url: url)
    }
}
