import Foundation

/// Universal adapter for any JSON descriptor (used by Antigravity, Codex, Cursor, Terminal, user JSON adapters, and auto-registered adapters).
public struct StandardJSONAdapter: AgentAdapter {
    public let descriptor: AdapterDescriptor

    public init(descriptor: AdapterDescriptor) {
        self.descriptor = descriptor
    }

    public func normalize(rawData: Data) throws -> AgentEvent {
        let payload = try JSONDecoder().decode(GenericEventPayload.self, from: rawData)
        let status = parseStatus(payload.status)
        let title = payload.title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? defaultTitle(for: status)
        let message = payload.message?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? payload.rawOutput?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? "\(descriptor.displayName) reported \(status.displayLabel.lowercased())."

        var bundleIds = descriptor.appBundleIds
        if let override = payload.appBundleId, !override.isEmpty, !bundleIds.contains(override) {
            bundleIds.insert(override, at: 0)
        }

        let url = firstURL(in: payload.url, fallbackText: payload.message ?? payload.rawOutput)
        let workspace = normalizeWorkspacePath(payload.workspacePath ?? payload.cwd)

        return AgentEvent(
            sessionId: payload.sessionId ?? descriptor.id,
            adapterId: descriptor.id,
            sourceName: descriptor.displayName,
            status: status,
            title: title,
            message: message,
            rawOutput: payload.rawOutput,
            appBundleIds: bundleIds,
            actionURL: url,
            priority: parsePriority(payload.priority, status: status),
            workspacePath: workspace,
            ciSummary: payload.ciSummary
        )
    }

    private func defaultTitle(for status: AgentStatus) -> String {
        switch status {
        case .working: return "\(descriptor.displayName) is working"
        case .needsAttention: return "\(descriptor.displayName) needs your input"
        case .done: return "\(descriptor.displayName) finished"
        case .error: return "\(descriptor.displayName) hit an error"
        case .idle: return "\(descriptor.displayName) is idle"
        }
    }
}

/// Native Claude Code hook adapter that accepts both standard Vela JSON and raw Claude Code hook payloads
/// (`hook_event_name`, `message`, `cwd`, `tool_name`, `last_assistant_message`).
public struct ClaudeCodeAdapter: AgentAdapter {
    public let descriptor: AdapterDescriptor

    public init() {
        self.descriptor = AdapterDescriptor(
            id: "claude-code",
            displayName: "Claude Code",
            sfSymbol: "asterisk",
            accentHex: "#E07B54",
            appBundleIds: [
                "com.mitchellh.ghostty",
                "com.googlecode.iterm2",
                "com.apple.Terminal",
                "dev.warp.Warp-Stable",
                "com.microsoft.VSCode",
                "com.todesktop.230313mzl4w4u92"
            ],
            setupSnippet: """
            Add to ~/.claude/settings.json under "hooks":
            "Stop": [{"matcher":"","hooks":[{"type":"command","command":"curl -s -X POST http://127.0.0.1:7878/event -H 'Content-Type: application/json' -H 'X-Vela-Adapter: claude-code' --data-binary @- >/dev/null 2>&1 || true"}]}]
            """,
            isBuiltIn: true
        )
    }

    private struct ClaudeHookPayload: Decodable {
        let session_id: String?
        let hook_event_name: String?
        let notification_type: String?
        let message: String?
        let title: String?
        let cwd: String?
        let tool_name: String?
        let last_assistant_message: String?
        let status: String?
        let url: String?
        /// Present only when the hook fired inside a subagent (Task tool).
        let agent_id: String?
        let agent_type: String?
    }

    /// Explicit Claude `Notification` mapping. `nil` means informational (never an alert, never a status change).
    static func notificationStatus(type: String?, message: String?) -> AgentStatus? {
        switch type?.lowercased() {
        case "permission_prompt", "idle_prompt", "elicitation_dialog":
            return .needsAttention
        case .some:
            return nil // auth_success and any unknown type
        case .none:
            // Older Claude builds send no type; fall back to the message text.
            let text = message?.lowercased() ?? ""
            if text.contains("permission") || text.contains("waiting for your input") { return .needsAttention }
            return nil
        }
    }

    public func normalize(rawData: Data) throws -> AgentEvent {
        let hook = try JSONDecoder().decode(ClaudeHookPayload.self, from: rawData)
        let projectName = hook.cwd.map { URL(fileURLWithPath: $0).lastPathComponent }

        let status: AgentStatus
        var heartbeat: ClaudeHeartbeatKind?
        if let explicitStatus = hook.status {
            status = parseStatus(explicitStatus)
        } else {
            switch hook.hook_event_name?.lowercased() {
            case "permissionrequest":
                status = .needsAttention
            case "notification":
                if let mapped = Self.notificationStatus(type: hook.notification_type, message: hook.message) {
                    status = mapped
                } else {
                    status = .working
                    heartbeat = .informational
                }
            case "pretooluse":
                status = .working
                heartbeat = .preToolUse
            case "userpromptsubmit":
                status = .working
            case "subagentstop":
                // A subagent finishing is never the parent finishing.
                status = .working
                heartbeat = .subagentStop
            case "sessionend":
                status = .idle
                heartbeat = .sessionEnd
            case "stop":
                status = .done
            default:
                status = .done
            }
        }
        let agentType = hook.agent_type?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty

        let defaultHeadline: String
        switch status {
        case .needsAttention:
            if let tool = hook.tool_name {
                defaultHeadline = "Approve \(tool)?"
            } else {
                defaultHeadline = projectName.map { "Input needed in \($0)" } ?? "Claude Code needs input"
            }
        case .working:
            defaultHeadline = projectName.map { "Working in \($0)" } ?? "Claude Code working"
        case .error:
            defaultHeadline = projectName.map { "Error in \($0)" } ?? "Claude Code error"
        case .done:
            defaultHeadline = projectName.map { "Done in \($0)" } ?? "Claude Code finished"
        case .idle:
            defaultHeadline = "Claude Code idle"
        }

        let rawObj = (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any]
        let commandPreview = Self.extractCommandPreview(from: rawObj)
        let tokenUsage = Self.extractTokenUsage(from: rawObj)

        var title = hook.title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? defaultHeadline
        if status == .needsAttention, hook.hook_event_name?.lowercased() == "permissionrequest", let agentType {
            title += " · subagent: \(agentType)"
        }
        let rawBody = hook.message?.nonEmpty ?? commandPreview?.nonEmpty ?? hook.last_assistant_message?.nonEmpty
        let message = rawBody ?? (projectName.map { "Finished task in \($0)." } ?? "Task completed.")
        let url = firstURL(in: hook.url, fallbackText: rawBody)

        return AgentEvent(
            sessionId: hook.session_id.map { "claude:\($0)" } ?? descriptor.id,
            adapterId: descriptor.id,
            sourceName: descriptor.displayName,
            status: status,
            title: title,
            message: message,
            rawOutput: heartbeat?.marker ?? hook.last_assistant_message,
            commandPreview: commandPreview,
            appBundleIds: descriptor.appBundleIds,
            actionURL: url,
            priority: heartbeat != nil ? .low : parsePriority(nil, status: status),
            tokenUsage: tokenUsage,
            suppressAlert: heartbeat != nil,
            workspacePath: normalizeWorkspacePath(hook.cwd)
        )
    }

    private static func extractCommandPreview(from json: [String: Any]?) -> String? {
        guard let json else { return nil }
        if let input = json["tool_input"] as? [String: Any] {
            if let cmd = input["command"] as? String, !cmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return cmd.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let filePath = input["file_path"] as? String, !filePath.isEmpty {
                return filePath
            }
            if let pattern = input["pattern"] as? String, !pattern.isEmpty {
                return pattern
            }
            if let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]),
               let text = String(data: data, encoding: .utf8), text.count > 2 {
                return String(text.prefix(240))
            }
        }
        if let cmd = json["command"] as? String, !cmd.isEmpty {
            return cmd
        }
        return nil
    }

    private static func extractTokenUsage(from json: [String: Any]?) -> TokenUsage? {
        guard let json else { return nil }
        let usage = json["usage"] as? [String: Any]
        let inputTok = (usage?["input_tokens"] as? Int) ?? (json["input_tokens"] as? Int)
        let outputTok = (usage?["output_tokens"] as? Int) ?? (json["output_tokens"] as? Int)
        let totalTok = (usage?["total_tokens"] as? Int) ?? (json["total_tokens"] as? Int)
        let cost = (json["total_cost_usd"] as? Double) ?? (json["cost_usd"] as? Double) ?? (usage?["cost_usd"] as? Double)
        guard inputTok != nil || outputTok != nil || totalTok != nil || cost != nil else { return nil }
        return TokenUsage(inputTokens: inputTok, outputTokens: outputTok, totalTokens: totalTok, costUSD: cost)
    }
}

/// Native Antigravity hook adapter supporting Antigravity App, Antigravity CLI, and Antigravity IDE
/// via `~/.gemini/config/hooks.json` (`PreInvocation`, `Stop`, `SessionStart`) as well as standard Vela JSON.
public struct AntigravityAdapter: AgentAdapter {
    public let descriptor: AdapterDescriptor

    public init() {
        self.descriptor = AdapterDescriptor(
            id: "antigravity",
            displayName: "Antigravity",
            sfSymbol: "sparkles",
            accentHex: "#6EA8FF",
            appBundleIds: [
                "com.google.antigravity",
                "com.google.Antigravity",
                "dev.antigravity.app"
            ],
            setupSnippet: "Installed globally at ~/.gemini/config/hooks.json",
            isBuiltIn: true
        )
    }

    private struct AntigravityHookPayload: Decodable {
        let conversationId: String?
        let parentConversationId: String?
        let rootConversationId: String?
        let agentName: String?
        let callerContext: String?
        let workspacePaths: [String]?
        let transcriptPath: String?
        let lastUserInput: String?
        let hookEventName: String?
        let cwd: String?
        let terminationReason: String?
        let error: String?
        let fullyIdle: Bool?
        let continuationActive: Bool?
        // Standard Vela fallback fields
        let status: String?
        let title: String?
        let message: String?
        let url: String?
    }

    public func normalize(rawData: Data) throws -> AgentEvent {
        let hook = try JSONDecoder().decode(AntigravityHookPayload.self, from: rawData)

        let productName: String = resolveProductName(hook)
        let workspaceName: String? = resolveWorkspaceName(hook)

        // Detect subagent trajectory so child completions never falsely announce that the parent chat finished
        let hasParent: Bool = hook.parentConversationId?.nonEmpty != nil
        let hasDistinctRoot: Bool = hook.rootConversationId?.nonEmpty != nil && hook.rootConversationId != hook.conversationId
        let isSubagentCaller: Bool = hook.callerContext?.lowercased().contains("subagent") == true
        let isSubagent: Bool = hasParent || hasDistinctRoot || isSubagentCaller

        let rootId: String? = hook.rootConversationId?.nonEmpty ?? hook.parentConversationId?.nonEmpty
        let parentSessionKey: String? = isSubagent ? rootId.map { "antigravity:\($0)" } : nil

        let reasonUpper: String = hook.terminationReason?.uppercased() ?? ""
        let isTransientPauseReason: Bool = ["EARLY_CONTINUE", "CHAINED", "HALTED_STEP"].contains(reasonUpper)
        let isLimitReason: Bool = ["MAX_INVOCATIONS", "MAX_FORCED_INVOCATIONS", "MAX_TOKEN_BUDGET_EXCEEDED"].contains(reasonUpper)

        let status: AgentStatus = resolveStatus(
            hook,
            reasonUpper: reasonUpper,
            isTransientPauseReason: isTransientPauseReason,
            isLimitReason: isLimitReason
        )

        let promptSnippet: String? = hook.lastUserInput?
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(72)
            .description

        let defaultHeadline: String = resolveHeadline(
            hook,
            status: status,
            productName: productName,
            workspaceName: workspaceName,
            isSubagent: isSubagent,
            isLimitReason: isLimitReason
        )

        let trimmedTitle: String? = hook.title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        let title: String = trimmedTitle ?? defaultHeadline
        let promptBody: String? = promptSnippet?.nonEmpty.map { "Task: \($0)" }
        let bodyText: String = hook.message?.nonEmpty
            ?? hook.error?.nonEmpty
            ?? promptBody
            ?? "\(productName) updated."

        let sessionKey: String = hook.conversationId.map { "antigravity:\($0)" } ?? descriptor.id
        let suppressAlert: Bool = isSubagent && status != .error
        let workspacePath: String? = normalizeWorkspacePath(hook.workspacePaths?.first ?? hook.cwd)
        let transcript: String? = normalizeWorkspacePath(hook.transcriptPath)

        return AgentEvent(
            sessionId: sessionKey,
            adapterId: descriptor.id,
            sourceName: productName,
            status: status,
            title: title,
            message: bodyText,
            rawOutput: nil,
            appBundleIds: descriptor.appBundleIds,
            actionURL: firstURL(in: hook.url, fallbackText: bodyText),
            priority: parsePriority(nil, status: status),
            parentSessionId: parentSessionKey,
            isSubagent: isSubagent,
            suppressAlert: suppressAlert,
            workspacePath: workspacePath,
            transcriptPath: transcript
        )
    }

    /// Identify exact Antigravity product from transcriptPath
    private func resolveProductName(_ hook: AntigravityHookPayload) -> String {
        guard let path = hook.transcriptPath?.lowercased() else { return descriptor.displayName }
        if path.contains("antigravity-cli") { return "Antigravity CLI" }
        if path.contains("antigravity-ide") { return "Antigravity IDE" }
        return "Antigravity"
    }

    private func resolveWorkspaceName(_ hook: AntigravityHookPayload) -> String? {
        guard let path: String = hook.workspacePaths?.first ?? hook.cwd else { return nil }
        let last: String = URL(fileURLWithPath: path).lastPathComponent
        return (last.isEmpty || last == "/") ? nil : last
    }

    private func resolveStatus(
        _ hook: AntigravityHookPayload,
        reasonUpper: String,
        isTransientPauseReason: Bool,
        isLimitReason: Bool
    ) -> AgentStatus {
        if let explicit = hook.status {
            return parseStatus(explicit)
        }
        switch hook.hookEventName {
        case "PreInvocation", "PreToolUse":
            return .working
        case "Stop":
            if let err = hook.error, !err.isEmpty {
                return .error
            } else if reasonUpper == "ERROR" || isLimitReason {
                return .error
            } else if reasonUpper == "USER_CANCELED" {
                return .idle
            } else if isTransientPauseReason || hook.fullyIdle == false || hook.continuationActive == true {
                // Parent paused while subagents or background tasks are still running
                return .working
            } else {
                return .done
            }
        default:
            return .done
        }
    }

    private func resolveHeadline(
        _ hook: AntigravityHookPayload,
        status: AgentStatus,
        productName: String,
        workspaceName: String?,
        isSubagent: Bool,
        isLimitReason: Bool
    ) -> String {
        switch status {
        case .working:
            if hook.fullyIdle == false || hook.continuationActive == true {
                return workspaceName.map { "Running background work in \($0)" } ?? "\(productName) waiting on tasks"
            }
            return workspaceName.map { "Working in \($0)" } ?? "\(productName) working"
        case .done:
            if isSubagent {
                return "\(hook.agentName?.nonEmpty ?? "Subagent") finished"
            }
            return workspaceName.map { "Finished in \($0)" } ?? "\(productName) finished"
        case .error:
            if isLimitReason {
                return workspaceName.map { "Hit step limit in \($0)" } ?? "\(productName) hit step limit"
            }
            return workspaceName.map { "Error in \($0)" } ?? "\(productName) hit an error"
        case .needsAttention:
            return "\(productName) needs input"
        case .idle:
            return "\(productName) canceled"
        }
    }
}

/// Native OpenAI Codex CLI adapter supporting both standard Vela JSON and Codex's `notify` hook JSON
/// (`type: "agent-turn-complete"`, `thread-id`, `last-assistant-message`, `cwd`).
public struct CodexAdapter: AgentAdapter {
    public let descriptor: AdapterDescriptor

    public init() {
        self.descriptor = AdapterDescriptor(
            id: "codex",
            displayName: "Codex",
            sfSymbol: "chevron.left.forwardslash.chevron.right",
            accentHex: "#58D68D",
            appBundleIds: [
                "com.openai.codex",
                "com.mitchellh.ghostty",
                "com.googlecode.iterm2",
                "com.apple.Terminal",
                "dev.warp.Warp-Stable"
            ],
            setupSnippet: "Auto-connected via ~/.codex/config.toml (notify)",
            isBuiltIn: true
        )
    }

    private struct CodexNotifyPayload: Decodable {
        let type: String?
        let threadId: String?
        let lastAssistantMessage: String?
        let cwd: String?
        let status: String?
        let title: String?
        let message: String?
        let url: String?

        enum CodingKeys: String, CodingKey {
            case type
            case threadId = "thread-id"
            case lastAssistantMessage = "last-assistant-message"
            case cwd, status, title, message, url
        }
    }

    public func normalize(rawData: Data) throws -> AgentEvent {
        let hook = try JSONDecoder().decode(CodexNotifyPayload.self, from: rawData)
        let projectName = hook.cwd.map { URL(fileURLWithPath: $0).lastPathComponent }
            .flatMap { $0.isEmpty || $0 == "/" ? nil : $0 }

        let status: AgentStatus
        if let explicit = hook.status {
            status = parseStatus(explicit)
        } else if hook.type?.lowercased().contains("approval") == true {
            status = .needsAttention
        } else {
            status = .done
        }

        let defaultHeadline: String
        switch status {
        case .working:
            defaultHeadline = projectName.map { "Codex working in \($0)" } ?? "Codex working"
        case .needsAttention:
            defaultHeadline = projectName.map { "Codex needs input in \($0)" } ?? "Codex needs approval"
        case .error:
            defaultHeadline = projectName.map { "Codex error in \($0)" } ?? "Codex error"
        default:
            defaultHeadline = projectName.map { "Codex finished in \($0)" } ?? "Codex finished"
        }

        let title = hook.title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? defaultHeadline
        let body = hook.message?.nonEmpty ?? hook.lastAssistantMessage?.nonEmpty ?? "Turn completed."
        let sessionKey = hook.threadId.map { "codex:\($0)" } ?? descriptor.id

        return AgentEvent(
            sessionId: sessionKey,
            adapterId: descriptor.id,
            sourceName: descriptor.displayName,
            status: status,
            title: title,
            message: body,
            rawOutput: hook.lastAssistantMessage,
            appBundleIds: descriptor.appBundleIds,
            actionURL: firstURL(in: hook.url, fallbackText: body),
            priority: parsePriority(nil, status: status),
            workspacePath: normalizeWorkspacePath(hook.cwd)
        )
    }
}

public enum BuiltInAdapters {
    public static func all() -> [any AgentAdapter] {
        [
            ClaudeCodeAdapter(),
            AntigravityAdapter(),
            CodexAdapter(),
            StandardJSONAdapter(descriptor: AdapterDescriptor(
                id: "opencode",
                displayName: "OpenCode",
                sfSymbol: "terminal.fill",
                accentHex: "#F59E0B",
                appBundleIds: [
                    "com.mitchellh.ghostty",
                    "com.googlecode.iterm2",
                    "com.apple.Terminal",
                    "dev.warp.Warp-Stable"
                ],
                setupSnippet: "vela-notify --adapter opencode --status done --title \"OpenCode finished\"",
                isBuiltIn: true
            )),
            StandardJSONAdapter(descriptor: AdapterDescriptor(
                id: "cursor",
                displayName: "Cursor",
                sfSymbol: "cursorarrow.rays",
                accentHex: "#B388FF",
                appBundleIds: ["com.todesktop.230313mzl4w4u92"],
                setupSnippet: "vela-notify --adapter cursor --status done --title \"Cursor agent done\"",
                isBuiltIn: true
            )),
            StandardJSONAdapter(descriptor: AdapterDescriptor(
                id: "terminal",
                displayName: "Terminal",
                sfSymbol: "terminal",
                accentHex: "#94A3B8",
                appBundleIds: [
                    "com.mitchellh.ghostty",
                    "com.googlecode.iterm2",
                    "com.apple.Terminal",
                    "dev.warp.Warp-Stable"
                ],
                setupSnippet: "npm run build && vela-notify --adapter terminal --status done --title \"Build succeeded\"",
                isBuiltIn: true
            ))
        ]
    }
}

private func normalizeWorkspacePath(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
        return nil
    }
    if trimmed.hasPrefix("file://"), let url = URL(string: trimmed), url.isFileURL {
        return url.path
    }
    return trimmed
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
