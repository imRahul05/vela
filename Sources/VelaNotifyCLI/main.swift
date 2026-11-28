import Foundation

/// Lightweight CLI helper (`vela-notify`) for Antigravity, Codex, Cursor, or any shell script.
/// Usage:
///   vela-notify --adapter antigravity --status done --title "Tests passed" --message "All 42 specs green" --url "http://localhost:3000"
@main
struct VelaNotifyCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--help") || args.contains("-h") {
            printHelp()
            return
        }

        var adapter = "terminal"
        var status = "done"
        var title: String?
        var message: String?
        var urlString: String?
        var port = 7878

        var i = 0
        while i < args.count {
            let arg = args[i]
            func nextValue() -> String? {
                guard i + 1 < args.count else { return nil }
                i += 1
                return args[i]
            }
            switch arg {
            case "--adapter", "-a", "--source":
                if let val = nextValue() { adapter = val }
            case "--status", "-s":
                if let val = nextValue() { status = val }
            case "--title", "-t":
                title = nextValue()
            case "--message", "-m":
                message = nextValue()
            case "--url", "-u":
                urlString = nextValue()
            case "--port", "-p":
                if let val = nextValue(), let parsed = Int(val) { port = parsed }
            default:
                if message == nil {
                    message = arg
                }
            }
            i += 1
        }

        // Read piped stdin if available and no explicit message was passed
        var rawOutput: String?
        if isatty(STDIN_FILENO) == 0 {
            let stdinData = FileHandle.standardInput.readDataToEndOfFile()
            if let text = String(data: stdinData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                rawOutput = text
                if message == nil {
                    message = String(text.prefix(180))
                }
            }
        }

        var payload: [String: String] = [
            "adapter": adapter,
            "status": status
        ]
        if let title { payload["title"] = title }
        if let message { payload["message"] = message }
        if let rawOutput { payload["rawOutput"] = rawOutput }
        if let urlString { payload["url"] = urlString }

        guard let endpoint = URL(string: "http://127.0.0.1:\(port)/event"),
              let body = try? JSONSerialization.data(withJSONObject: payload) else {
            fputs("vela-notify: failed to build request\n", stderr)
            exit(1)
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(adapter, forHTTPHeaderField: "X-Vela-Adapter")
        request.httpBody = body
        request.timeoutInterval = 3.0

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                fputs("vela-notify: Vela returned HTTP \(http.statusCode)\n", stderr)
                exit(1)
            }
        } catch {
            fputs("vela-notify: could not reach Vela on 127.0.0.1:\(port) (\(error.localizedDescription))\n", stderr)
            exit(1)
        }
    }

    private static func printHelp() {
        print("""
        vela-notify — Send alerts to Vela from any AI agent or terminal command.

        Usage:
          vela-notify [options] [message]

        Options:
          -a, --adapter <id>     Adapter ID (claude-code, antigravity, codex, cursor, terminal, or any custom ID)
          -s, --status <status>  idle | working | needs_attention | done | error (default: done)
          -t, --title <text>     Short headline
          -m, --message <text>   Body message
          -u, --url <url>        Optional URL (e.g. http://localhost:3000)
          -p, --port <port>      Vela local port (default: 7878)
        """)
    }
}
