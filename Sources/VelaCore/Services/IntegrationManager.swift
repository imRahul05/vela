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
    /// True when the integration is connected but its installed config predates the current version.
    func needsUpgrade() -> Bool
}

extension AgentIntegration {
    public func needsUpgrade() -> Bool { false }
}

public enum IntegrationError: Error, Equatable {
    /// The existing config could not be parsed; Vela leaves the user's file untouched.
    case unreadableConfig(String)
    /// The tool already runs a command of the user's in the one slot Vela would need.
    case slotTaken(String)
}

/// Non-destructive, idempotent integration for Claude Code CLI (`~/.claude/settings.json`).
public struct ClaudeCodeIntegration: AgentIntegration {
    public let id = "claude-code"
    public let displayName = "Claude Code"
    public let accentHex = "#E07B54"
    public let configFileURL: URL
    private let claudeDirURL: URL

    private static let marker = "X-Vela-Adapter: claude-code"
    private static let eventCommand = "[ -n \"${VELA_HANDOFF:-}\" ] && exit 0; curl -s --max-time 1 -X POST http://127.0.0.1:7878/event -H 'Content-Type: application/json' -H 'X-Vela-Adapter: claude-code' --data-binary @- >/dev/null 2>&1 || true"
    private static let approvalCommand = "[ -n \"${VELA_HANDOFF:-}\" ] && echo '{}' && exit 0; curl -s --max-time 58 -X POST http://127.0.0.1:7878/approval -H 'Content-Type: application/json' -H 'X-Vela-Adapter: claude-code' --data-binary @- 2>/dev/null || echo '{}'"
    /// Every hook event Vela installs. SessionEnd / SubagentStop / PreToolUse were added in 1.8.1;
    /// `needsUpgrade()` detects installs that lack them so existing users get them on next launch.
    static let hookEvents = [
        "UserPromptSubmit", "PreToolUse", "Notification", "PermissionRequest",
        "SubagentStop", "Stop", "SessionEnd"
    ]
    /// Claude's own default hook timeout is 60s; the approval hook's curl gives up at 58s and the broker at 55s.
    private static let approvalTimeoutSeconds = 60
    private static let eventTimeoutSeconds = 5

    static func handler(for eventName: String) -> [String: Any] {
        let isApproval = eventName == "PermissionRequest"
        return [
            "matcher": "",
            "hooks": [
                [
                    "type": "command",
                    "command": isApproval ? approvalCommand : eventCommand,
                    "timeout": isApproval ? approvalTimeoutSeconds : eventTimeoutSeconds
                ] as [String: Any]
            ]
        ]
    }

    private static func isVelaGroup(_ group: [String: Any]) -> Bool {
        guard let innerHooks = group["hooks"] as? [[String: Any]] else { return false }
        return innerHooks.contains { ($0["command"] as? String)?.contains(marker) == true }
    }

    /// Parsed settings, `[:]` for a missing/empty file, nil when the file exists but is not a JSON object.
    private func loadRoot() -> [String: Any]? {
        guard let data = try? Data(contentsOf: configFileURL) else { return [:] }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    public func needsUpgrade() -> Bool {
        guard isConnected(), let root = loadRoot(), let hooks = root["hooks"] as? [String: Any] else { return false }
        for eventName in Self.hookEvents {
            let expected = Self.handler(for: eventName)["hooks"] as? [[String: Any]]
            let expectedCommand = expected?.first?["command"] as? String
            let expectedTimeout = expected?.first?["timeout"] as? Int
            let groups = (hooks[eventName] as? [[String: Any]]) ?? []
            let ok = groups.contains { group in
                guard Self.isVelaGroup(group), let inner = group["hooks"] as? [[String: Any]] else { return false }
                return inner.contains { ($0["command"] as? String) == expectedCommand && ($0["timeout"] as? Int) == expectedTimeout }
            }
            if !ok { return true }
        }
        return false
    }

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
        return text.contains(Self.marker) && text.contains("/approval") && text.contains("VELA_HANDOFF")
    }

    public func connect() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: claudeDirURL, withIntermediateDirectories: true)

        // Never overwrite a settings file we cannot parse: that would destroy the user's config.
        guard var root = loadRoot() else {
            throw IntegrationError.unreadableConfig(configFileURL.path)
        }
        if let rawHooks = root["hooks"], !(rawHooks is [String: Any]) {
            throw IntegrationError.unreadableConfig(configFileURL.path)
        }
        var hooks = (root["hooks"] as? [String: Any]) ?? [:]

        for eventName in Self.hookEvents {
            var groups = (hooks[eventName] as? [[String: Any]]) ?? []
            // Drop any older Vela handler (idempotent upgrade); foreign hooks are untouched.
            groups.removeAll { Self.isVelaGroup($0) }
            groups.append(Self.handler(for: eventName))
            hooks[eventName] = groups
        }

        root["hooks"] = hooks
        let output = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        let existing = try? Data(contentsOf: configFileURL)
        if existing == output { return }
        if let existing, !existing.isEmpty {
            let backup = configFileURL.appendingPathExtension("vela-backup")
            try? fm.removeItem(at: backup)
            try? fm.copyItem(at: configFileURL, to: backup)
        }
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

/// Non-destructive, idempotent integration for Antigravity App, CLI, and IDE.
/// Antigravity 2.37+ only runs hooks shipped inside a plugin (`~/.gemini/config/plugins/<name>/hooks.json`, next to a
/// `plugin.json`), so Vela installs a small `vela-notch` plugin. The legacy `~/.gemini/config/hooks.json` entry is kept
/// for older Antigravity versions.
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
        self.pluginDir = geminiConfigDir.appendingPathComponent("plugins/vela-notch", isDirectory: true)
    }

    /// `~/.gemini/config/plugins/vela-notch` (plugin.json + hooks.json at the plugin root).
    public let pluginDir: URL

    private static var hookGroups: [String: Any] {
        let handler: [String: Any] = ["type": "command", "command": command, "timeout": 3]
        return [hookKey: ["PreInvocation": [handler], "Stop": [handler]]]
    }

    private static var pluginManifest: [String: Any] { [
        "name": "vela-notch",
        "displayName": "Vela Notch Alerts",
        "version": "1.0.0",
        "description": "Sends Antigravity working / finished events to the Vela notch app on this Mac (http://127.0.0.1:7878). Managed by Vela."
    ] }

    private static func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }

    /// True when the plugin is missing or its hooks differ from what this Vela version writes.
    public func needsUpgrade() -> Bool {
        guard isConnected() else { return false }
        let hooksURL = pluginDir.appendingPathComponent("hooks.json")
        guard FileManager.default.fileExists(atPath: pluginDir.appendingPathComponent("plugin.json").path),
              let data = try? Data(contentsOf: hooksURL),
              let current = try? JSONSerialization.jsonObject(with: data) as? NSDictionary else { return true }
        return !current.isEqual(to: Self.hookGroups)
    }

    private func writePlugin() throws {
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        try Self.json(Self.pluginManifest).write(to: pluginDir.appendingPathComponent("plugin.json"), options: .atomic)
        try Self.json(Self.hookGroups).write(to: pluginDir.appendingPathComponent("hooks.json"), options: .atomic)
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

        // Never overwrite a file we cannot parse (a comment is enough): that would destroy the user's hooks.
        var root: [String: Any] = [:]
        if let existingData = try? Data(contentsOf: configFileURL), !existingData.isEmpty {
            guard let parsed = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] else {
                throw IntegrationError.unreadableConfig(configFileURL.path)
            }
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
        try writePlugin()
    }

    public func disconnect() throws {
        guard let existingData = try? Data(contentsOf: configFileURL),
              var root = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] else {
            return
        }
        root.removeValue(forKey: Self.hookKey)
        let output = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try output.write(to: configFileURL, options: .atomic)
        // Only remove the folder Vela owns.
        if FileManager.default.fileExists(atPath: pluginDir.path) {
            try FileManager.default.removeItem(at: pluginDir)
        }
    }
}

/// Non-destructive, idempotent integration for OpenAI Codex CLI (`~/.codex/config.toml` `notify` hook).
public struct CodexIntegration: AgentIntegration {
    public let id = "codex"
    public let displayName = "Codex"
    public let accentHex = "#58D68D"
    public let configFileURL: URL
    private let codexDirURL: URL
    private let helperScriptURL: URL

    private static let marker = "vela-codex-notify"

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.codexDirURL = homeDirectory.appendingPathComponent(".codex", isDirectory: true)
        self.configFileURL = codexDirURL.appendingPathComponent("config.toml")
        self.helperScriptURL = codexDirURL.appendingPathComponent("vela-codex-notify.sh")
    }

    public func isInstalled() -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: codexDirURL.path) { return true }
        let binaryPaths = [
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex").path
        ]
        return binaryPaths.contains { fm.fileExists(atPath: $0) }
    }

    public func isConnected() -> Bool {
        guard let text = try? String(contentsOf: configFileURL, encoding: .utf8),
              let script = try? String(contentsOf: helperScriptURL, encoding: .utf8) else {
            return false
        }
        return text.contains(Self.marker) && script.contains("VELA_HANDOFF")
    }

    public func connect() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: codexDirURL, withIntermediateDirectories: true)

        var existing = ""
        if fm.fileExists(atPath: configFileURL.path) {
            guard let text = try? String(contentsOf: configFileURL, encoding: .utf8) else {
                throw IntegrationError.unreadableConfig(configFileURL.path)
            }
            existing = text
        }
        // Codex has one `notify` command, and TOML forbids a second key: Codex would refuse the whole file.
        if !existing.contains(Self.marker), Self.hasTopLevelNotify(existing) {
            throw IntegrationError.slotTaken(configFileURL.path)
        }

        // Codex invokes `notify` passing the JSON payload as $1
        let script = """
        #!/usr/bin/env bash
        # \(Self.marker)
        [ -n "${VELA_HANDOFF:-}" ] && exit 0
        PAYLOAD="${1:-}"
        if [ -n "$PAYLOAD" ]; then
          printf '%s' "$PAYLOAD" | curl -s --max-time 1 -X POST http://127.0.0.1:7878/event \
            -H 'Content-Type: application/json' \
            -H 'X-Vela-Adapter: codex' \
            --data-binary @- >/dev/null 2>&1 || true
        fi
        """
        try script.write(to: helperScriptURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperScriptURL.path)

        if !existing.contains(Self.marker) {
            let notifyLine = "notify = [\"bash\", \"\(helperScriptURL.path)\"] # \(Self.marker)\n"
            if !existing.isEmpty && !existing.hasSuffix("\n") {
                existing.append("\n")
            }
            // Prepend top-level notify key so it never falls inside a TOML [section]
            existing = notifyLine + existing
            try existing.write(to: configFileURL, atomically: true, encoding: .utf8)
        }
    }

    private static func hasTopLevelNotify(_ toml: String) -> Bool {
        toml.components(separatedBy: "\n")
            .prefix { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("[") }
            .contains { $0.range(of: #"^\s*("notify"|'notify'|notify)\s*="#, options: .regularExpression) != nil }
    }

    public func disconnect() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: helperScriptURL.path) {
            try? fm.removeItem(at: helperScriptURL)
        }
        guard let existing = try? String(contentsOf: configFileURL, encoding: .utf8) else { return }
        let filtered = existing
            .components(separatedBy: "\n")
            .filter { !$0.contains(Self.marker) }
            .joined(separator: "\n")
        try filtered.write(to: configFileURL, atomically: true, encoding: .utf8)
    }
}

/// Manages auto-detection and zero-config hook installation across all supported tools.
public actor IntegrationManager {
    private let integrations: [any AgentIntegration]
    private let defaults: UserDefaults
    private static let disconnectedKey = "vela.disconnectedIntegrations"

    public init(integrations: [any AgentIntegration]? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.integrations = integrations ?? [
            AntigravityIntegration(),
            ClaudeCodeIntegration(),
            CodexIntegration()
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

    private var userDisconnected: Set<String> {
        Set(defaults.stringArray(forKey: Self.disconnectedKey) ?? [])
    }

    /// Automatically connects every installed tool that isn't connected yet, and upgrades connected
    /// ones whose installed hooks are outdated (idempotent, non-destructive). Tools the user explicitly
    /// disconnected are left alone.
    @discardableResult
    public func autoConnectInstalled() -> [IntegrationStatus] {
        let optedOut = userDisconnected
        for item in integrations where item.isInstalled() && !optedOut.contains(item.id) {
            if !item.isConnected() || item.needsUpgrade() {
                try? item.connect()
            }
        }
        return statuses()
    }

    public func setConnected(_ connect: Bool, for id: String) throws -> [IntegrationStatus] {
        guard let item = integrations.first(where: { $0.id == id }) else {
            return statuses()
        }
        var optedOut = userDisconnected
        if connect {
            try item.connect()
            optedOut.remove(id)
        } else {
            try item.disconnect()
            optedOut.insert(id)
        }
        defaults.set(Array(optedOut).sorted(), forKey: Self.disconnectedKey)
        return statuses()
    }
}
