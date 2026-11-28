import Foundation

public struct ScratchpadNote: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var text: String
    public var isPinned: Bool
    public var updatedAt: Date

    public init(id: UUID = UUID(), text: String, isPinned: Bool = false, updatedAt: Date = Date()) {
        self.id = id
        self.text = text
        self.isPinned = isPinned
        self.updatedAt = updatedAt
    }
}

/// Persistent local-only prompt & voice scratchpad stored in `~/Library/Application Support/Vela/scratchpad.json`.
public actor ScratchpadService {
    private let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.fileURL = appSupport.appendingPathComponent("Vela/scratchpad.json")
        }
    }

    public func loadNotes() -> [ScratchpadNote] {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([ScratchpadNote].self, from: data) else {
            return []
        }
        return sortNotes(decoded)
    }

    @discardableResult
    public func saveNotes(_ notes: [ScratchpadNote]) -> [ScratchpadNote] {
        let sorted = sortNotes(notes)
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(sorted) {
            try? data.write(to: fileURL, options: .atomic)
        }
        return sorted
    }

    private func sortNotes(_ notes: [ScratchpadNote]) -> [ScratchpadNote] {
        notes.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            return lhs.updatedAt > rhs.updatedAt
        }
    }
}
