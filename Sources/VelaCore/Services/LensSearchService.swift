import AppKit
import Foundation
import ImageIO
import Vision

public enum LensScopeFilter: String, CaseIterable, Identifiable, Sendable, Equatable {
    case all = "All"
    case screenshots = "Screenshots"
    case videos = "Videos"
    case pdfs = "PDFs"
    case projects = "Projects"

    public var id: String { rawValue }

    public var sfSymbol: String {
        switch self {
        case .all: return "sparkles"
        case .screenshots: return "photo"
        case .videos: return "film"
        case .pdfs: return "doc.richtext"
        case .projects: return "folder.fill"
        }
    }
}

public enum LensFileKind: String, Codable, Sendable, Equatable {
    case image
    case video
    case pdf
    case document
    case project
    case code
    case other

    public var displayLabel: String {
        switch self {
        case .image: return "Screenshot"
        case .video: return "Video"
        case .pdf: return "PDF"
        case .document: return "Document"
        case .project: return "Project"
        case .code: return "Code"
        case .other: return "File"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .image: return "photo"
        case .video: return "film"
        case .pdf: return "doc.richtext"
        case .document: return "doc.text"
        case .project: return "folder.fill"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .other: return "doc"
        }
    }
}

public struct LensIndexedItem: Codable, Identifiable, Sendable, Equatable {
    public var id: String { path }
    public let path: String
    public let fileName: String
    public let kind: LensFileKind
    public let modifiedAt: Date
    public let category: String
    public let summary: String
    public let ocrText: String
    public let tags: [String]
    public let visualLabels: [String]

    public init(
        path: String,
        fileName: String,
        kind: LensFileKind,
        modifiedAt: Date,
        category: String,
        summary: String,
        ocrText: String,
        tags: [String],
        visualLabels: [String] = []
    ) {
        self.path = path
        self.fileName = fileName
        self.kind = kind
        self.modifiedAt = modifiedAt
        self.category = category
        self.summary = summary
        self.ocrText = ocrText
        self.tags = tags
        self.visualLabels = visualLabels
    }
}

public struct LensSearchResult: Identifiable, Sendable, Equatable {
    public var id: String { path }
    public let path: String
    public let fileName: String
    public let folderDisplay: String
    public let kind: LensFileKind
    public let category: String
    public let modifiedAt: Date
    public let summary: String
    public let snippet: String
    public let tags: [String]
    public let matchReason: String
    public let score: Double

    public var isVisualImage: Bool {
        kind == .image
    }

    public init(
        path: String,
        fileName: String,
        folderDisplay: String,
        kind: LensFileKind,
        category: String,
        modifiedAt: Date,
        summary: String,
        snippet: String,
        tags: [String],
        matchReason: String,
        score: Double
    ) {
        self.path = path
        self.fileName = fileName
        self.folderDisplay = folderDisplay
        self.kind = kind
        self.category = category
        self.modifiedAt = modifiedAt
        self.summary = summary
        self.snippet = snippet
        self.tags = tags
        self.matchReason = matchReason
        self.score = score
    }
}

public struct LensIndexProgress: Sendable, Equatable {
    public let indexedCount: Int
    public let isIndexing: Bool
    public let currentFileName: String?

    public init(indexedCount: Int, isIndexing: Bool, currentFileName: String? = nil) {
        self.indexedCount = indexedCount
        self.isIndexing = isIndexing
        self.currentFileName = currentFileName
    }
}

/// Memory-efficient downscaled thumbnail loader using `ImageIO` (`CGImageSourceCreateThumbnailAtIndex`).
/// Decodes only the exact pixel size needed (e.g. 80px for rows = ~20 KB instead of ~30 MB full Retina bitmaps).
@MainActor
public final class LensThumbnailCache {
    public static let shared = LensThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 48
        cache.totalCostLimit = 12 * 1024 * 1024 // 12 MB hard ceiling
    }

    public func clear() {
        cache.removeAllObjects()
    }

    public func thumbnail(forPath path: String, maxPixelSize: Int) -> NSImage? {
        let key = "\(path)#\(maxPixelSize)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let img = Self.decodeDownscaled(path: path, maxPixelSize: maxPixelSize) else {
            return nil
        }
        let cost = maxPixelSize * maxPixelSize * 4
        cache.setObject(img, forKey: key, cost: cost)
        return img
    }

    private nonisolated static func decodeDownscaled(path: String, maxPixelSize: Int) -> NSImage? {
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

/// Ultra-lightweight, 100% on-device natural-language search across screenshots, videos, PDFs, and projects.
/// - Screenshots & PDFs: incrementally OCR'd via lightweight `VNRecognizeTextRequest` (using downscaled ImageIO
///   buffers inside `autoreleasepool` for minimal RAM) + Apple `FoundationModels` semantic tagging.
/// - Videos (`.mkv`, `.mp4`, `.mov`, etc.) & Projects/Files: searched live via macOS `mdfind` using Apple
///   Intelligence query expansion — zero extra disk bloat, 0% CPU when idle.
public actor LensSearchService {
    public nonisolated static let defaultIndexURL: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Vela/lens-index.json")
    }()

    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "heic", "tiff"]
    private static let videoExtensions: Set<String> = ["mkv", "mp4", "mov", "avi", "webm", "m4v"]
    private static let docExtensions: Set<String> = ["pdf", "md", "txt", "rtf", "csv"]
    private static let codeExtensions: Set<String> = ["swift", "ts", "tsx", "js", "jsx", "py", "go", "rs", "json", "yaml", "yml", "html", "css"]
    private static let ignoredPathFragments: [String] = [
        "/node_modules/", "/.git/", "/.build/", "/DerivedData/", "/Library/Caches/",
        "/.Trash/", "/.next/", "/dist/", "/build/", "/__pycache__/", "/.venv/", "/Photos Library.photoslibrary/"
    ]

    private let indexURL: URL
    private var indexedByPath: [String: LensIndexedItem] = [:]
    private var isIndexingNow: Bool = false

    public init(indexURL: URL = defaultIndexURL) {
        self.indexURL = indexURL
        self.indexedByPath = Self.loadIndex(from: indexURL)
    }

    public func indexedCount() -> Int {
        indexedByPath.count
    }

    /// Discovers the user's screenshot & document folders automatically (respecting `com.apple.screencapture`).
    public nonisolated static func defaultWatchedDirectories() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var urls: [URL] = []

        if let customPath = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"),
           !customPath.isEmpty {
            let expanded = (customPath as NSString).expandingTildeInPath
            urls.append(URL(fileURLWithPath: expanded, isDirectory: true))
        }

        let candidates = [
            home.appendingPathComponent("Desktop", isDirectory: true),
            home.appendingPathComponent("Pictures/Screenshots", isDirectory: true),
            home.appendingPathComponent("Pictures", isDirectory: true),
            home.appendingPathComponent("Downloads", isDirectory: true),
            home.appendingPathComponent("Documents", isDirectory: true)
        ]
        for url in candidates where !urls.contains(url) {
            urls.append(url)
        }

        let fm = FileManager.default
        return urls.filter { fm.fileExists(atPath: $0.path) }
    }

    /// Incrementally OCR-indexes new or modified screenshots only (up to 240).
    /// PDFs, videos, projects, and documents are searched live via macOS Spotlight (`mdfind`) with zero indexing.
    /// Runs `VNRecognizeTextRequest` only (no LLM calls during indexing) inside `autoreleasepool` for minimal RAM.
    public func syncIndex(
        directories: [URL]? = nil,
        maxImages: Int = 240,
        onProgress: (@Sendable (LensIndexProgress) async -> Void)? = nil
    ) async {
        guard !isIndexingNow else { return }
        isIndexingNow = true
        defer { isIndexingNow = false }

        let folders = directories ?? Self.defaultWatchedDirectories()
        let discovered = Self.discoverCandidateImages(in: folders, maxImages: maxImages)

        let fm = FileManager.default
        var dirty = false
        for (path, item) in Array(indexedByPath) where item.kind != .image || !fm.fileExists(atPath: path) {
            indexedByPath.removeValue(forKey: path)
            dirty = true
        }

        let pending = discovered.filter { candidate in
            if let existing = indexedByPath[candidate.url.path],
               abs(existing.modifiedAt.timeIntervalSince(candidate.modifiedAt)) < 1.5 {
                return false
            }
            return true
        }

        await onProgress?(LensIndexProgress(indexedCount: indexedByPath.count, isIndexing: !pending.isEmpty, currentFileName: nil))

        for (idx, candidate) in pending.enumerated() {
            if Task.isCancelled { break }
            await onProgress?(LensIndexProgress(
                indexedCount: indexedByPath.count,
                isIndexing: true,
                currentFileName: candidate.url.lastPathComponent
            ))

            let item = await Self.analyzeImageFile(
                url: candidate.url,
                modifiedAt: candidate.modifiedAt
            )
            indexedByPath[item.path] = item
            dirty = true

            if (idx + 1) % 12 == 0 {
                Self.saveIndex(indexedByPath, to: indexURL)
            }
        }

        if dirty {
            Self.saveIndex(indexedByPath, to: indexURL)
        }

        await onProgress?(LensIndexProgress(indexedCount: indexedByPath.count, isIndexing: false, currentFileName: nil))
    }

    /// Hybrid natural-language search across indexed screenshots/PDFs + live `mdfind` for videos, projects, and files.
    public func search(
        query: String,
        scope: LensScopeFilter = .all,
        aiService: AppleIntelligenceService,
        now: Date = Date()
    ) async -> (parsed: AppleIntelligenceService.LensParsedQuery, results: [LensSearchResult]) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        // Empty query: show recent items matching the active scope pill
        if trimmed.isEmpty {
            if scope == .videos {
                let videos = await Self.runVideoMdfind(extensionFilter: nil, keywords: [], dateBounds: nil, limit: 24)
                let parsed = AppleIntelligenceService.LensParsedQuery(
                    keywords: [], exactPhrase: "", fileKinds: ["video"], dateFilter: "any", intentLabel: "Recent videos & movies"
                )
                return (parsed, videos)
            }
            if scope == .projects {
                let projects = await Self.runRecentProjectsMdfind(limit: 24)
                let parsed = AppleIntelligenceService.LensParsedQuery(
                    keywords: [], exactPhrase: "", fileKinds: ["project"], dateFilter: "any", intentLabel: "Recent projects"
                )
                return (parsed, projects)
            }

            if scope == .pdfs {
                let pdfs = await Self.runRecentPDFsMdfind(limit: 24)
                let parsed = AppleIntelligenceService.LensParsedQuery(
                    keywords: [], exactPhrase: "", fileKinds: ["pdf"], dateFilter: "any", intentLabel: "Recent PDFs"
                )
                return (parsed, pdfs)
            }

            let recents = indexedByPath.values
                .filter { item in
                    switch scope {
                    case .all, .screenshots: return item.kind == .image
                    case .pdfs, .videos, .projects: return false
                    }
                }
                .sorted { $0.modifiedAt > $1.modifiedAt }
                .prefix(20)
                .map { item in
                    LensSearchResult(
                        path: item.path,
                        fileName: item.fileName,
                        folderDisplay: Self.shortFolderDisplay(for: item.path),
                        kind: item.kind,
                        category: item.category,
                        modifiedAt: item.modifiedAt,
                        summary: item.summary,
                        snippet: Self.bestSnippet(in: item.ocrText, keywords: []),
                        tags: item.tags,
                        matchReason: item.category == "other" ? "Recent \(item.kind.displayLabel)" : "Recent · \(item.category.capitalized)",
                        score: 1.0
                    )
                }
            let emptyParsed = AppleIntelligenceService.LensParsedQuery(
                keywords: [],
                exactPhrase: "",
                fileKinds: ["any"],
                dateFilter: "any",
                intentLabel: scope == .all ? "Recent screenshots & files" : "Recent \(scope.rawValue.lowercased())"
            )
            return (emptyParsed, Array(recents))
        }

        // Fast-path: for direct extension queries like ".mkv" or ".mp4", skip LLM roundtrip for instant results
        let deterministic = AppleIntelligenceService.deterministicParseSearchQuery(trimmed)
        let parsed: AppleIntelligenceService.LensParsedQuery
        if deterministic.extensionFilter != nil && deterministic.keywords.isEmpty {
            parsed = deterministic
        } else {
            parsed = await aiService.parseNaturalSearchQuery(trimmed)
        }

        let dateBounds = Self.resolveDateRange(filter: parsed.dateFilter, now: now)
        var resultsByPath: [String: LensSearchResult] = [:]

        // 1. Score local Vision OCR indexed screenshots (PDFs/videos/projects are handled live by mdfind)
        if scope == .all || scope == .screenshots {
            for item in indexedByPath.values where item.kind == .image {
                guard FileManager.default.fileExists(atPath: item.path) else { continue }
                if let scored = Self.scoreIndexedItem(item, query: trimmed, parsed: parsed, dateBounds: dateBounds) {
                    resultsByPath[item.path] = scored
                }
            }
        }

        // 2. Video / Extension-specific mdfind (finds .mkv, .mp4, .mov movies & videos instantly)
        let wantsVideo = scope == .videos
            || parsed.fileKinds.contains("video")
            || (parsed.extensionFilter.map { Self.videoExtensions.contains($0) } ?? false)

        if wantsVideo {
            let videoMatches = await Self.runVideoMdfind(
                extensionFilter: parsed.extensionFilter,
                keywords: parsed.keywords,
                dateBounds: dateBounds,
                limit: 30
            )
            for match in videoMatches {
                resultsByPath[match.path] = match
            }
        }

        // 3. General Mac-wide mdfind for projects, PDFs, code & files (only when not restricted to screenshots/videos)
        if scope != .screenshots && !wantsVideo {
            let mdMatches = await Self.runGeneralMdfind(
                parsed: parsed,
                scope: scope,
                dateBounds: dateBounds,
                limit: 30
            )
            for match in mdMatches {
                if let existing = resultsByPath[match.path] {
                    resultsByPath[match.path] = LensSearchResult(
                        path: existing.path,
                        fileName: existing.fileName,
                        folderDisplay: existing.folderDisplay,
                        kind: existing.kind,
                        category: existing.category,
                        modifiedAt: existing.modifiedAt,
                        summary: existing.summary,
                        snippet: existing.snippet,
                        tags: existing.tags,
                        matchReason: existing.matchReason,
                        score: existing.score + 10
                    )
                } else {
                    resultsByPath[match.path] = match
                }
            }
        }

        let sorted = resultsByPath.values
            .sorted { lhs, rhs in
                if abs(lhs.score - rhs.score) > 0.5 {
                    return lhs.score > rhs.score
                }
                return lhs.modifiedAt > rhs.modifiedAt
            }

        return (parsed, Array(sorted.prefix(24)))
    }

    // MARK: - Exact-Phrase & Multi-Word Scoring (Pure Helpers)

    public nonisolated static func resolveDateRange(filter: String, now: Date = Date()) -> (start: Date, end: Date)? {
        let cal = Calendar.current
        switch filter {
        case "today":
            let start = cal.startOfDay(for: now)
            return (start, now.addingTimeInterval(60))
        case "yesterday":
            let todayStart = cal.startOfDay(for: now)
            guard let yesterdayStart = cal.date(byAdding: .day, value: -1, to: todayStart) else { return nil }
            return (yesterdayStart, todayStart)
        case "last_7_days":
            guard let start = cal.date(byAdding: .day, value: -7, to: now) else { return nil }
            return (start, now.addingTimeInterval(60))
        case "last_30_days":
            guard let start = cal.date(byAdding: .day, value: -30, to: now) else { return nil }
            return (start, now.addingTimeInterval(60))
        default:
            return nil
        }
    }

    public nonisolated static func scoreIndexedItem(
        _ item: LensIndexedItem,
        query: String,
        parsed: AppleIntelligenceService.LensParsedQuery,
        dateBounds: (start: Date, end: Date)?
    ) -> LensSearchResult? {
        if let bounds = dateBounds {
            guard item.modifiedAt >= bounds.start && item.modifiedAt <= bounds.end else {
                return nil
            }
        }

        if let extFilter = parsed.extensionFilter {
            let itemExt = URL(fileURLWithPath: item.path).pathExtension.lowercased()
            guard itemExt == extFilter else { return nil }
        }

        let lowerName = item.fileName.lowercased()
        let lowerSummary = item.summary.lowercased()
        let lowerOCR = item.ocrText.lowercased()
        let lowerCategory = item.category.lowercased()
        let lowerTags = item.tags.map { $0.lowercased() }
        let combinedSearchable = "\(lowerName)\n\(lowerSummary)\n\(lowerOCR)\n\(lowerCategory)\n\(lowerTags.joined(separator: " "))"

        var score: Double = 0
        var reasons: [String] = []

        if parsed.keywords.isEmpty {
            if parsed.extensionFilter != nil || parsed.fileKinds.contains("any") || parsed.fileKinds.contains(item.kind.rawValue) {
                score = 45
                reasons.append(parsed.extensionFilter.map { ".\($0)" } ?? item.kind.displayLabel)
            } else {
                return nil
            }
        } else {
            // 1. Massive exact-phrase boost (e.g. "rahul kumar" or "healthcare dashboard" directly in OCR!)
            let phrase = parsed.exactPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
            if phrase.count >= 4 {
                if lowerOCR.contains(phrase) {
                    score += 90
                    reasons.append("Exact OCR Match")
                } else if lowerSummary.contains(phrase) || lowerName.contains(phrase) {
                    score += 85
                    reasons.append("Exact Match")
                }
            }

            // 2. Check how many of the user's core terms appear in this item
            let coreTerms = phrase.split(separator: " ").map(String.init).filter { $0.count >= 2 }
            let coreMatched = coreTerms.filter { combinedSearchable.contains($0) }.count
            if coreTerms.count >= 2 && coreMatched == coreTerms.count {
                score += 60
                if !reasons.contains("Exact OCR Match") && !reasons.contains("Exact Match") {
                    reasons.append("All Terms Matched")
                }
            }

            // 3. Individual keyword matches across OCR, AI tags, summary, category, and filename
            for kw in parsed.keywords {
                if lowerOCR.contains(kw) {
                    score += 26
                    if !reasons.contains("Matched in OCR") && !reasons.contains("Exact OCR Match") {
                        reasons.append("Matched in OCR")
                    }
                }
                if lowerCategory == kw || lowerCategory.contains(kw) {
                    score += 30
                    if !reasons.contains("AI: \(item.category.capitalized)") {
                        reasons.append("AI: \(item.category.capitalized)")
                    }
                }
                if lowerTags.contains(where: { $0.contains(kw) }) {
                    score += 22
                    if !reasons.contains("AI Tag") {
                        reasons.append("AI Tag")
                    }
                }
                if lowerSummary.contains(kw) {
                    score += 24
                    if !reasons.contains("AI Summary") {
                        reasons.append("AI Summary")
                    }
                }
                if lowerName.contains(kw) {
                    score += 20
                    if !reasons.contains("Filename") {
                        reasons.append("Filename")
                    }
                }
            }
        }

        guard score > 0 else { return nil }

        if !parsed.fileKinds.contains("any"), parsed.fileKinds.contains(item.kind.rawValue) {
            score += 14
        }

        let ageDays = max(0, Date().timeIntervalSince(item.modifiedAt) / 86_400)
        score += max(0, 8 - min(ageDays, 8))

        return LensSearchResult(
            path: item.path,
            fileName: item.fileName,
            folderDisplay: shortFolderDisplay(for: item.path),
            kind: item.kind,
            category: item.category,
            modifiedAt: item.modifiedAt,
            summary: item.summary,
            snippet: bestSnippet(in: item.ocrText, keywords: parsed.keywords),
            tags: item.tags,
            matchReason: reasons.prefix(2).joined(separator: " · "),
            score: score
        )
    }

    // MARK: - Low-RAM File Discovery & OCR (ImageIO Downscale + autoreleasepool)

    private struct CandidateImage {
        let url: URL
        let modifiedAt: Date
    }

    private nonisolated static func discoverCandidateImages(in directories: [URL], maxImages: Int) -> [CandidateImage] {
        let fm = FileManager.default
        var images: [CandidateImage] = []
        var seenPaths: Set<String> = []

        for dir in directories {
            guard let enumerator = fm.enumerator(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }

            while let next = enumerator.nextObject() as? URL {
                let path = next.path
                if ignoredPathFragments.contains(where: { path.contains($0) }) {
                    enumerator.skipDescendants()
                    continue
                }
                let relativeComponents = path.replacingOccurrences(of: dir.path, with: "").split(separator: "/")
                if relativeComponents.count > 3 {
                    enumerator.skipDescendants()
                    continue
                }

                guard !seenPaths.contains(path) else { continue }
                let ext = next.pathExtension.lowercased()
                guard imageExtensions.contains(ext) else { continue }

                guard let values = try? next.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                      values.isRegularFile == true else { continue }
                if let size = values.fileSize, size > 25_000_000 { continue }

                seenPaths.insert(path)
                images.append(CandidateImage(
                    url: next,
                    modifiedAt: values.contentModificationDate ?? Date.distantPast
                ))
            }
        }

        return Array(images.sorted { $0.modifiedAt > $1.modifiedAt }.prefix(maxImages))
    }

    private static func analyzeImageFile(
        url: URL,
        modifiedAt: Date
    ) async -> LensIndexedItem {
        let fileName = url.lastPathComponent
        let extractedText = await Task.detached(priority: .utility) {
            Self.extractImageOCR(at: url)
        }.value

        let semantic = AppleIntelligenceService.deterministicTagFile(
            fileName: fileName,
            extractedText: extractedText,
            visualLabels: []
        )

        return LensIndexedItem(
            path: url.path,
            fileName: fileName,
            kind: .image,
            modifiedAt: modifiedAt,
            category: semantic.category,
            summary: semantic.summary,
            ocrText: String(extractedText.prefix(4000)),
            tags: semantic.tags,
            visualLabels: []
        )
    }

    /// Lightweight, low-RAM OCR: decodes a downscaled 1600px CGImage via `ImageIO` inside `autoreleasepool`
    /// and runs `VNRecognizeTextRequest` only (no LLM or heavy image-classification neural net during indexing).
    private nonisolated static func extractImageOCR(at url: URL) -> String {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return "" }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceThumbnailMaxPixelSize: 1600
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
                return ""
            }

            let ocrRequest = VNRecognizeTextRequest()
            ocrRequest.recognitionLevel = .accurate
            ocrRequest.usesLanguageCorrection = true

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try? handler.perform([ocrRequest])

            let lines = (ocrRequest.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return lines.joined(separator: "\n")
        }
    }

    private static func runRecentPDFsMdfind(limit: Int) async -> [LensSearchResult] {
        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        return await Task.detached(priority: .userInitiated) {
            let paths = executeMdfind(query: "kMDItemFSName == \"*.pdf\"cd", onlyIn: homePath, limit: limit * 2)
            return buildResultsFromPaths(
                paths,
                keywords: [],
                exactPhrase: "",
                expectedKind: .pdf,
                dateBounds: nil,
                limit: limit
            )
            .sorted { $0.modifiedAt > $1.modifiedAt }
        }.value
    }

    // MARK: - Live macOS `mdfind` Bridges (Videos, Projects, General Files)

    private static func runVideoMdfind(
        extensionFilter: String?,
        keywords: [String],
        dateBounds: (start: Date, end: Date)?,
        limit: Int
    ) async -> [LensSearchResult] {
        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        return await Task.detached(priority: .userInitiated) {
            var parts: [String] = []
            if let ext = extensionFilter {
                let escaped = ext.replacingOccurrences(of: "\"", with: "")
                parts.append("kMDItemFSName == \"*.\(escaped)\"cd")
            } else {
                parts.append("(kMDItemContentTypeTree == \"public.movie\" || kMDItemFSName == \"*.mkv\"cd || kMDItemFSName == \"*.mp4\"cd || kMDItemFSName == \"*.mov\"cd)")
            }
            for kw in keywords.prefix(3) {
                let escaped = kw.replacingOccurrences(of: "\"", with: "")
                parts.append("kMDItemFSName == \"*\(escaped)*\"cd")
            }

            let paths = executeMdfind(query: parts.joined(separator: " && "), onlyIn: homePath, limit: limit * 2)
            return buildResultsFromPaths(
                paths,
                keywords: keywords,
                exactPhrase: keywords.joined(separator: " "),
                expectedKind: .video,
                dateBounds: dateBounds,
                limit: limit
            )
        }.value
    }

    private static func runRecentProjectsMdfind(limit: Int) async -> [LensSearchResult] {
        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        return await Task.detached(priority: .userInitiated) {
            let paths = executeMdfind(
                query: "kMDItemFSName == \"package.json\" || kMDItemFSName == \"Package.swift\" || kMDItemFSName == \"pyproject.toml\"",
                onlyIn: homePath,
                limit: limit * 3
            )
            var seenDirs: Set<String> = []
            var projectDirs: [String] = []
            for p in paths {
                if ignoredPathFragments.contains(where: { p.contains($0) }) { continue }
                let dir = URL(fileURLWithPath: p).deletingLastPathComponent().path
                if !seenDirs.contains(dir) {
                    seenDirs.insert(dir)
                    projectDirs.append(dir)
                }
            }
            return buildResultsFromPaths(
                projectDirs,
                keywords: [],
                exactPhrase: "",
                expectedKind: .project,
                dateBounds: nil,
                limit: limit
            )
        }.value
    }

    private static func runGeneralMdfind(
        parsed: AppleIntelligenceService.LensParsedQuery,
        scope: LensScopeFilter,
        dateBounds: (start: Date, end: Date)?,
        limit: Int
    ) async -> [LensSearchResult] {
        let coreTerms = parsed.exactPhrase.split(separator: " ").map(String.init).filter { $0.count >= 2 }
        let searchTerms = coreTerms.isEmpty ? Array(parsed.keywords.prefix(3)) : Array(coreTerms.prefix(3))
        guard !searchTerms.isEmpty || parsed.extensionFilter != nil else { return [] }

        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        return await Task.detached(priority: .userInitiated) {
            var scopeClause = ""
            if scope == .projects || (parsed.fileKinds.contains("project") && !parsed.fileKinds.contains("any")) {
                scopeClause = " && kMDItemContentType == \"public.folder\""
            } else if scope == .pdfs || parsed.extensionFilter == "pdf" {
                scopeClause = " && kMDItemFSName == \"*.pdf\"cd"
            } else if let ext = parsed.extensionFilter {
                let escaped = ext.replacingOccurrences(of: "\"", with: "")
                scopeClause = " && kMDItemFSName == \"*.\(escaped)\"cd"
            }

            // Try strict AND match first (e.g., BOTH "healthcare" AND "dashboard") so single-word folders don't drown real matches
            let andPredicate = searchTerms.map { term -> String in
                let escaped = term.replacingOccurrences(of: "\"", with: "")
                return "(kMDItemFSName == \"*\(escaped)*\"cd || kMDItemTextContent == \"*\(escaped)*\"cd)"
            }.joined(separator: " && ")

            var paths = andPredicate.isEmpty
                ? executeMdfind(query: String(scopeClause.dropFirst(4)), onlyIn: homePath, limit: limit * 2)
                : executeMdfind(query: "(\(andPredicate))\(scopeClause)", onlyIn: homePath, limit: limit * 2)

            // Fallback to OR only if strict AND returned very few results
            if paths.count < 3 && searchTerms.count >= 2 {
                let orPredicate = searchTerms.map { term -> String in
                    let escaped = term.replacingOccurrences(of: "\"", with: "")
                    return "(kMDItemFSName == \"*\(escaped)*\"cd || kMDItemTextContent == \"*\(escaped)*\"cd)"
                }.joined(separator: " || ")
                let more = executeMdfind(query: "(\(orPredicate))\(scopeClause)", onlyIn: homePath, limit: limit)
                for p in more where !paths.contains(p) {
                    paths.append(p)
                }
            }

            return buildResultsFromPaths(
                paths,
                keywords: searchTerms,
                exactPhrase: parsed.exactPhrase,
                expectedKind: nil,
                dateBounds: dateBounds,
                limit: limit
            )
        }.value
    }

    private nonisolated static func executeMdfind(query: String, onlyIn: String, limit: Int) -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = ["-onlyin", onlyIn, query]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
        } catch {
            return []
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard let output = String(data: data, encoding: .utf8), !output.isEmpty else {
            return []
        }

        var collected: [String] = []
        for rawLine in output.components(separatedBy: .newlines) {
            if collected.count >= limit { break }
            let path = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { continue }
            if ignoredPathFragments.contains(where: { path.contains($0) }) { continue }
            if path.contains("/Library/") && !path.contains("/Library/Mobile Documents/") { continue }
            collected.append(path)
        }
        return collected
    }

    private nonisolated static func buildResultsFromPaths(
        _ paths: [String],
        keywords: [String],
        exactPhrase: String,
        expectedKind: LensFileKind?,
        dateBounds: (start: Date, end: Date)?,
        limit: Int
    ) -> [LensSearchResult] {
        let fm = FileManager.default
        var results: [LensSearchResult] = []

        for path in paths {
            guard results.count < limit else { break }
            let url = URL(fileURLWithPath: path)
            guard let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey]) else { continue }
            let modified = vals.contentModificationDate ?? Date.distantPast

            if let bounds = dateBounds {
                guard modified >= bounds.start && modified <= bounds.end else { continue }
            }

            let isDir = vals.isDirectory == true
            let ext = url.pathExtension.lowercased()
            let kind: LensFileKind
            if let expectedKind {
                kind = expectedKind
            } else if isDir {
                kind = .project
            } else if videoExtensions.contains(ext) {
                kind = .video
            } else if imageExtensions.contains(ext) {
                kind = .image
            } else if ext == "pdf" {
                kind = .pdf
            } else if docExtensions.contains(ext) {
                kind = .document
            } else if codeExtensions.contains(ext) {
                kind = .code
            } else {
                kind = .other
            }

            let lowerName = url.lastPathComponent.lowercased()
            var score: Double = 14
            if !exactPhrase.isEmpty && lowerName.contains(exactPhrase) {
                score += 45
            }
            var matchedTerms = 0
            for kw in keywords where lowerName.contains(kw) {
                score += 14
                matchedTerms += 1
            }
            if keywords.count >= 2 && matchedTerms == keywords.count {
                score += 30
            }

            var summary = shortFolderDisplay(for: path)
            if kind == .video, let bytes = vals.fileSize {
                let mb = Double(bytes) / 1_048_576.0
                let sizeLabel = mb >= 1024 ? String(format: "%.1f GB", mb / 1024.0) : String(format: "%.0f MB", mb)
                summary = ".\(ext.uppercased()) Video · \(sizeLabel) · \(shortFolderDisplay(for: path))"
                score += 18
            } else if isDir {
                let projectMarkers = [".git", "package.json", "Package.swift", "pyproject.toml", "Cargo.toml"]
                if projectMarkers.contains(where: { fm.fileExists(atPath: url.appendingPathComponent($0).path) }) {
                    score += 8
                    summary = "Project folder · \(shortFolderDisplay(for: path))"
                }
            }

            let ageDays = max(0, Date().timeIntervalSince(modified) / 86_400)
            score += max(0, 6 - min(ageDays, 6))

            results.append(LensSearchResult(
                path: path,
                fileName: url.lastPathComponent,
                folderDisplay: shortFolderDisplay(for: path),
                kind: kind,
                category: kind.rawValue,
                modifiedAt: modified,
                summary: summary,
                snippet: "",
                tags: [],
                matchReason: kind == .video ? ".\(ext.uppercased()) Video" : (isDir ? "Project / Folder" : "Mac Index · \(kind.displayLabel)"),
                score: score
            ))
        }
        return results
    }

    // MARK: - Formatting & Persistence Helpers

    public nonisolated static func shortFolderDisplay(for path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
        if parent.hasPrefix(home) {
            return "~" + parent.dropFirst(home.count)
        }
        return parent
    }

    private nonisolated static func bestSnippet(in text: String, keywords: [String]) -> String {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 4 }
        guard !lines.isEmpty else { return "" }

        if let match = lines.first(where: { line in
            let l = line.lowercased()
            return keywords.contains(where: { l.contains($0) })
        }) {
            return String(match.prefix(140))
        }
        return String(lines[0].prefix(140))
    }

    private nonisolated static func loadIndex(from url: URL) -> [String: LensIndexedItem] {
        guard let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([LensIndexedItem].self, from: data) else {
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: items.map { ($0.path, $0) })
    }

    private nonisolated static func saveIndex(_ map: [String: LensIndexedItem], to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let sorted = map.values.sorted { $0.modifiedAt > $1.modifiedAt }
        if let data = try? JSONEncoder().encode(Array(sorted.prefix(320))) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
