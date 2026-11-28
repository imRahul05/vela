import Foundation

/// Thread-safe registry that manages built-in adapters, user-defined JSON adapters,
/// and zero-config runtime auto-registration for any future tool.
public actor AdapterRegistry {
    private var adapters: [String: any AgentAdapter] = [:]
    private let userAdaptersDirectory: URL

    public init(userAdaptersDirectory: URL? = nil) {
        if let dir = userAdaptersDirectory {
            self.userAdaptersDirectory = dir
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.userAdaptersDirectory = appSupport.appendingPathComponent("Vela/adapters", isDirectory: true)
        }

        for adapter in BuiltInAdapters.all() {
            adapters[adapter.descriptor.id] = adapter
        }
        for adapter in Self.readUserAdapters(from: self.userAdaptersDirectory) {
            adapters[adapter.descriptor.id] = adapter
        }
    }

    public func allDescriptors() -> [AdapterDescriptor] {
        adapters.values
            .map(\.descriptor)
            .sorted { lhs, rhs in
                if lhs.isBuiltIn != rhs.isBuiltIn { return lhs.isBuiltIn }
                return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            }
    }

    public func descriptor(for id: String) -> AdapterDescriptor? {
        adapters[id.lowercased()]?.descriptor
    }

    public func register(_ adapter: any AgentAdapter) {
        adapters[adapter.descriptor.id] = adapter
    }

    public func reloadUserAdapters() {
        for adapter in Self.readUserAdapters(from: self.userAdaptersDirectory) {
            adapters[adapter.descriptor.id] = adapter
        }
    }

    public var adaptersFolderURL: URL {
        userAdaptersDirectory
    }

    /// Normalizes an incoming HTTP payload using the matching adapter (header -> JSON `adapter`/`source` -> fallback),
    /// auto-registering any unknown adapter ID seamlessly.
    public func normalizeEvent(rawData: Data, headerAdapterId: String? = nil) throws -> AgentEvent {
        let resolvedId = resolveAdapterId(rawData: rawData, headerAdapterId: headerAdapterId)
        let adapter = adapterOrAutoRegister(id: resolvedId)
        return try adapter.normalize(rawData: rawData)
    }

    private func resolveAdapterId(rawData: Data, headerAdapterId: String?) -> String {
        if let header = headerAdapterId?.trimmingCharacters(in: .whitespacesAndNewlines), !header.isEmpty {
            return header.lowercased()
        }
        if let payload = try? JSONDecoder().decode(GenericEventPayload.self, from: rawData) {
            if let adapter = payload.adapter?.trimmingCharacters(in: .whitespacesAndNewlines), !adapter.isEmpty {
                return adapter.lowercased()
            }
            if let source = payload.source?.trimmingCharacters(in: .whitespacesAndNewlines), !source.isEmpty {
                return source.lowercased()
            }
        }
        // Detect raw Claude Code, Antigravity, or Codex CLI hook payloads even without X-Vela-Adapter header
        if let json = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any] {
            if json["hook_event_name"] != nil {
                return "claude-code"
            }
            if json["hookEventName"] != nil || json["conversationId"] != nil {
                return "antigravity"
            }
            if json["thread-id"] != nil || json["last-assistant-message"] != nil {
                return "codex"
            }
        }
        return "terminal"
    }

    private func adapterOrAutoRegister(id: String) -> any AgentAdapter {
        let key = id.lowercased()
        if let existing = adapters[key] {
            return existing
        }
        let prettyName = key
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .capitalized
        let palette = ["#60A5FA", "#34D399", "#F472B6", "#FBBF24", "#A78BFA", "#38BDF8"]
        let colorIndex = abs(key.hashValue) % palette.count
        let descriptor = AdapterDescriptor(
            id: key,
            displayName: prettyName,
            sfSymbol: "bolt.horizontal.circle.fill",
            accentHex: palette[colorIndex],
            appBundleIds: [],
            setupSnippet: "vela-notify --adapter \(key) --status done --title \"\(prettyName) finished\"",
            isBuiltIn: false
        )
        let dynamicAdapter = StandardJSONAdapter(descriptor: descriptor)
        adapters[key] = dynamicAdapter
        return dynamicAdapter
    }

    private static func readUserAdapters(from directory: URL) -> [any AgentAdapter] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path),
              let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        let decoder = JSONDecoder()
        var loaded: [any AgentAdapter] = []
        for file in files where file.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: file),
                  let descriptor = try? decoder.decode(AdapterDescriptor.self, from: data) else {
                continue
            }
            loaded.append(StandardJSONAdapter(descriptor: descriptor))
        }
        return loaded
    }
}
