import AppKit
import CryptoKit
import Foundation
import ServiceManagement

public struct VelaUpdateInfo: Sendable, Equatable {
    public let currentVersion: String
    public let latestVersion: String
    public let releaseURL: URL
    public let downloadURL: URL
    public let sha256URL: URL
    public let isUpdateAvailable: Bool

    public init(
        currentVersion: String,
        latestVersion: String,
        releaseURL: URL,
        downloadURL: URL,
        sha256URL: URL? = nil,
        isUpdateAvailable: Bool
    ) {
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.releaseURL = releaseURL
        self.downloadURL = downloadURL
        self.sha256URL = sha256URL ?? URL(string: downloadURL.absoluteString + ".sha256")!
        self.isUpdateAvailable = isUpdateAvailable
    }
}

public enum VelaUpdateError: LocalizedError, Sendable {
    case checksumUnavailable
    case checksumMismatch
    case mountFailed
    case missingAppInDMG
    case nonBundleRuntime

    public var errorDescription: String? {
        switch self {
        case .checksumUnavailable: return "Could not fetch SHA-256 checksum — opened GitHub Releases safely instead."
        case .checksumMismatch: return "SHA-256 verification failed for downloaded DMG."
        case .mountFailed: return "Could not mount Vela.dmg."
        case .missingAppInDMG: return "Vela.app was not found inside the downloaded DMG."
        case .nonBundleRuntime: return "Running outside a .app bundle — opened DMG in Finder instead."
        }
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
            sha256URL: URL(string: "https://github.com/\(repo)/releases/latest/download/Vela.dmg.sha256")!,
            isUpdateAvailable: isNewer
        )
    }

    /// Computes SHA-256 of `fileURL` and verifies it matches the expected hex digest in `expectedHashLine`.
    public static func verifySHA256(fileURL: URL, expectedHashLine: String) -> Bool {
        guard let expectedHex = expectedHashLine
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .first?
            .lowercased(),
              expectedHex.count == 64,
              let data = try? Data(contentsOf: fileURL) else {
            return false
        }
        let digest = SHA256.hash(data: data)
        let actualHex = digest.map { String(format: "%02x", $0) }.joined()
        return actualHex == expectedHex
    }

    /// 1-click native self-updater: downloads `Vela.dmg`, verifies `Vela.dmg.sha256`, mounts & stages
    /// the new `Vela.app`, swaps it cleanly on exit, and relaunches. Falls back to opening the DMG if unwritable.
    public func downloadAndInstallUpdate(
        _ info: VelaUpdateInfo,
        onProgress: @escaping @Sendable (String) -> Void
    ) async -> Result<String, Error> {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("vela-update-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            return .failure(error)
        }

        onProgress("Downloading Vela v\(info.latestVersion)…")
        let dmgDest = tempDir.appendingPathComponent("Vela.dmg")
        do {
            let (downloadedTemp, response) = try await URLSession.shared.download(from: info.downloadURL)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return .failure(URLError(.badServerResponse))
            }
            if fm.fileExists(atPath: dmgDest.path) { try? fm.removeItem(at: dmgDest) }
            try fm.moveItem(at: downloadedTemp, to: dmgDest)
        } catch {
            return .failure(error)
        }

        // Fail-closed SHA-256 verification: never mount or install an unverified DMG
        onProgress("Verifying SHA-256 checksum…")
        guard let (shaData, shaResp) = try? await URLSession.shared.data(from: info.sha256URL),
              let http = shaResp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let shaText = String(data: shaData, encoding: .utf8),
              !shaText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            try? fm.removeItem(at: tempDir)
            await MainActor.run {
                _ = NSWorkspace.shared.open(info.releaseURL)
            }
            return .failure(VelaUpdateError.checksumUnavailable)
        }
        guard Self.verifySHA256(fileURL: dmgDest, expectedHashLine: shaText) else {
            try? fm.removeItem(at: tempDir)
            return .failure(VelaUpdateError.checksumMismatch)
        }

        let currentAppURL = Bundle.main.bundleURL
        let parentDir = currentAppURL.deletingLastPathComponent()
        guard currentAppURL.pathExtension == "app", fm.isWritableFile(atPath: parentDir.path) else {
            await MainActor.run {
                _ = NSWorkspace.shared.open(dmgDest)
            }
            return .success("Opened verified Vela.dmg — drag Vela.app into Applications.")
        }

        onProgress("Installing Vela v\(info.latestVersion)…")
        let mountPoint = tempDir.appendingPathComponent("mount", isDirectory: true)
        try? fm.createDirectory(at: mountPoint, withIntermediateDirectories: true)

        let attached = await Self.runHdiutil(["attach", dmgDest.path, "-nobrowse", "-quiet", "-mountpoint", mountPoint.path])
        guard attached else {
            await MainActor.run { _ = NSWorkspace.shared.open(dmgDest) }
            return .failure(VelaUpdateError.mountFailed)
        }

        let sourceApp = mountPoint.appendingPathComponent("Vela.app")
        guard fm.fileExists(atPath: sourceApp.path) else {
            _ = await Self.runHdiutil(["detach", mountPoint.path, "-quiet"])
            return .failure(VelaUpdateError.missingAppInDMG)
        }

        let stagedApp = parentDir.appendingPathComponent("Vela.app.new-\(UUID().uuidString.prefix(6))")
        do {
            try fm.copyItem(at: sourceApp, to: stagedApp)
        } catch {
            _ = await Self.runHdiutil(["detach", mountPoint.path, "-quiet"])
            return .failure(error)
        }
        _ = await Self.runHdiutil(["detach", mountPoint.path, "-quiet"])

        // Spawn detached backup-and-rollback swap + relaunch script with shell-safe single-quoted paths
        onProgress("Relaunching Vela v\(info.latestVersion)…")
        let pid = ProcessInfo.processInfo.processIdentifier
        let backupApp = parentDir.appendingPathComponent("Vela.app.bak-\(UUID().uuidString.prefix(6))")
        let qCurrent = Self.shellSingleQuote(currentAppURL.path)
        let qStaged = Self.shellSingleQuote(stagedApp.path)
        let qBackup = Self.shellSingleQuote(backupApp.path)
        let qTemp = Self.shellSingleQuote(tempDir.path)
        let swapScript = """
        #!/usr/bin/env bash
        for i in {1..40}; do
          kill -0 \(pid) 2>/dev/null || break
          sleep 0.15
        done
        if mv \(qCurrent) \(qBackup); then
          if mv \(qStaged) \(qCurrent); then
            rm -rf \(qBackup)
          else
            mv \(qBackup) \(qCurrent)
            rm -rf \(qStaged)
          fi
        else
          rm -rf \(qStaged)
        fi
        xattr -dr com.apple.quarantine \(qCurrent) 2>/dev/null || true
        rm -rf \(qTemp)
        open \(qCurrent)
        """
        let scriptURL = tempDir.appendingPathComponent("swap.sh")
        do {
            try swapScript.write(to: scriptURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/bash")
            proc.arguments = [scriptURL.path]
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try proc.run()
        } catch {
            try? fm.removeItem(at: stagedApp)
            return .failure(error)
        }

        await MainActor.run {
            NSApp.terminate(nil)
        }
        return .success("Updating to Vela v\(info.latestVersion)…")
    }

    private static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func runHdiutil(_ arguments: [String]) async -> Bool {
        await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            proc.arguments = arguments
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                return proc.terminationStatus == 0
            } catch {
                return false
            }
        }.value
    }
}
