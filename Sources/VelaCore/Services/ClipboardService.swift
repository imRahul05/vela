import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

public enum ClipboardItemKind: String, Codable, Sendable, Equatable {
    case text
    case link
    case image
    case file
}

public struct ClipboardItem: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let kind: ClipboardItemKind
    public var text: String?
    public var ocrText: String?
    /// Small PNG for the list. The full image is in `imageFile`; entries saved before 1.10.10 hold the full image here.
    public var thumbnailData: Data?
    /// File name inside `ClipboardService.imagesFolder`.
    public var imageFile: String?
    public let fileURLs: [URL]?
    public let sourceAppName: String?
    public let sourceAppBundleId: String?
    public var isPinned: Bool
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        kind: ClipboardItemKind,
        text: String? = nil,
        ocrText: String? = nil,
        thumbnailData: Data? = nil,
        imageFile: String? = nil,
        fileURLs: [URL]? = nil,
        sourceAppName: String? = nil,
        sourceAppBundleId: String? = nil,
        isPinned: Bool = false,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.ocrText = ocrText
        self.thumbnailData = thumbnailData
        self.imageFile = imageFile
        self.fileURLs = fileURLs
        self.sourceAppName = sourceAppName
        self.sourceAppBundleId = sourceAppBundleId
        self.isPinned = isPinned
        self.timestamp = timestamp
    }

    public var previewLine: String {
        switch kind {
        case .text, .link:
            return (text ?? "")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        case .image:
            if let ocr = ocrText, !ocr.isEmpty {
                return "Image · \(ocr.replacingOccurrences(of: "\n", with: " "))"
            }
            return "Copied Image"
        case .file:
            let names = (fileURLs ?? []).map(\.lastPathComponent)
            return names.isEmpty ? "Copied File" : names.joined(separator: ", ")
        }
    }

    public func matches(query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }
        if text?.lowercased().contains(needle) == true { return true }
        if ocrText?.lowercased().contains(needle) == true { return true }
        if sourceAppName?.lowercased().contains(needle) == true { return true }
        if fileURLs?.contains(where: { $0.lastPathComponent.lowercased().contains(needle) }) == true { return true }
        return false
    }
}

/// Privacy-first, zero-bloat clipboard watcher powered by `NSPasteboard`, `NSWorkspace`, and Apple `Vision` OCR.
/// Runs 0% CPU when the Smart Clipboard plugin is not installed.
@MainActor
public final class ClipboardService {
    public nonisolated static let defaultStorageURL: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Vela/clipboard-history.json")
    }()

    public nonisolated static func loadPersistedItems(from url: URL = defaultStorageURL) -> [ClipboardItem] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([ClipboardItem].self, from: data) else {
            return []
        }
        return decoded
    }

    public nonisolated static func savePersistedItems(_ items: [ClipboardItem], to url: URL = defaultStorageURL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(items) { // the caller caps unpinned items; pinned ones always stay
            try? data.write(to: url, options: .atomic)
        }
    }

    public nonisolated static func clearPersistedItems(at url: URL = defaultStorageURL) {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: imagesFolder(for: url))
    }

    // MARK: Images on disk

    public nonisolated static func imagesFolder(for url: URL = defaultStorageURL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("clipboard-images", isDirectory: true)
    }

    /// All file work happens here, in order, so a save can never overtake the image it refers to.
    private nonisolated static let diskQueue = DispatchQueue(label: "com.local.vela.clipboard", qos: .utility)
    private nonisolated static let thumbnailPixels = 128

    /// Loads the history, and once moves full images that older versions kept inside the JSON into their own files.
    public nonisolated static func loadHistory(from url: URL = defaultStorageURL) -> [ClipboardItem] {
        var items = loadPersistedItems(from: url)
        var moved = false
        for i in items.indices where items[i].kind == .image && items[i].imageFile == nil {
            guard let full = items[i].thumbnailData, full.count > 32_768, let small = thumbnail(of: full) else { continue }
            let name = "\(items[i].id.uuidString).png"
            guard writeImage(full, name: name, storage: url) else { continue }
            items[i].thumbnailData = small
            items[i].imageFile = name
            moved = true
        }
        if moved { savePersistedItems(items, to: url) }
        return items
    }

    private nonisolated static func writeImage(_ data: Data, name: String, storage: URL = defaultStorageURL) -> Bool {
        let folder = imagesFolder(for: storage)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (try? data.write(to: folder.appendingPathComponent(name), options: .atomic)) != nil
    }

    /// Deletes image files whose item is gone.
    private nonisolated static func pruneImages(keeping items: [ClipboardItem]) {
        let keep = Set(items.compactMap(\.imageFile))
        let folder = imagesFolder()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !keep.contains(name) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private nonisolated static func thumbnail(of data: Data) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailPixels
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    private var pendingSave: [ClipboardItem]?
    private var saveTask: Task<Void, Never>?

    /// Saves shortly after the last change, off the main thread. `stop()` writes whatever is still waiting.
    public func save(_ items: [ClipboardItem]) {
        pendingSave = items
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.writePendingSave()
        }
    }

    /// Drops a save that would bring a cleared history back.
    public func discardPendingSave() {
        saveTask?.cancel()
        pendingSave = nil
        Self.diskQueue.sync {}
    }

    private func writePendingSave() {
        saveTask?.cancel()
        guard let items = pendingSave else { return }
        pendingSave = nil
        Self.diskQueue.async {
            Self.savePersistedItems(items)
            Self.pruneImages(keeping: items)
        }
    }

    public nonisolated static let sensitivePasteboardTypes: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword",
        "PasswordPboardType"
    ]

    public nonisolated static let sensitiveAppBundleIds: Set<String> = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.apple.keychainaccess",
        "com.dashlane.Dashlane",
        "com.lastpass.LastPass",
        "org.keepassxc.keepassxc"
    ]

    private var timer: Timer?
    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private var ignoreNextChangeCount: Int?
    private var onNewItem: ((ClipboardItem) -> Void)?
    private var onOCRReady: ((UUID, String) -> Void)?

    public init() {}

    public func start(
        onNewItem: @escaping (ClipboardItem) -> Void,
        onOCRReady: @escaping (UUID, String) -> Void
    ) {
        stop()
        self.onNewItem = onNewItem
        self.onOCRReady = onOCRReady
        self.lastChangeCount = NSPasteboard.general.changeCount

        lastActivity = Date()
        scheduleNextTick()
    }

    /// Fast while the user is active or just copied something, slow when idle. Only started while the
    /// Smart Clipboard plugin is installed (see `VelaStore.syncClipboardWatcher`).
    private static let activeInterval: TimeInterval = 0.6
    private static let idleInterval: TimeInterval = 2.0
    private static let activeWindow: TimeInterval = 30
    private var lastActivity = Date()

    private func scheduleNextTick() {
        timer?.invalidate()
        let recentlyActive = Date().timeIntervalSince(lastActivity) < Self.activeWindow
        let userActive = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState, eventType: CGEventType(rawValue: ~0) ?? .mouseMoved
        ) < 5
        let interval = (recentlyActive || userActive) ? Self.activeInterval : Self.idleInterval
        let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Cheap synchronous compare; only do real work when the pasteboard actually changed.
                if NSPasteboard.general.changeCount != self.lastChangeCount {
                    self.lastActivity = Date()
                    self.pollPasteboard()
                }
                if self.onNewItem != nil { self.scheduleNextTick() }
            }
        }
        t.tolerance = interval * 0.5
        self.timer = t
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        onNewItem = nil
        onOCRReady = nil
        writePendingSave()
        Self.diskQueue.sync {} // called on quit: wait until it is on disk
    }

    public nonisolated static func shouldIgnore(pasteboardTypeNames: [String], sourceBundleId: String?) -> Bool {
        if let bundleId = sourceBundleId?.lowercased(),
           sensitiveAppBundleIds.contains(where: { $0.lowercased() == bundleId }) {
            return true
        }
        for typeName in pasteboardTypeNames {
            if sensitivePasteboardTypes.contains(typeName) {
                return true
            }
        }
        return false
    }

    /// Writes a saved item back to the system clipboard (as plain text or original format) without duplicating it in history.
    public func copyToPasteboard(_ item: ClipboardItem, asPlainText: Bool = false) {
        let pb = NSPasteboard.general
        pb.clearContents()

        switch item.kind {
        case .text, .link:
            if let text = item.text {
                pb.setString(text, forType: .string)
            }
        case .image:
            if asPlainText, let ocr = item.ocrText, !ocr.isEmpty {
                pb.setString(ocr, forType: .string)
            } else if let data = item.imageFile.flatMap({ try? Data(contentsOf: Self.imagesFolder().appendingPathComponent($0)) }) ?? item.thumbnailData {
                pb.setData(data, forType: .png)
            }
        case .file:
            if asPlainText, let urls = item.fileURLs {
                pb.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
            } else if let urls = item.fileURLs {
                pb.writeObjects(urls as [NSURL])
            }
        }

        ignoreNextChangeCount = pb.changeCount
        lastChangeCount = pb.changeCount
    }

    public func appIcon(forBundleId bundleId: String?) -> NSImage? {
        guard let bundleId,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
            return nil
        }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        img.size = NSSize(width: 16, height: 16)
        return img
    }

    // MARK: - Private Capture & On-Device Vision OCR

    private func pollPasteboard() {
        let pb = NSPasteboard.general
        let current = pb.changeCount
        guard current != lastChangeCount else { return }
        lastChangeCount = current

        if let ignored = ignoreNextChangeCount, ignored == current {
            ignoreNextChangeCount = nil
            return
        }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let sourceBundleId = frontApp?.bundleIdentifier
        let sourceName = frontApp?.localizedName
        let typeNames = (pb.types ?? []).map(\.rawValue)

        // Automatic privacy protection: skip passwords & transient pasteboard items
        if Self.shouldIgnore(pasteboardTypeNames: typeNames, sourceBundleId: sourceBundleId) {
            return
        }

        // 1. File URLs
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            let item = ClipboardItem(
                kind: .file,
                fileURLs: urls,
                sourceAppName: sourceName,
                sourceAppBundleId: sourceBundleId
            )
            onNewItem?(item)
            return
        }

        // 2. Text or URL
        if let rawText = pb.string(forType: .string) {
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let isLink = !trimmed.contains(" ") && (trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://"))
            let item = ClipboardItem(
                kind: isLink ? .link : .text,
                text: rawText,
                sourceAppName: sourceName,
                sourceAppBundleId: sourceBundleId
            )
            onNewItem?(item)
            return
        }

        // 3. Copied Image / Screenshot + background Apple Vision OCR
        // Screenshots and browsers offer PNG already: no need to decode and compress it again.
        if let pngData = pb.data(forType: .png) ?? NSImage(pasteboard: pb).flatMap({ Self.compressedPNGData(from: $0) }) {
            let itemId = UUID()
            let small = Self.thumbnail(of: pngData)
            let fileName = "\(itemId.uuidString).png"
            let item = ClipboardItem(
                id: itemId,
                kind: .image,
                thumbnailData: small ?? pngData,
                imageFile: small == nil ? nil : fileName,
                sourceAppName: sourceName,
                sourceAppBundleId: sourceBundleId
            )
            if small != nil { Self.diskQueue.async { _ = Self.writeImage(pngData, name: fileName) } }
            onNewItem?(item)

            Task.detached(priority: .utility) {
                if let recognized = Self.runVisionOCR(on: pngData), !recognized.isEmpty {
                    await MainActor.run { [weak self] in
                        self?.onOCRReady?(itemId, recognized)
                    }
                }
            }
        }
    }

    private static func compressedPNGData(from image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return rep.representation(using: .png, properties: [:])
    }

    private nonisolated static func runVisionOCR(on imageData: Data) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(data: imageData, options: [:])
        do {
            try handler.perform([request])
            let strings = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            let joined = strings.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : String(joined.prefix(600))
        } catch {
            return nil
        }
    }
}
