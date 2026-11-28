import Darwin
import Foundation

public struct DiskSpaceSummary: Sendable, Equatable {
    public let totalBytes: Int64
    public let availableBytes: Int64
    public let usedBytes: Int64

    public init(totalBytes: Int64, availableBytes: Int64) {
        self.totalBytes = max(1, totalBytes)
        self.availableBytes = max(0, availableBytes)
        self.usedBytes = max(0, totalBytes - availableBytes)
    }

    public var usedFraction: Double {
        min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }
}

public struct VelaFootprint: Sendable, Equatable {
    public let appBundleBytes: Int64
    public let dataDirectoryBytes: Int64
    public let memoryBytes: UInt64

    public init(appBundleBytes: Int64, dataDirectoryBytes: Int64, memoryBytes: UInt64) {
        self.appBundleBytes = appBundleBytes
        self.dataDirectoryBytes = dataDirectoryBytes
        self.memoryBytes = memoryBytes
    }

    public var totalDiskBytes: Int64 {
        appBundleBytes + dataDirectoryBytes
    }
}

public struct CleanerEntry: Identifiable, Sendable, Equatable, Hashable {
    public let id: URL
    public let name: String
    public let url: URL
    public let bytes: Int64
    public let modifiedDate: Date?
    public let isDirectory: Bool

    public init(name: String, url: URL, bytes: Int64, modifiedDate: Date?, isDirectory: Bool) {
        self.id = url
        self.name = name
        self.url = url
        self.bytes = bytes
        self.modifiedDate = modifiedDate
        self.isDirectory = isDirectory
    }
}

public struct CleanerScanItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let rule: CleanerRule
    public let resolvedURL: URL
    public let totalBytes: Int64
    public let entries: [CleanerEntry]

    public var itemCount: Int { entries.count }
    public var targetURLs: [URL] { entries.map(\.url) }

    public init(
        rule: CleanerRule,
        resolvedURL: URL,
        totalBytes: Int64,
        entries: [CleanerEntry]
    ) {
        self.id = rule.id
        self.rule = rule
        self.resolvedURL = resolvedURL
        self.totalBytes = totalBytes
        self.entries = entries
    }
}

public struct CleanReport: Sendable, Equatable {
    public let reclaimedBytes: Int64
    public let movedItemCount: Int
    public let skippedItemCount: Int

    public init(reclaimedBytes: Int64, movedItemCount: Int, skippedItemCount: Int) {
        self.reclaimedBytes = reclaimedBytes
        self.movedItemCount = movedItemCount
        self.skippedItemCount = skippedItemCount
    }
}

public enum SpaceNodeKind: String, Sendable, Equatable {
    case safeCache = "Safe Cache"
    case reviewInstaller = "Review"
    case videos = "Videos"
    case images = "Images"
    case personalFolder = "Folder"
}

/// Represents a proportional block in the Finviz-style Storage Heatmap (Treemap).
public struct StorageSpaceNode: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let url: URL
    public let bytes: Int64
    public let itemCount: Int
    public let kind: SpaceNodeKind
    public let linkedCategoryId: String?

    public init(
        id: String,
        name: String,
        url: URL,
        bytes: Int64,
        itemCount: Int,
        kind: SpaceNodeKind,
        linkedCategoryId: String? = nil
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.bytes = bytes
        self.itemCount = itemCount
        self.kind = kind
        self.linkedCategoryId = linkedCategoryId
    }
}

/// Safe, read-first macOS & developer cleaner + disk analyzer + Vela self-footprint inspector.
/// Moves items to Trash (100% recoverable) instead of hard-deleting.
public struct CleanerService: Sendable {
    private let homeDirectory: URL

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeDirectory = homeDirectory
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    /// Reads overall Mac startup volume capacity & free space.
    public func measureDiskSpace() -> DiskSpaceSummary? {
        let rootURL = URL(fileURLWithPath: "/")
        guard let values = try? rootURL.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]),
        let total = values.volumeTotalCapacity else {
            return nil
        }
        let available = values.volumeAvailableCapacityForImportantUsage
            ?? values.volumeAvailableCapacity.map(Int64.init)
            ?? 0
        return DiskSpaceSummary(totalBytes: Int64(total), availableBytes: available)
    }

    /// Measures Vela's own app bundle size, Application Support size, and resident RAM usage.
    public func measureVelaFootprint(
        appBundleURL: URL = Bundle.main.bundleURL,
        dataDirectoryURL: URL? = nil
    ) -> VelaFootprint {
        let appBytes = Self.directorySize(at: appBundleURL)
        let dataDir = dataDirectoryURL ?? homeDirectory.appendingPathComponent("Library/Application Support/Vela")
        let dataBytes = Self.directorySize(at: dataDir)
        let ram = Self.currentResidentMemoryBytes()
        return VelaFootprint(appBundleBytes: appBytes, dataDirectoryBytes: dataBytes, memoryBytes: ram)
    }

    /// Scans rules off-main-thread and returns non-empty categories with granular individual entries sorted largest-first.
    public func scan(rules: [CleanerRule]) async -> [CleanerScanItem] {
        let home = homeDirectory
        return await Task.detached(priority: .utility) {
            var results: [CleanerScanItem] = []
            for rule in rules {
                guard let resolved = Self.resolveSafePath(rule.path, home: home) else { continue }
                let (bytes, entries) = Self.inspectTarget(at: resolved, extensions: rule.fileExtensions)
                if bytes > 0, !entries.isEmpty {
                    results.append(CleanerScanItem(
                        rule: rule,
                        resolvedURL: resolved,
                        totalBytes: bytes,
                        entries: entries
                    ))
                }
            }
            return results.sorted { $0.totalBytes > $1.totalBytes }
        }.value
    }

    /// Moves specific URLs safely to macOS Trash (100% recoverable).
    public func clean(urls: [URL]) async -> CleanReport {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var reclaimed: Int64 = 0
            var moved = 0
            var skipped = 0

            for url in urls {
                let size = Self.entrySize(at: url)
                do {
                    try fm.trashItem(at: url, resultingItemURL: nil)
                    reclaimed += size
                    moved += 1
                } catch {
                    skipped += 1
                }
            }
            return CleanReport(reclaimedBytes: reclaimed, movedItemCount: moved, skippedItemCount: skipped)
        }.value
    }

    public func clean(items: [CleanerScanItem]) async -> CleanReport {
        await clean(urls: items.flatMap(\.targetURLs))
    }

    /// Analyzes ALL top-level user folders (Desktop, Documents, Downloads, Movies, Pictures, Music,
    /// custom folders inside `~`, plus any user-added folders) and combines them with safe cleaner
    /// categories into proportional blocks for the Storage Heatmap + Inspector.
    public func analyzeSpaceMap(
        cleanerItems: [CleanerScanItem],
        extraFolders: [URL] = []
    ) async -> (nodes: [StorageSpaceNode], personalCategories: [CleanerScanItem]) {
        let home = homeDirectory
        return await Task.detached(priority: .utility) {
            let fm = FileManager.default
            var nodes: [StorageSpaceNode] = []
            var personalCategories: [CleanerScanItem] = []

            // 1. Add safe-to-clean / review cleaner categories (green / amber blocks)
            for item in cleanerItems {
                let kind: SpaceNodeKind = item.rule.riskLevel == "safe" ? .safeCache : .reviewInstaller
                nodes.append(StorageSpaceNode(
                    id: "cat:\(item.id)",
                    name: item.rule.name,
                    url: item.resolvedURL,
                    bytes: item.totalBytes,
                    itemCount: item.itemCount,
                    kind: kind,
                    linkedCategoryId: item.id
                ))
            }

            // 2. Discover user's visible top-level folders in ~ (Desktop, Movies, Pictures, Documents, Downloads, custom folders)
            let skipNames: Set<String> = ["Library", "Applications", "Public"]
            var folderURLs: [URL] = []
            if let topLevel = try? fm.contentsOfDirectory(
                at: home,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) {
                for url in topLevel {
                    let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    if vals?.isDirectory == true && vals?.isSymbolicLink != true && !skipNames.contains(url.lastPathComponent) {
                        folderURLs.append(url)
                    }
                }
            }

            // Append any extra user-chosen folders (deduplicated)
            var seenPaths = Set(folderURLs.map { $0.standardizedFileURL.path })
            for extra in extraFolders {
                let std = extra.standardizedFileURL
                if !seenPaths.contains(std.path) && fm.fileExists(atPath: std.path) {
                    seenPaths.insert(std.path)
                    folderURLs.append(std)
                }
            }

            let videoExts: Set<String> = ["mp4", "mov", "mkv", "avi", "m4v", "webm", "flv"]
            let imageExts: Set<String> = ["jpg", "jpeg", "png", "heic", "webp", "gif", "raw", "cr2", "tiff", "psd"]

            for folder in folderURLs {
                let (bytes, entries) = Self.inspectTarget(at: folder, extensions: nil)
                guard bytes > 0, !entries.isEmpty else { continue }

                // Detect dominant media type inside this folder
                let lowerName = folder.lastPathComponent.lowercased()
                let hasMostlyVideos = lowerName.contains("movie") || lowerName.contains("video")
                    || entries.prefix(5).contains { videoExts.contains($0.url.pathExtension.lowercased()) }
                let hasMostlyImages = lowerName.contains("picture") || lowerName.contains("photo")
                    || entries.prefix(5).contains { imageExts.contains($0.url.pathExtension.lowercased()) }

                let kind: SpaceNodeKind = hasMostlyVideos ? .videos : (hasMostlyImages ? .images : .personalFolder)
                let catId = "personal:\(folder.lastPathComponent.lowercased())"

                let rule = CleanerRule(
                    id: catId,
                    name: folder.lastPathComponent,
                    category: "Personal Folder",
                    path: folder.path,
                    safetyNote: "Personal folder — review carefully before removing anything.",
                    impactExplanation: "Personal files in \(folder.lastPathComponent) (videos, images, documents, or projects). Vela never selects these automatically—inspect individual items and only move files you truly no longer need to Trash.",
                    riskLevel: "review",
                    defaultSelected: false
                )

                personalCategories.append(CleanerScanItem(
                    rule: rule,
                    resolvedURL: folder,
                    totalBytes: bytes,
                    entries: entries
                ))

                nodes.append(StorageSpaceNode(
                    id: "node:\(catId)",
                    name: folder.lastPathComponent,
                    url: folder,
                    bytes: bytes,
                    itemCount: entries.count,
                    kind: kind,
                    linkedCategoryId: catId
                ))
            }

            nodes.sort { $0.bytes > $1.bytes }
            personalCategories.sort { $0.totalBytes > $1.totalBytes }
            return (nodes, personalCategories)
        }.value
    }

    // MARK: - Safe Path & Size Helpers

    private static func resolveSafePath(_ rawPath: String, home: URL) -> URL? {
        let expanded: URL
        if rawPath.hasPrefix("~/") {
            let relative = String(rawPath.dropFirst(2))
            expanded = home.appendingPathComponent(relative).standardizedFileURL
        } else {
            expanded = URL(fileURLWithPath: rawPath).standardizedFileURL
        }
        let homePath = home.standardizedFileURL.path
        guard expanded.path.hasPrefix(homePath + "/"),
              FileManager.default.fileExists(atPath: expanded.path) else {
            return nil
        }
        return expanded
    }

    private static func inspectTarget(at directory: URL, extensions: [String]?) -> (Int64, [CleanerEntry]) {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [
                .isRegularFileKey,
                .isDirectoryKey,
                .isSymbolicLinkKey,
                .contentModificationDateKey,
                .totalFileAllocatedSizeKey,
                .fileSizeKey
            ],
            options: [.skipsHiddenFiles]
        ) else {
            return (0, [])
        }

        let normalizedExts: Set<String>? = extensions.map {
            Set($0.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
        }
        var total: Int64 = 0
        var entries: [CleanerEntry] = []

        for child in children {
            if let exts = normalizedExts {
                guard exts.contains(child.pathExtension.lowercased()) else { continue }
            }
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            let size = entrySize(at: child)
            if size > 0 {
                total += size
                entries.append(CleanerEntry(
                    name: child.lastPathComponent,
                    url: child,
                    bytes: size,
                    modifiedDate: values?.contentModificationDate,
                    isDirectory: values?.isDirectory == true
                ))
            }
        }
        entries.sort { $0.bytes > $1.bytes }
        return (total, entries)
    }

    private static func entrySize(at url: URL) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey]) else {
            return 0
        }
        if values.isSymbolicLink == true { return 0 }
        if values.isDirectory == true {
            return directorySize(at: url)
        }
        return Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
    }

    public static func directorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return 0 }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey],
            options: [.skipsPackageDescendants]
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                  values.isSymbolicLink != true,
                  values.isRegularFile == true else {
                continue
            }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    private static func currentResidentMemoryBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let result: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.resident_size : 0
    }
}
