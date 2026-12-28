import Foundation

public enum GitPRState: String, Decodable, Sendable, Equatable {
    case open
    case merged
    case draft
    case closed
}

public enum GitCICheckState: String, Decodable, Sendable, Equatable {
    case passing
    case failing
    case pending
    case none
}

public struct GitCIFailureSummary: Codable, Sendable, Equatable {
    public let repoName: String
    public let prNumber: Int
    public let prTitle: String
    public let passedCount: Int
    public let totalCount: Int
    public let failedCheckName: String?
    public let failedCheckURL: URL?
    public let failingPRCount: Int

    public init(
        repoName: String,
        prNumber: Int,
        prTitle: String,
        passedCount: Int,
        totalCount: Int,
        failedCheckName: String? = nil,
        failedCheckURL: URL? = nil,
        failingPRCount: Int = 1
    ) {
        self.repoName = repoName
        self.prNumber = prNumber
        self.prTitle = prTitle
        self.passedCount = max(0, passedCount)
        self.totalCount = max(0, totalCount)
        self.failedCheckName = failedCheckName
        self.failedCheckURL = failedCheckURL
        self.failingPRCount = max(1, failingPRCount)
    }
}

public struct GitPRSummary: Identifiable, Decodable, Sendable, Equatable {
    public let id: String
    public let number: Int
    public let title: String
    public let repoName: String
    public let url: URL
    public let isDraft: Bool
    public let state: GitPRState
    public let ciState: GitCICheckState
    public let passedChecksCount: Int
    public let totalChecksCount: Int
    public let failedCheckName: String?
    public let failedCheckURL: URL?

    public init(
        number: Int,
        title: String,
        repoName: String,
        url: URL,
        isDraft: Bool,
        state: GitPRState? = nil,
        ciState: GitCICheckState = .none,
        passedChecksCount: Int = 0,
        totalChecksCount: Int = 0,
        failedCheckName: String? = nil,
        failedCheckURL: URL? = nil
    ) {
        self.id = "\(repoName)#\(number)"
        self.number = number
        self.title = title
        self.repoName = repoName
        self.url = url
        self.isDraft = isDraft
        self.state = state ?? (isDraft ? .draft : .open)
        self.ciState = ciState
        self.passedChecksCount = passedChecksCount
        self.totalChecksCount = totalChecksCount
        self.failedCheckName = failedCheckName
        self.failedCheckURL = failedCheckURL
    }
}

/// Optional GitHub PR & CI status watcher powered by the user's existing `gh` CLI authentication (zero tokens stored by Vela).
public final class GitStatusService: Sendable {
    public init() {}

    public static func locateGHBinary() -> String? {
        let fm = FileManager.default
        let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    /// Nil when `gh` failed (offline, signed out), so callers can tell that from "no open PRs".
    public func fetchOpenPRs(limit: Int = 6) async -> [GitPRSummary]? {
        guard let ghPath = Self.locateGHBinary() else { return [] }
        let found: [GitPRSummary]? = await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: ghPath)
            proc.arguments = [
                "search", "prs",
                "--author=@me",
                "--sort=updated",
                "--limit=\(limit)",
                "--json", "number,title,url,repository,state,isDraft"
            ]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0 else { return nil }
                return Self.parseSearchPRsJSON(data)
            } catch {
                return nil
            }
        }.value
        guard let basePRs = found else { return nil }

        // Enrich top 4 PRs in parallel with exact MERGED/OPEN state + live CI statusCheckRollup
        guard !basePRs.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, GitPRSummary).self) { group in
            for (idx, pr) in basePRs.enumerated() {
                if idx < 4 {
                    group.addTask {
                        let enriched = await Self.enrichPRDetails(pr, ghPath: ghPath)
                        return (idx, enriched)
                    }
                } else {
                    group.addTask { (idx, pr) }
                }
            }
            var ordered = Array(repeating: basePRs[0], count: basePRs.count)
            for await (idx, pr) in group {
                ordered[idx] = pr
            }
            return ordered
        }
    }

    private static func enrichPRDetails(_ pr: GitPRSummary, ghPath: String) async -> GitPRSummary {
        await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: ghPath)
            proc.arguments = [
                "pr", "view", "\(pr.number)",
                "--repo", pr.repoName,
                "--json", "state,isDraft,statusCheckRollup"
            ]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return pr
                }
                let rawState = (obj["state"] as? String) ?? pr.state.rawValue
                let isDraft = (obj["isDraft"] as? Bool) ?? pr.isDraft
                let rollup = obj["statusCheckRollup"] as? [[String: Any]] ?? []
                let details = Self.parseStateAndChecksDetailed(rawState: rawState, isDraft: isDraft, rollup: rollup)
                return GitPRSummary(
                    number: pr.number,
                    title: pr.title,
                    repoName: pr.repoName,
                    url: pr.url,
                    isDraft: isDraft,
                    state: details.prState,
                    ciState: details.ciState,
                    passedChecksCount: details.passedCount,
                    totalChecksCount: details.totalCount,
                    failedCheckName: details.failedCheckName,
                    failedCheckURL: details.failedCheckURL
                )
            } catch {
                return pr
            }
        }.value
    }

    public static func parseStateAndChecks(
        rawState: String,
        isDraft: Bool,
        rollup: [[String: Any]]
    ) -> (GitPRState, GitCICheckState) {
        let detailed = parseStateAndChecksDetailed(rawState: rawState, isDraft: isDraft, rollup: rollup)
        return (detailed.prState, detailed.ciState)
    }

    public static func parseStateAndChecksDetailed(
        rawState: String,
        isDraft: Bool,
        rollup: [[String: Any]]
    ) -> (
        prState: GitPRState,
        ciState: GitCICheckState,
        passedCount: Int,
        totalCount: Int,
        failedCheckName: String?,
        failedCheckURL: URL?
    ) {
        let upper = rawState.uppercased()
        let prState: GitPRState
        if upper == "MERGED" {
            prState = .merged
        } else if upper == "CLOSED" {
            prState = .closed
        } else if isDraft {
            prState = .draft
        } else {
            prState = .open
        }

        guard !rollup.isEmpty else {
            return (prState, .none, 0, 0, nil, nil)
        }
        var hasFailure = false
        var hasPending = false
        var hasSuccess = false
        var passedCount = 0
        var firstFailedName: String?
        var firstFailedURL: URL?

        for check in rollup {
            let conclusion = ((check["conclusion"] as? String) ?? (check["state"] as? String) ?? "").uppercased()
            let status = ((check["status"] as? String) ?? "").uppercased()
            if conclusion == "FAILURE" || conclusion == "ERROR" || conclusion == "TIMED_OUT" || conclusion == "CANCELLED" {
                hasFailure = true
                if firstFailedName == nil {
                    let rawName = ((check["name"] as? String) ?? (check["context"] as? String) ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rawName.isEmpty { firstFailedName = rawName }
                    if let urlStr = (check["detailsUrl"] as? String) ?? (check["targetUrl"] as? String) {
                        firstFailedURL = URL(string: urlStr)
                    }
                }
            } else if status == "IN_PROGRESS" || status == "QUEUED" || status == "PENDING" || conclusion == "PENDING" || conclusion.isEmpty {
                hasPending = true
            } else if conclusion == "SUCCESS" || conclusion == "NEUTRAL" || conclusion == "SKIPPED" {
                hasSuccess = true
                passedCount += 1
            }
        }

        let ciState: GitCICheckState
        if hasFailure {
            ciState = .failing
        } else if hasPending {
            ciState = .pending
        } else if hasSuccess {
            ciState = .passing
        } else {
            ciState = .none
        }
        return (prState, ciState, passedCount, rollup.count, firstFailedName, firstFailedURL)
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
            let rawState = ((item["state"] as? String) ?? "open").lowercased()
            let state: GitPRState
            if rawState == "merged" {
                state = .merged
            } else if rawState == "closed" {
                state = .closed
            } else if isDraft {
                state = .draft
            } else {
                state = .open
            }
            return GitPRSummary(number: number, title: title, repoName: repoName, url: url, isDraft: isDraft, state: state)
        }
    }
}
