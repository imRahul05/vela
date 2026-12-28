import Foundation

public struct RelayDeliveryResult: Sendable, Equatable {
    public let relayName: String
    public let succeeded: Bool
    public let message: String

    public init(relayName: String, succeeded: Bool, message: String) {
        self.relayName = relayName
        self.succeeded = succeeded
        self.message = message
    }
}

/// Extensible relay interface for 5G / remote phone notifications (ntfy, Telegram, encrypted Vercel webhook).
public protocol AlertRelay: Sendable {
    var name: String { get }
    @discardableResult
    func dispatch(event: AgentEvent) async -> RelayDeliveryResult
}

/// Free 5G push notification relay using ntfy.sh (zero cost, no account required).
public struct NtfyRelay: AlertRelay {
    public let name = "ntfy.sh"
    public let topic: String
    public let serverBaseURL: String

    public init(topic: String, serverBaseURL: String = "https://ntfy.sh") {
        self.topic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        self.serverBaseURL = serverBaseURL
    }

    @discardableResult
    public func dispatch(event: AgentEvent) async -> RelayDeliveryResult {
        guard !topic.isEmpty,
              let url = URL(string: "\(serverBaseURL)/\(topic)") else {
            return RelayDeliveryResult(relayName: name, succeeded: false, message: "Invalid ntfy topic.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("\(event.sourceName): \(event.title)", forHTTPHeaderField: "Title")
        request.setValue(event.priority == .urgent ? "high" : "default", forHTTPHeaderField: "Priority")
        request.setValue(event.status == .done ? "white_check_mark" : "bell", forHTTPHeaderField: "Tags")
        request.httpBody = Data(event.message.utf8)
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                return RelayDeliveryResult(relayName: name, succeeded: true, message: "Delivered to ntfy (\(topic))!")
            }
            return RelayDeliveryResult(relayName: name, succeeded: false, message: "ntfy rejected the request — double-check your topic name.")
        } catch {
            return RelayDeliveryResult(relayName: name, succeeded: false, message: "Could not reach ntfy.sh (\(error.localizedDescription)).")
        }
    }
}

/// Free 5G push notification relay using a personal Telegram Bot (@BotFather).
public struct TelegramRelay: AlertRelay {
    public let name = "Telegram"
    public let botToken: String
    public let chatId: String

    public init(botToken: String, chatId: String) {
        self.botToken = botToken.trimmingCharacters(in: .whitespacesAndNewlines)
        self.chatId = chatId.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    public func dispatch(event: AgentEvent) async -> RelayDeliveryResult {
        guard !botToken.isEmpty, !chatId.isEmpty,
              let url = URL(string: "https://api.telegram.org/bot\(botToken)/sendMessage") else {
            return RelayDeliveryResult(relayName: name, succeeded: false, message: "Enter both Bot Token and numeric Chat ID.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let icon = event.status == .done ? "✅" : (event.status == .needsAttention ? "⚠️" : "🔔")
        let text = "\(icon) \(event.sourceName) — \(event.title)\n\(event.message)"
        let payload: [String: String] = [
            "chat_id": chatId,
            "text": text // plain: Telegram refuses the whole message when Markdown doesn't parse, e.g. "my_project"
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                return RelayDeliveryResult(relayName: name, succeeded: true, message: "Delivered to Telegram!")
            }
            let rawError = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["description"] as? String ?? ""
            let lower = rawError.lowercased()
            if lower.contains("chat not found") || lower.contains("initiate") || lower.contains("blocked") || (response as? HTTPURLResponse)?.statusCode == 403 {
                return RelayDeliveryResult(relayName: name, succeeded: false, message: "Telegram couldn't deliver — open your bot in Telegram, tap Start, and verify your numeric Chat ID.")
            }
            if (response as? HTTPURLResponse)?.statusCode == 401 || lower.contains("unauthorized") {
                return RelayDeliveryResult(relayName: name, succeeded: false, message: "Invalid Telegram Bot Token — double-check the token from @BotFather.")
            }
            return RelayDeliveryResult(relayName: name, succeeded: false, message: rawError.isEmpty ? "Telegram delivery failed." : "Telegram: \(rawError)")
        } catch {
            return RelayDeliveryResult(relayName: name, succeeded: false, message: "Could not reach Telegram (\(error.localizedDescription)).")
        }
    }
}

/// End-to-end AES-256-GCM encrypted webhook relay for a free Vercel / Cloudflare endpoint.
/// Plaintext never leaves your Mac; only your phone (with the key in `#key=...`) can decrypt it.
public struct EncryptedWebhookRelay: AlertRelay {
    public let name = "Encrypted Webhook"
    public let endpointURL: URL
    public let base64Key: String
    public let bearerToken: String?

    public init(endpointURL: URL, base64Key: String, bearerToken: String? = nil) {
        self.endpointURL = endpointURL
        self.base64Key = base64Key
        self.bearerToken = bearerToken
    }

    @discardableResult
    public func dispatch(event: AgentEvent) async -> RelayDeliveryResult {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let plaintext = try? encoder.encode(event),
              let envelope = try? VelaCrypto.encrypt(plaintext, base64Key: base64Key),
              let body = try? encoder.encode(envelope) else {
            return RelayDeliveryResult(relayName: name, succeeded: false, message: "Encryption failed.")
        }
        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = bearerToken, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                return RelayDeliveryResult(relayName: name, succeeded: true, message: "Encrypted event delivered to webhook!")
            }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            return RelayDeliveryResult(relayName: name, succeeded: false, message: "Webhook returned HTTP \(code).")
        } catch {
            return RelayDeliveryResult(relayName: name, succeeded: false, message: "Webhook unreachable (\(error.localizedDescription)).")
        }
    }
}

public actor RelayDispatcher {
    private var relays: [any AlertRelay] = []

    public init() {}

    public func replaceAll(with newRelays: [any AlertRelay]) {
        self.relays = newRelays
    }

    public func register(_ relay: any AlertRelay) {
        relays.append(relay)
    }

    public func clear() {
        relays.removeAll()
    }

    public func activeRelayNames() -> [String] {
        relays.map(\.name)
    }

    @discardableResult
    public func forwardIfConfigured(event: AgentEvent) async -> [RelayDeliveryResult] {
        guard !relays.isEmpty else { return [] }
        var results: [RelayDeliveryResult] = []
        for relay in relays {
            let result = await relay.dispatch(event: event)
            results.append(result)
        }
        return results
    }
}
