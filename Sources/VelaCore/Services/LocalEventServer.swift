import Foundation
import Network

public struct ParsedHTTPRequest: Sendable, Equatable {
    public let method: String
    public let path: String
    public let headers: [String: String]
    public let body: Data

    public init(method: String, path: String, headers: [String: String], body: Data) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
    }

    public static func parse(from rawData: Data) -> ParsedHTTPRequest? {
        let separator = Data("\r\n\r\n".utf8)
        let headerRange: Range<Data.Index>
        let bodyStart: Data.Index

        if let range = rawData.range(of: separator) {
            headerRange = rawData.startIndex..<range.lowerBound
            bodyStart = range.upperBound
        } else {
            headerRange = rawData.startIndex..<rawData.endIndex
            bodyStart = rawData.endIndex
        }

        guard let headerString = String(data: rawData[headerRange], encoding: .utf8) else {
            return nil
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0]).uppercased()
        let fullPath = String(parts[1])
        let path = fullPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? fullPath

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        let body = bodyStart < rawData.endIndex ? Data(rawData[bodyStart...]) : Data()
        return ParsedHTTPRequest(method: method, path: path, headers: headers, body: body)
    }
}

public struct HTTPResponsePayload: Sendable {
    public let statusCode: Int
    public let statusText: String
    public let body: Data

    public init(statusCode: Int, statusText: String, jsonObject: some Encodable) {
        self.statusCode = statusCode
        self.statusText = statusText
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        self.body = (try? encoder.encode(jsonObject)) ?? Data("{}".utf8)
    }

    public func serialized() -> Data {
        let header = """
        HTTP/1.1 \(statusCode) \(statusText)\r
        Content-Type: application/json; charset=utf-8\r
        Content-Length: \(body.count)\r
        Connection: close\r
        \r\n
        """
        var data = Data(header.utf8)
        data.append(body)
        return data
    }
}

public enum ApprovalDecision: String, Codable, Sendable {
    case allow
    case deny
    case fallback
}

/// Coordinates async 1-click Allow/Deny decisions between the Notch UI and a waiting CLI hook (`POST /approval`).
public actor PendingApprovalBroker {
    private var waiters: [UUID: CheckedContinuation<ApprovalDecision, Never>] = [:]
    private var expiredIds: [UUID] = []

    public init() {}

    public func waitForDecision(id: UUID, timeoutSeconds: Double = ApprovalAlertGuard.pendingWindow) async -> ApprovalDecision {
        await withTaskGroup(of: ApprovalDecision.self) { group in
            group.addTask {
                await withCheckedContinuation { continuation in
                    Task { await self.store(id: id, continuation: continuation) }
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await self.expire(id: id)
                return .fallback
            }
            let first = await group.next() ?? .fallback
            group.cancelAll()
            return first
        }
    }

    private func store(id: UUID, continuation: CheckedContinuation<ApprovalDecision, Never>) {
        waiters[id] = continuation
    }

    /// Resumes the waiting hook. Returns false when no request was waiting (already answered or expired).
    @discardableResult
    public func resolve(id: UUID, decision: ApprovalDecision) -> Bool {
        guard let continuation = waiters.removeValue(forKey: id) else { return false }
        continuation.resume(returning: decision)
        return true
    }

    private func expire(id: UUID) {
        guard resolve(id: id, decision: .fallback) else { return }
        expiredIds.append(id)
        if expiredIds.count > 64 { expiredIds.removeFirst(expiredIds.count - 64) }
    }

    /// True when the broker gave up on this request before any decision arrived.
    public func wasExpired(id: UUID) -> Bool { expiredIds.contains(id) }
}

/// Zero-dependency, event-driven localhost HTTP server using Apple's Network.framework.
/// Consumes ~0% CPU when idle and binds strictly to 127.0.0.1.
public final class LocalEventServer: @unchecked Sendable {
    public typealias EventHandler = @Sendable (AgentEvent) async -> Void
    public typealias StatusProvider = @Sendable () async -> StatusSnapshot

    public struct StatusSnapshot: Codable, Sendable {
        public let status: AgentStatus
        public let eventCount: Int
        public let latestEvent: AgentEvent?
        public let isAway: Bool

        public init(status: AgentStatus, eventCount: Int, latestEvent: AgentEvent?, isAway: Bool) {
            self.status = status
            self.eventCount = eventCount
            self.latestEvent = latestEvent
            self.isAway = isAway
        }
    }

    private let port: UInt16
    private let registry: AdapterRegistry
    private let approvalBroker: PendingApprovalBroker
    private let onEvent: EventHandler
    private let statusProvider: StatusProvider
    private let queue = DispatchQueue(label: "com.local.vela.event-server", qos: .utility)
    private var listener: NWListener?

    public init(
        port: UInt16 = 7878,
        registry: AdapterRegistry,
        approvalBroker: PendingApprovalBroker = PendingApprovalBroker(),
        onEvent: @escaping EventHandler,
        statusProvider: @escaping StatusProvider
    ) {
        self.port = port
        self.registry = registry
        self.approvalBroker = approvalBroker
        self.onEvent = onEvent
        self.statusProvider = statusProvider
    }

    public func start() throws {
        guard listener == nil else { return }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host("127.0.0.1"),
            port: NWEndpoint.Port(rawValue: port)!
        )
        let nwListener = try NWListener(using: params)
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

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveAll(on: connection, buffer: Data())
    }

    private func receiveAll(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var updated = buffer
            if let data {
                updated.append(data)
            }

            if error != nil {
                connection.cancel()
                return
            }

            if self.isRequestComplete(updated) || isComplete {
                Task {
                    let response = await self.route(rawData: updated)
                    connection.send(content: response.serialized(), completion: .contentProcessed { _ in
                        connection.cancel()
                    })
                }
            } else if updated.count < 512_000 {
                self.receiveAll(on: connection, buffer: updated)
            } else {
                connection.cancel()
            }
        }
    }

    private func isRequestComplete(_ data: Data) -> Bool {
        guard let parsed = ParsedHTTPRequest.parse(from: data) else { return false }
        if let contentLengthStr = parsed.headers["content-length"],
           let expectedLength = Int(contentLengthStr) {
            return parsed.body.count >= expectedLength
        }
        return true
    }

    private func route(rawData: Data) async -> HTTPResponsePayload {
        guard let request = ParsedHTTPRequest.parse(from: rawData) else {
            return HTTPResponsePayload(statusCode: 400, statusText: "Bad Request", jsonObject: ["error": "Malformed HTTP request"])
        }

        switch (request.method, request.path) {
        case ("GET", "/health"):
            struct HealthPayload: Encodable {
                let ok: Bool
                let service: String
            }
            return HTTPResponsePayload(statusCode: 200, statusText: "OK", jsonObject: HealthPayload(ok: true, service: "vela"))

        case ("GET", "/status"):
            let snapshot = await statusProvider()
            return HTTPResponsePayload(statusCode: 200, statusText: "OK", jsonObject: snapshot)

        case ("GET", "/diagnostics/meeting-audio"):
            return HTTPResponsePayload(statusCode: 200, statusText: "OK", jsonObject: SystemAudioDiagnostics.snapshot())

        case ("GET", "/adapters"):
            let descriptors = await registry.allDescriptors()
            return HTTPResponsePayload(statusCode: 200, statusText: "OK", jsonObject: descriptors)

        case ("POST", "/event"):
            do {
                let headerAdapter = request.headers["x-vela-adapter"]
                let event = try await registry.normalizeEvent(rawData: request.body, headerAdapterId: headerAdapter)
                await onEvent(event)
                return HTTPResponsePayload(statusCode: 200, statusText: "OK", jsonObject: [
                    "accepted": "true",
                    "id": event.id.uuidString,
                    "adapter": event.adapterId
                ])
            } catch {
                return HTTPResponsePayload(statusCode: 400, statusText: "Bad Request", jsonObject: [
                    "error": "Invalid event payload: \(error.localizedDescription)"
                ])
            }

        case ("POST", "/approval"):
            do {
                let headerAdapter = request.headers["x-vela-adapter"]
                let rawEvent = try await registry.normalizeEvent(rawData: request.body, headerAdapterId: headerAdapter)
                let approvalId = UUID()
                let event = rawEvent.withApprovalId(approvalId)
                await onEvent(event)

                let decision = await approvalBroker.waitForDecision(id: approvalId, timeoutSeconds: ApprovalAlertGuard.pendingWindow)
                return Self.approvalResponse(for: decision, adapterId: event.adapterId)
            } catch {
                return HTTPResponsePayload(statusCode: 200, statusText: "OK", jsonObject: [String: String]())
            }

        default:
            return HTTPResponsePayload(statusCode: 404, statusText: "Not Found", jsonObject: ["error": "Not found"])
        }
    }

    private static func approvalResponse(for decision: ApprovalDecision, adapterId: String) -> HTTPResponsePayload {
        if decision == .fallback {
            return HTTPResponsePayload(statusCode: 200, statusText: "OK", jsonObject: [String: String]())
        }
        if adapterId == "claude-code" {
            struct ClaudeDecisionBody: Encodable {
                let behavior: String
                let message: String?
            }
            struct ClaudeHookSpecific: Encodable {
                let hookEventName: String
                let decision: ClaudeDecisionBody
            }
            struct ClaudePermissionResponse: Encodable {
                let hookSpecificOutput: ClaudeHookSpecific
            }
            let payload = ClaudePermissionResponse(
                hookSpecificOutput: ClaudeHookSpecific(
                    hookEventName: "PermissionRequest",
                    decision: ClaudeDecisionBody(
                        behavior: decision == .allow ? "allow" : "deny",
                        message: decision == .deny ? "Denied from Vela notch." : nil
                    )
                )
            )
            return HTTPResponsePayload(statusCode: 200, statusText: "OK", jsonObject: payload)
        }
        return HTTPResponsePayload(statusCode: 200, statusText: "OK", jsonObject: [
            "decision": decision == .allow ? "allow" : "deny"
        ])
    }
}
