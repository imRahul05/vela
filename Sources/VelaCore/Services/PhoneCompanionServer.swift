import CryptoKit
import Darwin
import Foundation
import Network

/// End-to-end AES-256-GCM helper powered by Apple's native `CryptoKit` (0 KB bloat).
public enum VelaCrypto {
    public struct EncryptedEnvelope: Codable, Sendable, Equatable {
        public let alg: String
        public let ciphertext: String // Base64(nonce + ciphertext + tag)
        public let timestamp: Date

        public init(alg: String = "AES-256-GCM", ciphertext: String, timestamp: Date = Date()) {
            self.alg = alg
            self.ciphertext = ciphertext
            self.timestamp = timestamp
        }
    }

    public static func generateKeyBase64() -> String {
        let key = SymmetricKey(size: .bits256)
        return key.withUnsafeBytes { Data($0).base64EncodedString() }
    }

    public static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    public static func encrypt(_ plaintext: Data, base64Key: String) throws -> EncryptedEnvelope {
        guard let keyData = Data(base64Encoded: base64Key), keyData.count == 32 else {
            throw CocoaError(.coderInvalidValue)
        }
        let key = SymmetricKey(data: keyData)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw CocoaError(.coderInvalidValue)
        }
        return EncryptedEnvelope(ciphertext: combined.base64EncodedString())
    }

    public static func decrypt(_ envelope: EncryptedEnvelope, base64Key: String) throws -> Data {
        guard let keyData = Data(base64Encoded: base64Key), keyData.count == 32,
              let combined = Data(base64Encoded: envelope.ciphertext) else {
            throw CocoaError(.coderInvalidValue)
        }
        let key = SymmetricKey(data: keyData)
        let box = try AES.GCM.SealedBox(combined: combined)
        return try AES.GCM.open(box, using: key)
    }
}

public struct PhoneCompanionSnapshot: Codable, Sendable {
    public struct MobileClipboardEntry: Codable, Sendable {
        public let id: String
        public let source: String
        public let text: String
        public let isPinned: Bool

        public init(id: String, source: String, text: String, isPinned: Bool) {
            self.id = id
            self.source = source
            self.text = text
            self.isPinned = isPinned
        }
    }

    public let overallStatus: String
    public let workingCount: Int
    public let isAway: Bool
    public let batteryLevel: Int?
    public let isCharging: Bool
    public let sessions: [AgentEvent]
    public let clipboard: [MobileClipboardEntry]

    public init(
        overallStatus: String,
        workingCount: Int,
        isAway: Bool,
        batteryLevel: Int?,
        isCharging: Bool,
        sessions: [AgentEvent],
        clipboard: [MobileClipboardEntry]
    ) {
        self.overallStatus = overallStatus
        self.workingCount = workingCount
        self.isAway = isAway
        self.batteryLevel = batteryLevel
        self.isCharging = isCharging
        self.sessions = sessions
        self.clipboard = clipboard
    }
}

/// Lightweight local Wi-Fi / Tailscale HTTP server serving Vela's mobile web dashboard (`port 7879`).
/// Runs ONLY when the optional Phone Companion plugin is installed, protected by a random pairing token.
public final class PhoneCompanionServer: @unchecked Sendable {
    public typealias SnapshotProvider = @Sendable () async -> PhoneCompanionSnapshot
    public typealias ApprovalDecisionHandler = @Sendable (UUID, ApprovalDecision) async -> Bool

    private let port: UInt16
    private var pairingToken: String
    private let snapshotProvider: SnapshotProvider
    private let onApprovalDecision: ApprovalDecisionHandler?
    private let queue = DispatchQueue(label: "com.local.vela.phone-server", qos: .utility)
    private var listener: NWListener?

    public init(
        port: UInt16 = 7879,
        pairingToken: String,
        snapshotProvider: @escaping SnapshotProvider,
        onApprovalDecision: ApprovalDecisionHandler? = nil
    ) {
        self.port = port
        self.pairingToken = pairingToken
        self.snapshotProvider = snapshotProvider
        self.onApprovalDecision = onApprovalDecision
    }

    public func updateToken(_ token: String) {
        queue.sync {
            self.pairingToken = token
        }
    }

    public func start() throws {
        guard listener == nil else { return }
        let params = NWParameters.tcp
        let nwListener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        nwListener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }
        nwListener.start(queue: queue)
        self.listener = nwListener
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    /// Discovers the Mac's active Wi-Fi LAN IP (and optional Tailscale 100.x IP for 5G access).
    public static func detectNetworkAddresses() -> (lanIP: String?, tailscaleIP: String?) {
        var lanIP: String?
        var tailscaleIP: String?

        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return (nil, nil)
        }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let addr = current.pointee
            if addr.ifa_addr?.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: addr.ifa_name)
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr.ifa_addr, socklen_t(addr.ifa_addr.pointee.sa_len),
                               &hostname, socklen_t(hostname.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    let ipBytes = hostname.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                    let ip = String(decoding: ipBytes, as: UTF8.self)
                    if name == "en0" || name == "en1" {
                        lanIP = lanIP ?? ip
                    } else if name.hasPrefix("utun") && ip.hasPrefix("100.") {
                        tailscaleIP = tailscaleIP ?? ip
                    }
                }
            }
            ptr = addr.ifa_next
        }
        return (lanIP, tailscaleIP)
    }

    public static func extractQueryParam(_ name: String, from rawPath: String) -> String? {
        guard let comps = URLComponents(string: "http://localhost\(rawPath)"),
              let item = comps.queryItems?.first(where: { $0.name == name }) else {
            return nil
        }
        return item.value
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    /// Phones often send headers and body separately, so read until the request is whole.
    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { [weak self] data, _, ended, error in
            let request = buffer + (data ?? Data())
            guard let self, error == nil, request.count <= 32_768 else {
                connection.cancel()
                return
            }
            guard ParsedHTTPRequest.isComplete(request) else {
                if ended { connection.cancel() } else { self.receive(on: connection, buffer: request) }
                return
            }
            Task {
                let response = await self.buildResponse(rawData: request)
                connection.send(content: response, completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }
    }

    private func buildResponse(rawData: Data) async -> Data {
        guard let headerText = String(data: rawData, encoding: .utf8),
              let firstLine = headerText.components(separatedBy: "\r\n").first else {
            return Self.httpResponse(status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
        }

        let parts = firstLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            return Self.httpResponse(status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
        }

        let rawTarget = String(parts[1])
        let pathOnly = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget
        let providedToken = Self.extractQueryParam("token", from: rawTarget)
        let currentToken = queue.sync { self.pairingToken }

        guard providedToken == currentToken else {
            let denied = "Unauthorized — scan the QR code from Vela on your Mac."
            return Self.httpResponse(status: "401 Unauthorized", contentType: "text/plain; charset=utf-8", body: Data(denied.utf8))
        }

        switch pathOnly {
        case "/", "/index.html":
            let html = Self.mobileDashboardHTML(token: currentToken)
            return Self.httpResponse(status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8))

        case "/api/state":
            let snapshot = await snapshotProvider()
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let body = (try? encoder.encode(snapshot)) ?? Data("{}".utf8)
            return Self.httpResponse(status: "200 OK", contentType: "application/json; charset=utf-8", body: body)

        case "/api/approval":
            guard let parsed = ParsedHTTPRequest.parse(from: rawData),
                  let json = try? JSONSerialization.jsonObject(with: parsed.body) as? [String: Any],
                  let idStr = json["approvalId"] as? String,
                  let approvalId = UUID(uuidString: idStr),
                  let decisionStr = (json["decision"] as? String)?.lowercased() else {
                return Self.httpResponse(status: "400 Bad Request", contentType: "application/json", body: Data("{\"ok\":false}".utf8))
            }
            let decision: ApprovalDecision = (decisionStr == "allow") ? .allow : (decisionStr == "deny" ? .deny : .fallback)
            let handled = await onApprovalDecision?(approvalId, decision) ?? false
            let body = Data("{\"ok\":\(handled ? "true" : "false")}".utf8)
            return Self.httpResponse(status: "200 OK", contentType: "application/json; charset=utf-8", body: body)

        default:
            return Self.httpResponse(status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
        }
    }

    private static func httpResponse(status: String, contentType: String, body: Data) -> Data {
        let header = """
        HTTP/1.1 \(status)\r
        Content-Type: \(contentType)\r
        Content-Length: \(body.count)\r
        Cache-Control: no-store\r
        Connection: close\r
        \r\n
        """
        var out = Data(header.utf8)
        out.append(body)
        return out
    }

    /// Sleek, zero-dependency dark-glass mobile web app (PWA-friendly) served directly from the Mac.
    private static func mobileDashboardHTML(token: String) -> String {
        """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover" />
          <meta name="apple-mobile-web-app-capable" content="yes" />
          <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent" />
          <title>Vela Phone Companion</title>
          <style>
            :root { color-scheme: dark; }
            body { margin: 0; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; background: #090b10; color: #f8fafc; padding: 18px 16px 40px; }
            .top { display: flex; justify-content: space-between; align-items: center; margin-bottom: 18px; }
            .brand { display: flex; align-items: center; gap: 10px; font-weight: 600; font-size: 18px; }
            .dot { width: 10px; height: 10px; border-radius: 50%; background: #38bdf8; box-shadow: 0 0 10px #38bdf8; }
            .pill { font-size: 12px; padding: 4px 10px; border-radius: 999px; background: rgba(255,255,255,0.08); color: #cbd5e1; }
            h2 { font-size: 11px; letter-spacing: 0.08em; text-transform: uppercase; color: #64748b; margin: 18px 0 8px; }
            .card { background: rgba(255,255,255,0.05); border: 1px solid rgba(255,255,255,0.08); border-radius: 14px; padding: 12px 14px; margin-bottom: 8px; }
            .row { display: flex; justify-content: space-between; align-items: center; gap: 8px; }
            .src { font-size: 11px; font-weight: 600; color: #7dd3fc; }
            .title { font-size: 14px; font-weight: 600; margin-top: 3px; }
            .msg { font-size: 12.5px; color: #94a3b8; margin-top: 3px; line-height: 1.35; }
            .badge { font-size: 10px; font-weight: 600; padding: 2px 8px; border-radius: 999px; background: rgba(56,189,248,0.16); color: #7dd3fc; }
            .badge.done { background: rgba(52,211,153,0.16); color: #34d399; }
            .badge.needs_attention { background: rgba(251,191,36,0.18); color: #fbbf24; }
            .clip { cursor: pointer; }
            .clip:active { background: rgba(56,189,248,0.15); }
            .cmd { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 11px; background: rgba(0,0,0,0.45); border: 1px solid rgba(255,255,255,0.08); border-radius: 8px; padding: 7px 9px; margin-top: 8px; color: #e2e8f0; overflow-x: auto; white-space: pre-wrap; word-break: break-all; }
            .actions { display: flex; gap: 8px; margin-top: 10px; }
            .btn { flex: 1; border: none; border-radius: 10px; padding: 9px 12px; font-weight: 600; font-size: 13px; cursor: pointer; }
            .btn-allow { background: #34d399; color: #022c22; }
            .btn-deny { background: rgba(239,68,68,0.2); color: #fca5a5; border: 1px solid rgba(239,68,68,0.35); }
            .empty { font-size: 13px; color: #64748b; text-align: center; padding: 18px; }
            #toast { position: fixed; bottom: 20px; left: 50%; transform: translateX(-50%); background: #10b981; color: #022c22; font-weight: 600; font-size: 12px; padding: 8px 14px; border-radius: 999px; opacity: 0; transition: opacity 0.2s; pointer-events: none; }
          </style>
        </head>
        <body>
          <div class="top">
            <div class="brand"><div class="dot" id="dot"></div>Vela</div>
            <div class="pill" id="meta">Connecting…</div>
          </div>
          <h2>Live AI Agents</h2>
          <div id="sessions"><div class="empty">Waiting for Mac…</div></div>
          <h2>Mac Smart Clipboard</h2>
          <div id="clips"><div class="empty">Install Smart Clipboard in Vela to mirror copies here.</div></div>
          <div id="toast">Copied to phone!</div>
          <script>
            const TOKEN = "\(token)";
            function showToast(t) {
              const el = document.getElementById('toast');
              el.textContent = t; el.style.opacity = 1;
              setTimeout(() => el.style.opacity = 0, 1400);
            }
            async function copyText(t) {
              try { await navigator.clipboard.writeText(t); showToast('Copied to phone!'); } catch(e) {}
            }
            async function sendApproval(approvalId, decision) {
              try {
                const res = await fetch('/api/approval?token=' + encodeURIComponent(TOKEN), {
                  method: 'POST',
                  headers: { 'Content-Type': 'application/json' },
                  body: JSON.stringify({ approvalId, decision })
                });
                const out = await res.json();
                showToast(out.ok ? (decision === 'allow' ? 'Allowed on Mac!' : 'Denied on Mac') : 'Already resolved');
                refresh();
              } catch(e) { showToast('Failed to reach Mac'); }
            }
            function esc(s) { return String(s||'').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c])); }
            async function refresh() {
              try {
                const res = await fetch('/api/state?token=' + encodeURIComponent(TOKEN));
                const d = await res.json();
                const batt = d.batteryLevel != null ? (d.batteryLevel + '%' + (d.isCharging ? ' ⚡' : '')) : '';
                document.getElementById('meta').textContent = (d.workingCount > 0 ? d.workingCount + ' running' : d.overallStatus) + (batt ? ' · ' + batt : '');
                const dot = document.getElementById('dot');
                dot.style.background = d.workingCount > 0 ? '#38bdf8' : (d.overallStatus === 'done' ? '#34d399' : '#64748b');

                const sEl = document.getElementById('sessions');
                if (!d.sessions || !d.sessions.length) {
                  sEl.innerHTML = '<div class="empty">No active agent alerts yet.</div>';
                } else {
                  sEl.innerHTML = d.sessions.map(s => `
                    <div class="card">
                      <div class="row"><span class="src">${esc(s.sourceName)}</span><span class="badge ${esc(s.status)}">${esc(s.status)}</span></div>
                      <div class="title">${esc(s.title)}</div>
                      <div class="msg">${esc(s.message)}</div>
                      ${s.commandPreview ? `<div class="cmd">${esc(s.commandPreview)}</div>` : ''}
                      ${s.approvalId ? `<div class="actions"><button class="btn btn-deny" onclick="sendApproval('${esc(s.approvalId)}','deny')">Deny</button><button class="btn btn-allow" onclick="sendApproval('${esc(s.approvalId)}','allow')">✓ Allow</button></div>` : ''}
                    </div>`).join('');
                }

                const cEl = document.getElementById('clips');
                if (d.clipboard && d.clipboard.length) {
                  cEl.innerHTML = d.clipboard.map((c, i) => `
                    <div class="card clip" data-clip="${i}">
                      <div class="row"><span class="src">${esc(c.source)}</span><span class="src">Tap to copy</span></div>
                      <div class="msg" style="color:#e2e8f0">${esc(c.text.slice(0, 140))}</div>
                    </div>`).join('');
                  // Copied text never goes into the markup: it could be anything, a script included.
                  cEl.querySelectorAll('[data-clip]').forEach(el => { el.onclick = () => copyText(d.clipboard[el.dataset.clip].text); });
                }
              } catch (e) {
                document.getElementById('meta').textContent = 'Mac unreachable';
              }
            }
            refresh();
            setInterval(refresh, 2500);
          </script>
        </body>
        </html>
        """
    }
}
