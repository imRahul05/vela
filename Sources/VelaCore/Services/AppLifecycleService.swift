import Foundation
import ServiceManagement

public struct VelaUpdateInfo: Sendable, Equatable {
    public let currentVersion: String
    public let latestVersion: String
    public let releaseURL: URL
    public let downloadURL: URL
    public let isUpdateAvailable: Bool

    public init(
        currentVersion: String,
        latestVersion: String,
        releaseURL: URL,
        downloadURL: URL,
        isUpdateAvailable: Bool
    ) {
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.releaseURL = releaseURL
        self.downloadURL = downloadURL
        self.isUpdateAvailable = isUpdateAvailable
    }
}

/// Manages native macOS Launch at Login (`SMAppService.mainApp`) and lightweight GitHub Release update checks.
public final class AppLifecycleService: Sendable {
    public static let defaultRepo = "imRahul05/vela"
    public static let fallbackVersion = "1.1.0"

    public init() {}

    public var currentAppVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? Self.fallbackVersion
    }

    public var isLaunchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @discardableResult
    public func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return isLaunchAtLoginEnabled
        } catch {
            return isLaunchAtLoginEnabled
        }
    }

    /// Compares semantic versions like `"1.0.2"` vs `"1.0.1"` (strips leading `"v"`).
    public static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        let lhs = parseVersion(candidate)
        let rhs = parseVersion(current)
        let maxCount = max(lhs.count, rhs.count)
        for idx in 0..<maxCount {
            let a = idx < lhs.count ? lhs[idx] : 0
            let b = idx < rhs.count ? rhs[idx] : 0
            if a != b { return a > b }
        }
        return false
    }

    private static func parseVersion(_ raw: String) -> [Int] {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^v", with: "", options: .regularExpression)
            .split(separator: "-", maxSplits: 1).first.map(String.init) ?? raw
        return cleaned.split(separator: ".").map { Int($0) ?? 0 }
    }

    /// Queries GitHub's latest release API once on demand or silently on launch.
    public func checkForUpdates(
        currentVersion: String? = nil,
        repo: String = AppLifecycleService.defaultRepo
    ) async -> VelaUpdateInfo? {
        let current = currentVersion ?? currentAppVersion
        guard let apiURL = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            return nil
        }

        var request = URLRequest(url: apiURL)
        request.timeoutInterval = 8
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Vela-macOS/\(current)", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else {
            return nil
        }

        let htmlURLString = (json["html_url"] as? String) ?? "https://github.com/\(repo)/releases/latest"
        let releaseURL = URL(string: htmlURLString) ?? URL(string: "https://github.com/\(repo)/releases/latest")!
        let downloadURL = URL(string: "https://github.com/\(repo)/releases/latest/download/Vela.dmg")!
        let latestClean = tag.replacingOccurrences(of: "^v", with: "", options: .regularExpression)
        let isNewer = Self.isVersion(latestClean, newerThan: current)

        return VelaUpdateInfo(
            currentVersion: current,
            latestVersion: latestClean,
            releaseURL: releaseURL,
            downloadURL: downloadURL,
            isUpdateAvailable: isNewer
        )
    }
}
