import Foundation

/// Manages optional Vela plugins stored in `~/Library/Application Support/Vela/plugins/`.
public actor PluginManager {
    private let pluginsDirectory: URL
    private var manifests: [String: VelaPluginManifest] = [:]

    public init(pluginsDirectory: URL? = nil) {
        if let dir = pluginsDirectory {
            self.pluginsDirectory = dir
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.pluginsDirectory = appSupport.appendingPathComponent("Vela/plugins", isDirectory: true)
        }
        self.manifests = Self.loadFromDisk(directory: self.pluginsDirectory)
    }

    public var directoryURL: URL { pluginsDirectory }

    public func installedPlugins() -> [VelaPluginManifest] {
        manifests.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func isInstalled(id: String) -> Bool {
        manifests[id] != nil
    }

    /// Installs or updates a plugin manifest locally on disk.
    @discardableResult
    public func install(_ manifest: VelaPluginManifest) throws -> [VelaPluginManifest] {
        try FileManager.default.createDirectory(at: pluginsDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(manifest)
        let fileURL = pluginsDirectory.appendingPathComponent("\(manifest.id).json")
        try data.write(to: fileURL, options: .atomic)
        manifests[manifest.id] = manifest
        return installedPlugins()
    }

    /// Cleanly removes a plugin from disk.
    @discardableResult
    public func uninstall(id: String) throws -> [VelaPluginManifest] {
        let fileURL = pluginsDirectory.appendingPathComponent("\(id).json")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        manifests.removeValue(forKey: id)
        return installedPlugins()
    }

    private static func loadFromDisk(directory: URL) -> [String: VelaPluginManifest] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path),
              let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return [:]
        }
        let decoder = JSONDecoder()
        var loaded: [String: VelaPluginManifest] = [:]
        for file in files where file.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: file),
                  let manifest = try? decoder.decode(VelaPluginManifest.self, from: data) else {
                continue
            }
            loaded[manifest.id] = manifest
        }
        return loaded
    }
}
