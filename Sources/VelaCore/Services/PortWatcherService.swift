import Darwin
import Foundation

public struct ListeningPort: Identifiable, Decodable, Sendable, Equatable {
    public let id: String
    public let port: Int
    public let pid: Int32
    public let processName: String
    public let address: String

    public init(port: Int, pid: Int32, processName: String, address: String = "localhost") {
        self.id = "\(pid):\(port)"
        self.port = port
        self.pid = pid
        self.processName = processName
        self.address = address
    }

    public var localhostURL: URL {
        URL(string: "http://localhost:\(port)")!
    }

    public var friendlyLabel: String {
        switch processName.lowercased() {
        case "node": return "Node / Next.js"
        case "bun": return "Bun"
        case "deno": return "Deno"
        case "python", "python3", "uvicorn": return "Python"
        case "ruby": return "Ruby / Rails"
        case "go": return "Go"
        case "cargo": return "Rust"
        case "postgres": return "PostgreSQL"
        case "redis-server": return "Redis"
        default: return processName
        }
    }
}

/// Zero-bloat local dev server & listening port scanner powered by macOS `lsof`.
/// Runs ONLY on-demand when the user opens the Ports tab or clicks Refresh (0% idle CPU).
public final class PortWatcherService: Sendable {
    private static let ignoredProcesses: Set<String> = [
        "ControlCenter", "rapportd", "sharingd", "AirPlayXPCHelper", "mDNSResponder",
        "Vela", "identityservicesd", "CommCenter", "launchd", "cupsd", "remoted"
    ]

    public init() {}

    public func scanListeningPorts() async -> [ListeningPort] {
        await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            // +c 0: whole process names. By default lsof cuts them at 9 characters and the ignore list never matches.
            proc.arguments = ["+c", "0", "-nP", "-iTCP", "-sTCP:LISTEN"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                guard let output = String(data: data, encoding: .utf8) else { return [] }
                return Self.parseLsofOutput(output)
            } catch {
                return []
            }
        }.value
    }

    public static func parseLsofOutput(_ output: String) -> [ListeningPort] {
        var seenPorts: Set<Int> = []
        var results: [ListeningPort] = []

        for line in output.components(separatedBy: .newlines).dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let cols = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard cols.count >= 9 else { continue }

            let processName = String(cols[0]).replacingOccurrences(of: "\\x20", with: " ")
            guard !ignoredProcesses.contains(processName) else { continue }
            guard let pid = Int32(cols[1]) else { continue }

            // Find the token containing ":<port>" (typically col 8 before "(LISTEN)")
            guard let hostPortToken = cols.dropFirst(7).first(where: { $0.contains(":") }),
                  let colonIdx = hostPortToken.lastIndex(of: ":") else {
                continue
            }
            let portStr = String(hostPortToken[hostPortToken.index(after: colonIdx)...])
            guard let port = Int(portStr), (1024...65535).contains(port) else { continue }
            guard port != 7878 && port != 7879 else { continue } // Exclude Vela's own ports
            guard seenPorts.insert(port).inserted else { continue }

            let addr = String(hostPortToken[..<colonIdx])
            results.append(ListeningPort(port: port, pid: pid, processName: processName, address: addr))
        }

        return results.sorted { $0.port < $1.port }
    }

    @discardableResult
    public func killProcess(pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        return Darwin.kill(pid, SIGTERM) == 0
    }
}
