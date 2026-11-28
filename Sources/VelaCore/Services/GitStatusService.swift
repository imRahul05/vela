import Foundation

public struct GitPRSummary: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let number: Int
    public let title: String
    public let repoName: String
    public let url: URL
    public let isDraft: Bool

    public init(number: Int, title: String, repoName: String, url: URL, isDraft: Bool) {
        self.id = "\(repoName)#\(number)"
        self.number = number
        self.title = title
        self.repoName = repoName
        self.url = url
        self.isDraft = isDraft
    }
}

/// Optional GitHub PR status watcher powered by the user's existing `gh` CLI authentication (zero tokens stored by Vela).
public final class GitStatusService: Sendable {
    public init() {}

    public static func locateGHBinary() -> String? {
        let fm = FileManager.default
        let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    public func fetchOpenPRs(limit: Int = 6) async -> [GitPRSummary] {
        guard let ghPath = Self.locateGHBinary() else { return [] }
        return await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: ghPath)
            proc.arguments = [
                "search", "prs",
                "--author=@me",
                "--state=open",
                "--limit=\(limit)",
                "--json", "number,title,url,repository,isDraft"
            ]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0 else { return [] }
                return Self.parseSearchPRsJSON(data)
            } catch {
                return []
            }
        }.value
    }

    public static func parseSearchPRsJSON(_ data: Data) -> [GitPRSummary] {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return arr.compactMap { item in
            guard let number = item["number"] as? Int,
                  let title = item["title"] as? String,
                  let urlStr = item["url"] as? String,
                  let url = URL(string: urlStr) else {
                return nil
            }
            let repoDict = item["repository"] as? [String: Any]
            let repoName = (repoDict?["nameWithOwner"] as? String)
                ?? (repoDict?["name"] as? String)
                ?? "GitHub"
            let isDraft = (item["isDraft"] as? Bool) ?? false
            return GitPRSummary(number: number, title: title, repoName: repoName, url: url, isDraft: isDraft)
        }
    }
}
