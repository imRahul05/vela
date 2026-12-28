import AppKit
import Foundation
import VelaCore
import WebKit

/// One event from the LocalDrop page (see `src/lib/host-bridge.ts` in the LocalDrop repo).
enum LocalDropEvent {
    case ready(name: String, linked: Bool, keySessions: Bool)
    case connection(connected: Bool)
    case peers([LocalDropPeer])
    case keyCreated(key: String, link: String, expiresAt: Date)
    case keyJoined(key: String)
    case keyLeft
    case keyError(String)
    case linkCreated(code: String, expiresAt: Date?)
    case linkRequest(LocalDropLinkRequest)
    case linkDone(browser: String)
    case linkEnded(reason: String)
    case linkError(String)
    case filesPicked(requestId: String, count: Int)
    case sendError(requestId: String?, message: String)
    case transfer(LocalDropTransfer)
    case saved(fileName: String, url: URL)
    case saveFailed(fileName: String)
    case callDeclined(peerName: String)
    case loadFailed(String)
}

struct LocalDropPeer: Identifiable, Equatable {
    let id: String
    let name: String
    let deviceKind: String
    let os: String
    let browser: String
    /// "lan" (same network as seen by the server) or "key" (joined our pairing key).
    let scope: String
    let deviceId: String?

    /// Stays the same when the device switches to another tab, unlike `id`.
    var identity: String { deviceId ?? id }

    init?(_ raw: Any?) {
        guard let d = raw as? [String: Any], let id = d["id"] as? String, !id.isEmpty else { return nil }
        self.id = id
        self.name = (d["name"] as? String).map { String($0.prefix(40)) } ?? "Device"
        self.deviceKind = d["deviceKind"] as? String ?? "desktop"
        self.os = d["os"] as? String ?? ""
        self.browser = d["browser"] as? String ?? ""
        self.scope = d["scope"] as? String ?? "lan"
        self.deviceId = d["deviceId"] as? String
    }

    var subtitle: String {
        [os, browser].filter { !$0.isEmpty && $0 != "Unknown" }.joined(separator: " · ")
    }

    var symbol: String {
        switch deviceKind {
        case "mobile": return "iphone"
        case "tablet": return "ipad"
        default: return "laptopcomputer"
        }
    }
}

/// A browser asking to share this Mac's LocalDrop identity.
struct LocalDropLinkRequest: Equatable {
    let id: String
    let name: String
    let os: String
    let browser: String
    /// The browser shows the same number; the user compares them.
    let check: Int

    init?(_ d: [String: Any]) {
        guard let id = d["requestId"] as? String, !id.isEmpty, id.count <= 128,
              let check = ShareShelfLogic.linkCheckNumber(d["check"]) else { return nil }
        self.id = id
        self.check = check
        self.name = ShareShelfLogic.shortLabel(d["name"], max: 40, fallback: "Unnamed device")
        self.os = ShareShelfLogic.shortLabel(d["os"], max: 24, fallback: "Unknown system")
        self.browser = ShareShelfLogic.shortLabel(d["browser"], max: 24, fallback: "A browser")
    }
}

struct LocalDropTransfer: Identifiable, Equatable {
    enum Status: String { case waitingAccept = "waiting-accept", transferring, completed, declined, cancelled, error }

    let id: String
    let peerId: String
    let peerName: String
    let isText: Bool
    let isIncoming: Bool
    let fileName: String
    let fileSize: Int64
    let bytesTransferred: Int64
    let speedBps: Double
    let status: Status
    let text: String?
    let errorMessage: String?

    init?(_ raw: Any?) {
        guard let d = raw as? [String: Any], let id = d["transferId"] as? String,
              let status = Status(rawValue: d["status"] as? String ?? "") else { return nil }
        self.id = id
        self.peerId = d["peerId"] as? String ?? ""
        self.peerName = (d["peerName"] as? String).map { String($0.prefix(40)) } ?? "Device"
        self.isText = (d["itemKind"] as? String) == "text"
        self.isIncoming = (d["direction"] as? String) == "receive"
        self.fileName = ShareShelfLogic.sanitizedFileName(d["fileName"] as? String ?? "file")
        self.fileSize = Int64(ShareShelfLogic.byteCount(d["fileSize"]))
        self.bytesTransferred = Int64(ShareShelfLogic.byteCount(d["bytesTransferred"]))
        self.speedBps = ShareShelfLogic.byteCount(d["speedBps"])
        self.status = status
        // Peer text is untrusted: cap its length; the UI shows it verbatim, never as Markdown or a link.
        self.text = (d["textContent"] as? String).map { String($0.prefix(4_000)) }
        self.errorMessage = d["errorMessage"] as? String
    }

    var isFinished: Bool { status == .completed || status == .declined || status == .cancelled || status == .error }
}

/// Runs the deployed LocalDrop page in a tiny hidden WKWebView, only while it is needed.
/// Nothing exists (no web view, no WebKit processes, no socket) until `start()`.
@MainActor
final class LocalDropEngine: NSObject {
    private(set) var webView: WKWebView?
    private(set) var server: URL
    /// The notch panel's container view; the web view lives here at 2×2 pt so WebKit treats it as on screen.
    weak var hostView: NSView?
    var onEvent: ((LocalDropEvent) -> Void)?

    private var pendingPickURLs: [URL] = []
    private var fallbackFiles: [String: URL] = [:]
    private var downloadNames: [ObjectIdentifier: (name: String, url: URL)] = [:]
    private var activity: NSObjectProtocol?

    var isRunning: Bool { webView != nil }
    /// A received file is still being copied to Downloads.
    var isSaving: Bool { !downloadNames.isEmpty }

    init(server: URL) {
        self.server = server
        super.init()
    }

    // MARK: Lifecycle

    func start(server: URL) {
        if webView != nil, server == self.server { return }
        stop()
        self.server = server

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default() // keeps the device codename and trusted devices between runs
        config.applicationNameForUserAgent = "Vela"
        config.mediaTypesRequiringUserActionForPlayback = .all
        let controller = WKUserContentController()
        controller.addScriptMessageHandler(WeakScriptHandler(self), contentWorld: .page, name: "localdropHost")
        config.userContentController = controller

        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 2, height: 2), configuration: config)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.alphaValue = 0.01
        view.setAccessibilityElement(false)
        view.unregisterDraggedTypes() // drops belong to the shelf, never to the hidden page
        hostView?.addSubview(view)
        webView = view
        view.load(URLRequest(url: ShareShelfLogic.embedURL(server: server)))
    }

    func stop() {
        guard let view = webView else { return }
        view.stopLoading()
        view.configuration.userContentController.removeAllScriptMessageHandlers()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.removeFromSuperview()
        webView = nil
        pendingPickURLs = []
        fallbackFiles = [:]
        downloadNames = [:]
        setBusy(false)
    }

    /// Keeps App Nap away while a transfer runs.
    func setBusy(_ busy: Bool) {
        if busy, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "LocalDrop transfer")
        } else if !busy, let token = activity {
            ProcessInfo.processInfo.endActivity(token)
            activity = nil
        }
    }

    // MARK: Commands

    func command(_ name: String, _ payload: [String: Any] = [:], completion: ((Bool, Any?) -> Void)? = nil) {
        guard let webView else { completion?(false, nil); return }
        webView.callAsyncJavaScript(
            "if (!window.__localdropHost) { throw new Error('LocalDrop is not ready'); } return await window.__localdropHost.call(name, payload);",
            arguments: ["name": name, "payload": payload],
            in: nil,
            in: .page
        ) { result in
            switch result {
            case .success(let value): completion?(true, value)
            // `localizedDescription` only says "A JavaScript exception occurred"; the page's own message is in userInfo.
            case .failure(let error): completion?(false, (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)
            }
        }
    }

    /// Main route: the page clicks a hidden file input and `runOpenPanelWith` answers with these URLs.
    func pickFiles(_ urls: [URL], peerIds: [String], requestId: String, completion: @escaping (Bool, Any?) -> Void) {
        pendingPickURLs = urls
        command("pickFiles", ["peerIds": peerIds, "requestId": requestId]) { [weak self] ok, value in
            if !ok { self?.pendingPickURLs = [] }
            completion(ok, value)
        }
    }

    /// Fallback route (smaller files only): the page reads each file in chunks through the message handler.
    func sendViaFallback(_ urls: [URL], peerIds: [String], requestId: String, completion: @escaping (Bool, Any?) -> Void) {
        var descriptors: [[String: Any]] = []
        for url in urls {
            let token = UUID().uuidString
            fallbackFiles[token] = url
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            descriptors.append(["token": token, "name": url.lastPathComponent, "size": size, "type": ""])
        }
        command("readHostFiles", ["peerIds": peerIds, "files": descriptors, "requestId": requestId], completion: completion)
    }

    fileprivate func readChunk(token: String, offset: Int, length: Int) -> String? {
        guard let url = fallbackFiles[token], offset >= 0, length > 0, length <= 1_048_576,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: UInt64(offset))
            return try handle.read(upToCount: length)?.base64EncodedString()
        } catch {
            return nil
        }
    }

    // MARK: Events from the page

    fileprivate func handle(message: WKScriptMessage, reply: (Any?, String?) -> Void) {
        // Only the LocalDrop page itself, in the main frame, may talk to Vela.
        let origin = message.frameInfo.securityOrigin
        guard message.frameInfo.isMainFrame,
              ShareShelfLogic.isSameOrigin(scheme: origin.protocol, host: origin.host, port: origin.port, as: server),
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else {
            reply(nil, "rejected")
            return
        }

        switch type {
        case "read-chunk":
            let token = body["token"] as? String ?? ""
            let offset = (body["offset"] as? NSNumber)?.intValue ?? -1
            let length = (body["length"] as? NSNumber)?.intValue ?? 0
            if let chunk = readChunk(token: token, offset: offset, length: length) {
                reply(chunk, nil)
            } else {
                reply(nil, "unreadable")
            }
            return
        case "ready":
            onEvent?(.ready(name: (body["name"] as? String).map { String($0.prefix(40)) } ?? "This Mac",
                            linked: body["linked"] as? Bool ?? false,
                            keySessions: body["keySessions"] as? Bool ?? false))
        case "connection":
            onEvent?(.connection(connected: (body["status"] as? String) == "connected"))
        case "peers":
            let list = (body["peers"] as? [Any] ?? []).compactMap(LocalDropPeer.init)
            onEvent?(.peers(list))
        case "key-created":
            if let key = body["key"] as? String {
                let ms = (body["expiresAt"] as? NSNumber)?.doubleValue ?? (Date().timeIntervalSince1970 + 1_800) * 1000
                // Build the link ourselves from the server we trust, never from the page's text.
                let link = ShareShelfLogic.keyLink(server: server, key: key).absoluteString
                onEvent?(.keyCreated(key: key, link: link, expiresAt: Date(timeIntervalSince1970: ms / 1000)))
            }
        case "key-joined":
            onEvent?(.keyJoined(key: body["key"] as? String ?? ""))
        case "key-left":
            onEvent?(.keyLeft)
        case "key-error":
            onEvent?(.keyError(body["message"] as? String ?? "Pairing key error."))
        case "link-created":
            let expires = (body["expiresAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
            onEvent?(.linkCreated(code: body["code"] as? String ?? "", expiresAt: expires))
        case "link-request":
            if let request = LocalDropLinkRequest(body) { onEvent?(.linkRequest(request)) }
        case "link-done":
            onEvent?(.linkDone(browser: ShareShelfLogic.shortLabel(body["browser"], max: 24, fallback: "your browser")))
        case "link-ended":
            onEvent?(.linkEnded(reason: body["reason"] as? String ?? ""))
        case "link-error":
            onEvent?(.linkError(ShareShelfLogic.shortLabel(body["message"], max: 120, fallback: "LocalDrop couldn't link the browser.")))
        case "files-picked":
            onEvent?(.filesPicked(requestId: body["requestId"] as? String ?? "", count: (body["count"] as? NSNumber)?.intValue ?? 0))
        case "send-error":
            onEvent?(.sendError(requestId: body["requestId"] as? String, message: body["message"] as? String ?? "Could not send."))
        case "transfer":
            if let item = LocalDropTransfer(body["item"]) { onEvent?(.transfer(item)) }
        case "call-declined":
            onEvent?(.callDeclined(peerName: (body["peerName"] as? String).map { String($0.prefix(40)) } ?? "Someone"))
        default:
            break
        }
        reply(nil, nil)
    }

    // MARK: Downloads (received files)

    static var downloadFolder: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("LocalDrop", isDirectory: true)
    }
}

/// WKUserContentController retains its handlers; this keeps the engine free to deallocate.
@MainActor
private final class WeakScriptHandler: NSObject, WKScriptMessageHandlerWithReply {
    weak var engine: LocalDropEngine?
    init(_ engine: LocalDropEngine) {
        self.engine = engine
        super.init()
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        guard let engine else { replyHandler(nil, "gone"); return }
        engine.handle(message: message, reply: replyHandler)
    }
}

extension LocalDropEngine: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let url = navigationAction.request.url
        let scheme = url?.scheme?.lowercased() ?? ""
        if navigationAction.shouldPerformDownload {
            // Received files are blobs the page made. Nothing is ever downloaded from an address.
            decisionHandler(scheme == "blob" ? .download : .cancel)
            return
        }
        // Stay on the LocalDrop origin; blob/about/data are the page's own in-memory documents.
        if ShareShelfLogic.isSameOrigin(url, as: server) || scheme == "blob" || scheme == "about" || scheme == "data" {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        // A server that is down answers with a page of its own. That is a failed load, or the notch waits for ever.
        if navigationResponse.isForMainFrame, let status = (navigationResponse.response as? HTTPURLResponse)?.statusCode, status >= 400 {
            decisionHandler(.cancel)
            onEvent?(.loadFailed("LocalDrop's server isn't answering properly (error \(status)). Try again in a minute."))
            return
        }
        let isBlob = navigationResponse.response.url?.scheme?.lowercased() == "blob"
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : (isBlob ? .download : .cancel))
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // Not failures: a navigation that turned into a download or that we cancelled (102), or one replaced by another.
        let code = error as NSError
        if code.domain == "WebKitErrorDomain" && code.code == 102 || code.code == NSURLErrorCancelled { return }
        onEvent?(.loadFailed(error.localizedDescription))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onEvent?(.loadFailed("LocalDrop stopped unexpectedly."))
    }
}

extension LocalDropEngine: WKUIDelegate {
    /// The hidden file input: answer with the files the user dropped on the shelf.
    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        let urls = pendingPickURLs
        pendingPickURLs = []
        completionHandler(urls.isEmpty ? nil : urls)
    }

    /// Calls are not in the notch yet, so the hidden page never gets the camera or microphone.
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }
}

extension LocalDropEngine: WKDownloadDelegate {
    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
    ) {
        let folder = Self.downloadFolder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            onEvent?(.saveFailed(fileName: ShareShelfLogic.sanitizedFileName(suggestedFilename)))
            completionHandler(nil)
            return
        }
        let underway = Set(downloadNames.values.map(\.url.path)) // two files with one name can arrive together
        let destination = ShareShelfLogic.uniqueDestination(for: suggestedFilename, in: folder) {
            underway.contains($0.path) || FileManager.default.fileExists(atPath: $0.path)
        }
        downloadNames[ObjectIdentifier(download)] = (name: destination.lastPathComponent, url: destination)
        completionHandler(destination)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let entry = downloadNames.removeValue(forKey: ObjectIdentifier(download)) else { return }
        // Someone else's file: macOS should ask before it runs an app that came this way.
        var url = entry.url
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineAgentNameKey as String: "Vela",
                                       kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
        try? url.setResourceValues(values)
        // The page still holds its own copy on disk. Older LocalDrop servers don't know this command; that's fine.
        if let blob = download.originalRequest?.url?.absoluteString { command("releaseSaved", ["url": blob]) }
        onEvent?(.saved(fileName: entry.name, url: entry.url))
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let entry = downloadNames.removeValue(forKey: ObjectIdentifier(download))
        onEvent?(.saveFailed(fileName: entry?.name ?? "file"))
    }
}
