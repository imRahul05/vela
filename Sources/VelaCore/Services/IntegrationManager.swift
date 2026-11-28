import Foundation

public struct IntegrationStatus: Identifiable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let accentHex: String
    public let configPath: String
    public let isInstalled: Bool
    public let isConnected: Bool

    public init(
        id: String,
        displayName: String,
        accentHex: String,
        configPath: String,
        isInstalled: Bool,
        isConnected: Bool
    ) {
        self.id = id
        self.displayName = displayName
        self.accentHex = accentHex
        self.configPath = configPath
        self.isInstalled = isInstalled
        self.isConnected = isConnected
    }
}

/// Pluggable installer protocol so any future adapter (Codex, Cursor, etc.) can support
/// zero-config auto-detection, non-destructive connect, and clean disconnect.
public protocol AgentIntegration: Sendable {
    var id: String { get }
    var displayName: String { get }
    var accentHex: String { get }
    var configFileURL: URL { get }
    func isInstalled() -> Bool
    func isConnected() -> Bool
    func connect() throws
    func disconnect() throws
}

/// Non-destructive, idempotent integration for Claude Code CLI (`~/.claude/settings.json`).
public struct ClaudeCodeIntegration: AgentIntegration {
    public let id = "claude-code"
    public let displayName = "Claude Code"
    public let accentHex = "#E07B54"
    public let configFileURL: URL
    private let claudeDirURL: URL

    private static let marker = "X-Vela-Adapter: claude-code"
    private static let command = "curl -s --max-time 1 -X POST http://127.0.0.1:7878/event -H 'Content-Type: application/json' -H 'X-Vela-Adapter: claude-code' --data-binary @- >/dev/null 2>&1 || true"
    private static let hookEvents = ["UserPromptSubmit", "Stop", "Notification", "PermissionRequest"]

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.claudeDirURL = homeDirectory.appendingPathComponent(".claude", isDirectory: true)
        self.configFileURL = claudeDirURL.appendingPathComponent("settings.json")
    }

    public func isInstalled() -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: claudeDirURL.path) { return true }
        let binaryPaths = [
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/claude").path
        ]
        return binaryPaths.contains { fm.fileExists(atPath: $0) }
    }

    public func isConnected() -> Bool {
        guard let data = try? Data(contentsOf: configFileURL),
              let text = String(data: data, encoding: .utf8) else {
            return false
        }
        return text.contains(Self.marker)
    }

    public func connect() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: claudeDirURL, withIntermediateDirectories: true)

        var root: [String: Any] = [:]
        if let existingData = try? Data(contentsOf: configFileURL),
           let parsed = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] {
            root = parsed
        }

        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        let velaHandler: [String: Any] = [
            "matcher": "",
            "hooks": [
                [
                    "type": "command",
                    "command": Self.command
                ]
            ]
        ]

        for eventName in Self.hookEvents {
            var groups = (hooks[eventName] as? [[String: Any]]) ?? []
            let alreadyPresent = groups.contains { group in
                guard let innerHooks = group["hooks"] as? [[String: Any]] else { return false }
                return innerHooks.contains { ($0["command"] as? String)?.contains(Self.marker) == true }
            }
            if !alreadyPresent {
                groups.append(velaHandler)
            }
            hooks[eventName] = groups
        }

        root["hooks"] = hooks
        let output = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try output.write(to: configFileURL, options: .atomic)
    }

    public func disconnect() throws {
        guard let existingData = try? Data(contentsOf: configFileURL),
              var root = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any],
              var hooks = root["hooks"] as? [String: Any] else {
            return
        }

        for eventName in Self.hookEvents {
            guard var groups = hooks[eventName] as? [[String: Any]] else { continue }
            groups.removeAll { group in
                guard let innerHooks = group["hooks"] as? [[String: Any]] else { return false }
                return innerHooks.contains { ($0["command"] as? String)?.contains(Self.marker) == true }
            }
            if groups.isEmpty {
                hooks.removeValue(forKey: eventName)
            } else {
                hooks[eventName] = groups
            }
        }

        root["hooks"] = hooks
        let output = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try output.write(to: configFileURL, options: .atomic)
    }
}

/// Non-destructive, idempotent integration for Antigravity App, CLI, and IDE (`~/.gemini/config/hooks.json`).
public struct AntigravityIntegration: AgentIntegration {
    public let id = "antigravity"
    public let displayName = "Antigravity"
    public let accentHex = "#6EA8FF"
    public let configFileURL: URL
    private let geminiConfigDir: URL
    private let geminiRootDir: URL

    private static let hookKey = "vela-notch-alerts"
    private static let command = "(curl -s --max-time 1 -X POST http://127.0.0.1:7878/event -H 'Content-Type: application/json' -H 'X-Vela-Adapter: antigravity' --data-binary @- >/dev/null 2>&1 || true); echo '{}'"

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.geminiRootDir = homeDirectory.appendingPathComponent(".gemini", isDirectory: true)
        self.geminiConfigDir = geminiRootDir.appendingPathComponent("config", isDirectory: true)
        self.configFileURL = geminiConfigDir.appendingPathComponent("hooks.json")
    }

    public func isInstalled() -> Bool {
        FileManager.default.fileExists(atPath: geminiRootDir.path)
    }

    public func isConnected() -> Bool {
        guard let data = try? Data(contentsOf: configFileURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return root[Self.hookKey] != nil
    }

    public func connect() throws {
        try FileManager.default.createDirectory(at: geminiConfigDir, withIntermediateDirectories: true)

        var root: [String: Any] = [:]
        if let existingData = try? Data(contentsOf: configFileURL),
           let parsed = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] {
            root = parsed
        }

        let handler: [String: Any] = [
            "type": "command",
            "command": Self.command,
            "timeout": 3
        ]

        root[Self.hookKey] = [
            "PreInvocation": [handler],
            "Stop": [handler]
        ]

        let output = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try output.write(to: configFileURL, options: .atomic)
    }

    public func disconnect() throws {
        guard let existingData = try? Data(contentsOf: configFileURL),
              var root = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] else {
            return
        }
        root.removeValue(forKey: Self.hookKey)
        let output = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try output.write(to: configFileURL, options: .atomic)
    }
}

/// Manages auto-detection and zero-config hook installation across all supported tools.
public actor IntegrationManager {
    private let integrations: [any AgentIntegration]

    public init(integrations: [any AgentIntegration]? = nil) {
        self.integrations = integrations ?? [
            AntigravityIntegration(),
            ClaudeCodeIntegration()
        ]
    }

    public func statuses() -> [IntegrationStatus] {
        integrations.map { item in
            IntegrationStatus(
                id: item.id,
                displayName: item.displayName,
                accentHex: item.accentHex,
                configPath: item.configFileURL.path,
                isInstalled: item.isInstalled(),
                isConnected: item.isConnected()
            )
        }
    }

    /// Automatically connects every installed tool that isn't connected yet (idempotent, non-destructive).
    @discardableResult
    public func autoConnectInstalled() -> [IntegrationStatus] {
        for item in integrations where item.isInstalled() && !item.isConnected() {
            try? item.connect()
        }
        return statuses()
    }

    public func setConnected(_ connect: Bool, for id: String) throws -> [IntegrationStatus] {
        guard let item = integrations.first(where: { $0.id == id }) else {
            return statuses()
        }
        if connect {
            try item.connect()
        } else {
            try item.disconnect()
        }
        return statuses()
    }
}
