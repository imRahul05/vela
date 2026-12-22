import AppKit
import Foundation
import Observation
import VelaCore

/// State of the notch share shelf: Mac share options + LocalDrop on demand, and the Receive window.
/// Costs nothing while idle: no timers, no web view and no network until the user picks LocalDrop or presses Receive.
@MainActor
@Observable
final class ShareShelfModel {
    static let shared = ShareShelfModel()

    enum Screen: Equatable {
        case closed
        /// Mac share tiles + the two LocalDrop tiles.
        case picker
        /// LocalDrop, same Wi-Fi: devices that have LocalDrop open.
        case wifi
        /// LocalDrop, anywhere: pairing key, QR and link.
        case key
        /// Progress strip for the current outgoing batch.
        case sending
        /// Short confirmation ("Sent", "Handed to AirDrop", an error).
        case result
        /// Receive window: the Mac is visible to other devices.
        case receive
        /// Someone wants to send files (Accept / Decline).
        case incoming
        /// A text or link arrived.
        case text
        /// Link with my browser: waiting for the browser.
        case link
        /// A browser asks to be linked (Approve / Decline).
        case linkRequest
        /// "Unlink your browser?" and the wait that follows.
        case unlink
    }

    enum Engine: Equatable { case stopped, starting, connected, offline }

    struct ShelfResult: Equatable {
        var ok: Bool
        var title: String
        var detail: String
        var revealURL: URL?
    }

    struct Batch: Equatable {
        var peerIds: [String]
        var peerName: String
        var fileCount: Int
        var started: Date
        var transferIds: Set<String> = []
        var requestId: String
    }

    /// One press of "Link with my browser", until it succeeds, fails or is cancelled.
    struct LinkAttempt: Equatable {
        let id = UUID()
        /// `createLink` went to the page, so there may be a live code to cancel.
        var sent = false
        var code: String?
        var url: URL?
        var request: LocalDropLinkRequest?
        var approved = false
    }

    enum UnlinkStep: Equatable { case idle, asking, waiting, sent }

    // MARK: Visible state

    private(set) var screen: Screen = .closed
    /// Files being dragged or dropped onto the shelf.
    private(set) var files: [URL] = []
    /// A file drag is in progress and the pointer reached the notch.
    private(set) var isDragging = false
    private(set) var engine: Engine = .stopped
    private(set) var deviceName = ""
    private(set) var peers: [LocalDropPeer] = []
    struct PairingKey: Equatable {
        var code: String
        var link: URL
        var expires: Date
    }

    private(set) var pairingKey: PairingKey?
    private(set) var keyError: String?
    private(set) var batch: Batch?
    private(set) var transfers: [String: LocalDropTransfer] = [:]
    private(set) var result: ShelfResult?
    private(set) var receiveUntil: Date?
    private(set) var receivedText: LocalDropTransfer?
    private(set) var systemTiles: [SystemShareTile] = []
    private(set) var link: LinkAttempt?
    private(set) var unlinkStep: UnlinkStep = .idle
    private(set) var isLinked = UserDefaults.standard.bool(forKey: ShareShelfLogic.linkedKey) {
        didSet { UserDefaults.standard.set(isLinked, forKey: ShareShelfLogic.linkedKey) }
    }

    var shelfEnabled: Bool = UserDefaults.standard.object(forKey: ShareShelfLogic.shelfEnabledKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(shelfEnabled, forKey: ShareShelfLogic.shelfEnabledKey)
            if !shelfEnabled, screen == .picker { close() }
        }
    }

    /// Keeps LocalDrop loaded so files and texts can reach this Mac at any time. Off by default.
    var alwaysReady: Bool = UserDefaults.standard.bool(forKey: ShareShelfLogic.alwaysReadyKey) {
        didSet {
            UserDefaults.standard.set(alwaysReady, forKey: ShareShelfLogic.alwaysReadyKey)
            if alwaysReady { ensureEngine() } else { scheduleIdleShutdown() }
        }
    }

    var isReceiving: Bool { receiveUntil.map { $0 > Date() } ?? false }

    var serverURL: URL { ShareShelfLogic.resolvedServer(UserDefaults.standard.string(forKey: ShareShelfLogic.serverDefaultsKey)) }

    /// Incoming offers waiting for Accept / Decline, oldest first.
    var pendingOffers: [LocalDropTransfer] {
        transfers.values.filter { $0.isIncoming && !$0.isText && $0.status == .waitingAccept }.sorted { $0.id < $1.id }
    }

    /// Incoming files currently arriving.
    var activeIncoming: [LocalDropTransfer] {
        transfers.values.filter { $0.isIncoming && !$0.isText && $0.status == .transferring }
    }

    var batchTransfers: [LocalDropTransfer] {
        guard let batch else { return [] }
        return batch.transferIds.compactMap { transfers[$0] }
    }

    var batchProgress: Double {
        let items = batchTransfers
        let total = items.reduce(Int64(0)) { $0 + $1.fileSize }
        guard total > 0 else { return 0 }
        let done = items.reduce(Int64(0)) { $0 + ($1.status == .completed ? $1.fileSize : min($1.bytesTransferred, $1.fileSize)) }
        return min(1, Double(done) / Double(total))
    }

    var batchSpeed: Double { batchTransfers.filter { $0.status == .transferring }.reduce(0) { $0 + $1.speedBps } }

    var lanPeers: [LocalDropPeer] { peers.filter { $0.scope == "lan" } }

    // MARK: Wiring (set by NotchWindowController / ShareShelfController)

    let localDrop: LocalDropEngine
    let sharing = SystemShareServices()
    /// Called whenever the shelf opens or closes, so the panel can update click-through and dismiss monitors.
    @ObservationIgnored var onVisibilityChange: ((Bool) -> Void)?
    /// Asks the notch to get out of the way (collapse the hub, close the music card) before the shelf shows.
    @ObservationIgnored var prepareNotch: (() -> Void)?

    @ObservationIgnored private var idleTask: Task<Void, Never>?
    @ObservationIgnored private var receiveTask: Task<Void, Never>?
    @ObservationIgnored private var resultTask: Task<Void, Never>?
    @ObservationIgnored private var fallbackTask: Task<Void, Never>?
    @ObservationIgnored private var pendingKeyRequest = false
    /// Gives up on a link or unlink that gets no answer, and ends a link when its code expires.
    @ObservationIgnored private var linkTask: Task<Void, Never>?
    @ObservationIgnored private var dropArrived = false
    @ObservationIgnored private var keyPeersServed: Set<String> = []
    @ObservationIgnored private var screenBeforeIncoming: Screen = .closed

    private init() {
        localDrop = LocalDropEngine(server: ShareShelfLogic.resolvedServer(UserDefaults.standard.string(forKey: ShareShelfLogic.serverDefaultsKey)))
        localDrop.onEvent = { [weak self] event in self?.handle(event) }
        sharing.onFinish = { [weak self] serviceName, ok in self?.systemShareFinished(serviceName: serviceName, ok: ok) }
    }

    /// Called once at launch: honours "Always ready".
    func launch() {
        if alwaysReady { ensureEngine() }
    }

    // MARK: Opening and closing

    var isOpen: Bool { screen != .closed }

    /// A file drag reached the notch.
    func beginDrag(files urls: [URL]) {
        guard shelfEnabled, !urls.isEmpty, link == nil else { return }
        isDragging = true
        dropArrived = false
        files = urls
        systemTiles = sharing.tiles(for: urls)
        // Don't interrupt an Accept/Decline question or a running transfer: the drag only adds files to look at.
        if screen == .closed || screen == .result || screen == .receive || screen == .text {
            show(.picker)
        }
    }

    /// Any drop target on the shelf calls this before acting.
    func markDropped() {
        dropArrived = true
        isDragging = false
    }

    /// The mouse button came up (a moment ago, so SwiftUI's drop handlers have run).
    func endDrag() {
        guard isDragging || dropArrived else { return }
        let dropped = dropArrived
        isDragging = false
        dropArrived = false
        if !dropped, screen == .picker {
            files = []
            close()
        }
    }

    /// Files dropped on the shelf body (not on a tile): keep them and let the user pick.
    func dropOnShelf() {
        markDropped()
        if screen != .picker { show(.picker) }
    }

    func close() {
        resultTask?.cancel()
        if screen == .key, batch == nil { leaveKey() }
        let closingLink = screen == .link || screen == .linkRequest
        if closingLink { endLink() }
        if screen == .unlink { cancelUnlink() }
        isDragging = false
        show(.closed)
        if closingLink { showQueued() }
        if batch == nil { files = [] }
        scheduleIdleShutdown()
    }

    private func show(_ requested: Screen) {
        var next = requested
        // A live link is never hidden: offers, texts and results may cover it, and give it back afterwards.
        // Its Approve question is not covered at all, so another button can't slide in under the pointer.
        if let linkScreen {
            if linkScreen == .linkRequest, screen != .incoming {
                next = linkScreen
            } else if [.closed, .picker, .wifi, .key, .receive].contains(next) {
                next = linkScreen
            }
        }
        let wasOpen = screen != .closed
        if next != .closed, !wasOpen { prepareNotch?() }
        screen = next
        if wasOpen != (next != .closed) { onVisibilityChange?(next != .closed) }
    }

    /// Back arrow on the LocalDrop screens.
    func backToPicker() {
        guard batch == nil else { return }
        if screen == .key { leaveKey() }
        if files.isEmpty { close() } else { show(.picker) }
        scheduleIdleShutdown()
    }

    // MARK: Mac share options

    func share(with tile: SystemShareTile) {
        guard !files.isEmpty else { return }
        let urls = files
        show(.closed)
        files = []
        sharing.perform(tile, items: urls)
    }

    func showMoreSharing(anchor: NSView?) {
        guard !files.isEmpty, let anchor else { return }
        let urls = files
        sharing.showPicker(items: urls, anchor: anchor) { [weak self] in
            // The picker hands the file to the chosen app; the shelf can go.
            self?.files = []
            self?.show(.closed)
        }
    }

    private func systemShareFinished(serviceName: String, ok: Bool) {
        // macOS reports when the share finished (AirDrop, Mail and Messages do; some apps never report).
        showShelfResult(ShelfResult(ok: ok,
                          title: ok ? "Shared with \(serviceName)" : "\(serviceName) didn't finish",
                          detail: ok ? "" : "Nothing was sent."),
                   autoClose: 3)
    }

    // MARK: LocalDrop: sending

    func chooseWiFi() {
        ensureEngine()
        show(.wifi)
    }

    func chooseKey() {
        ensureEngine()
        keyError = nil
        show(.key)
        if pairingKey == nil {
            if engine == .connected { localDrop.command("createKey") } else { pendingKeyRequest = true }
        }
    }

    func send(to peer: LocalDropPeer) {
        startBatch(peerIds: [peer.id], peerName: peer.name)
    }

    func cancelBatch() {
        for item in batchTransfers where !item.isFinished {
            localDrop.command("cancel", ["transferId": item.id])
        }
        finishBatch(cancelled: true)
    }

    private func startBatch(peerIds: [String], peerName: String) {
        guard !files.isEmpty, batch == nil else { return }
        let requestId = UUID().uuidString
        let urls = files
        batch = Batch(peerIds: peerIds, peerName: peerName, fileCount: urls.count, started: Date(), requestId: requestId)
        show(.sending)
        localDrop.setBusy(true)
        localDrop.pickFiles(urls, peerIds: peerIds, requestId: requestId) { [weak self] ok, value in
            guard let self else { return }
            if !ok {
                self.failBatch((value as? String) ?? "LocalDrop couldn't take the files.")
                return
            }
            // If WebKit didn't hand the files to the page (no "files-picked" with a count), try the fallback route.
            self.fallbackTask?.cancel()
            self.fallbackTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled, let self, self.batch?.requestId == requestId, self.batch?.transferIds.isEmpty == true else { return }
                self.tryFallback(urls: urls, peerIds: peerIds, requestId: requestId)
            }
        }
    }

    private func tryFallback(urls: [URL], peerIds: [String], requestId: String) {
        let total = urls.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        guard total <= ShareShelfLogic.fallbackMaxBytes else {
            failBatch("LocalDrop couldn't open these files from the notch. Try a smaller file, or send it from the LocalDrop website.")
            return
        }
        localDrop.sendViaFallback(urls, peerIds: peerIds, requestId: requestId) { [weak self] ok, value in
            if !ok { self?.failBatch((value as? String) ?? "LocalDrop couldn't read the files.") }
        }
    }

    private func failBatch(_ message: String) {
        batch = nil
        localDrop.setBusy(!activeIncoming.isEmpty)
        showShelfResult(ShelfResult(ok: false, title: "Not sent", detail: message), autoClose: 6)
    }

    private func finishBatch(cancelled: Bool = false) {
        guard let batch else { return }
        let items = batchTransfers
        let sent = items.filter { $0.status == .completed }.count
        let declined = items.contains { $0.status == .declined }
        let failed = items.first { $0.status == .error }
        self.batch = nil
        for id in batch.transferIds { transfers[id] = nil }
        files = []
        if pairingKey != nil { leaveKey() }
        localDrop.setBusy(!activeIncoming.isEmpty)
        if cancelled {
            showShelfResult(ShelfResult(ok: false, title: "Cancelled", detail: ""), autoClose: 2)
        } else if sent == items.count, sent > 0 {
            showShelfResult(ShelfResult(ok: true, title: sent == 1 ? "Sent to \(batch.peerName)" : "\(sent) files sent to \(batch.peerName)", detail: ""), autoClose: 3)
        } else if declined {
            showShelfResult(ShelfResult(ok: false, title: "\(batch.peerName) declined", detail: sent > 0 ? "\(sent) of \(items.count) files went through." : ""), autoClose: 4)
        } else {
            showShelfResult(ShelfResult(ok: false, title: "Not sent", detail: failed?.errorMessage ?? "The transfer stopped."), autoClose: 6)
        }
    }

    // MARK: LocalDrop: receiving

    /// Makes this Mac visible to other LocalDrop devices for 10 minutes.
    func startReceiving() {
        ensureEngine()
        claimActive()
        receiveUntil = Date().addingTimeInterval(ShareShelfLogic.receiveWindow)
        receiveTask?.cancel()
        receiveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(ShareShelfLogic.receiveWindow))
            guard !Task.isCancelled else { return }
            self?.stopReceiving()
        }
        if screen == .closed || screen == .result || (screen == .picker && files.isEmpty) { show(.receive) }
    }

    func stopReceiving() {
        receiveTask?.cancel()
        receiveTask = nil
        receiveUntil = nil
        if screen == .receive { show(.closed) }
        scheduleIdleShutdown()
    }

    func showReceiveCard() {
        if isReceiving {
            claimActive()
            show(.receive)
        } else {
            startReceiving()
        }
    }

    /// Asks that files for this identity come to Vela rather than the linked browser. Older servers answer
    /// "Unknown command", which is fine to ignore.
    private func claimActive() {
        if engine == .connected { localDrop.command("active") }
    }

    func accept(_ offers: [LocalDropTransfer]) {
        for offer in offers {
            localDrop.command("accept", ["transferId": offer.id])
            transfers[offer.id] = nil // comes back as "transferring"
        }
        localDrop.setBusy(true)
        returnFromIncoming()
    }

    func decline(_ offers: [LocalDropTransfer]) {
        for offer in offers {
            localDrop.command("decline", ["transferId": offer.id])
            transfers[offer.id] = nil
        }
        returnFromIncoming()
    }

    /// Back to what the shelf showed before the offer, once no offer is left.
    private func returnFromIncoming() {
        guard screen == .incoming, pendingOffers.isEmpty else { return }
        let back = screenBeforeIncoming
        screenBeforeIncoming = .closed
        if back == .link || back == .linkRequest { show(linkScreen ?? .closed) }
        else if back == .receive, !isReceiving { show(.closed) }
        else { show(back) }
        scheduleIdleShutdown()
    }

    func copyReceivedText() {
        guard let text = receivedText?.text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        receivedText = nil
        showShelfResult(ShelfResult(ok: true, title: "Copied", detail: ""), autoClose: 1.5)
    }

    func dismissText() {
        receivedText = nil
        show(isReceiving ? .receive : .closed)
    }

    func revealShelfResult() {
        if let url = result?.revealURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        close()
    }

    // MARK: Link with my browser

    var isLinking: Bool { link != nil }

    private var linkScreen: Screen? {
        guard let link else { return nil }
        return link.request != nil && !link.approved ? .linkRequest : .link
    }

    /// The user pressed "Link with my browser".
    func linkBrowser() {
        if let linkScreen {
            prepareNotch?()
            show(linkScreen)
            return
        }
        guard batch == nil, pendingOffers.isEmpty else { return }
        cancelUnlink()
        resultTask?.cancel()
        ensureEngine()
        link = LinkAttempt()
        prepareNotch?()
        show(.link)
        failLink(after: 30, title: "LocalDrop didn't answer", detail: "Check your internet connection and try again.")
        if engine == .connected { sendCreateLink() }
    }

    func copyLink() {
        guard let url = link?.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    func approveLink() {
        guard let attempt = link, let request = attempt.request, !attempt.approved else { return }
        link?.approved = true
        localDrop.command("approveLink", ["requestId": request.id]) { [weak self] ok, value in
            if !ok { self?.linkCommandFailed(attempt.id, value) }
        }
        show(.link)
        showQueued()
    }

    func declineLink() {
        guard let request = link?.request, link?.approved == false else { return }
        localDrop.command("declineLink", ["requestId": request.id])
        let text = ShareShelfLogic.linkEndedText("declined")
        finishLink(ShelfResult(ok: false, title: text.title, detail: text.detail))
    }

    private func sendCreateLink() {
        guard let attempt = link, !attempt.sent else { return }
        link?.sent = true
        localDrop.command("createLink") { [weak self] ok, value in
            if !ok { self?.linkCommandFailed(attempt.id, value) }
        }
    }

    private func linkCreated(code: String, expiresAt: Date?) {
        // Only the answer to the user's own press opens the browser, and only once.
        guard let attempt = link, attempt.sent, attempt.code == nil else { return }
        guard let url = ShareShelfLogic.browserLink(server: localDrop.server, code: code) else {
            finishLink(ShelfResult(ok: false, title: "Couldn't link", detail: "LocalDrop sent a code Vela can't read."))
            return
        }
        link?.code = code
        link?.url = url
        // The server's clock may differ from this Mac's, and a bad value must not keep the engine loaded for hours.
        let lifetime = min(max(expiresAt?.timeIntervalSinceNow ?? 600, 60), 30 * 60)
        let expired = ShareShelfLogic.linkEndedText("expired")
        failLink(after: lifetime, title: expired.title, detail: expired.detail)
        NSWorkspace.shared.open(url)
    }

    private func linkRequested(_ request: LocalDropLinkRequest) {
        // One question per attempt: a second request can't swap what Approve applies to.
        guard let attempt = link, attempt.code != nil, attempt.request == nil, !attempt.approved else { return }
        link?.request = request
        prepareNotch?()
        if screen != .incoming { show(.linkRequest) }
    }

    /// Drops the pending link and, if the page may hold a live code, cancels it.
    private func endLink(cancelOnPage: Bool = true) {
        guard let attempt = link else { return }
        linkTask?.cancel()
        link = nil
        if cancelOnPage, attempt.sent { localDrop.command("cancelLink") }
        scheduleIdleShutdown()
    }

    private func finishLink(_ outcome: ShelfResult, cancelOnPage: Bool = true) {
        guard link != nil else { return }
        endLink(cancelOnPage: cancelOnPage)
        showShelfResult(outcome, autoClose: 6)
    }

    private func failLink(after seconds: Double, title: String, detail: String) {
        linkTask?.cancel()
        linkTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.finishLink(ShelfResult(ok: false, title: title, detail: detail))
        }
    }

    private func linkCommandFailed(_ id: UUID, _ value: Any?) {
        guard link?.id == id else { return }
        let message = value as? String
        finishLink(ShelfResult(ok: false, title: "Couldn't link",
                               detail: ShareShelfLogic.isUnknownCommand(message)
                                   ? "This LocalDrop server doesn't support linking yet."
                                   : ShareShelfLogic.shortLabel(message, max: 120, fallback: "LocalDrop couldn't link the browser.")))
    }

    /// Offers and texts that waited while the Approve question or the link screen was up.
    private func showQueued() {
        if !pendingOffers.isEmpty {
            screenBeforeIncoming = screen
            show(.incoming)
        } else if receivedText != nil {
            show(.text)
        }
    }

    // MARK: Unlink

    func askUnlink() {
        guard link == nil, batch == nil, pendingOffers.isEmpty else { return }
        resultTask?.cancel()
        unlinkStep = .asking
        prepareNotch?()
        show(.unlink)
    }

    func confirmUnlink() {
        guard unlinkStep == .asking else { return }
        ensureEngine()
        unlinkStep = .waiting
        linkTask?.cancel()
        linkTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.finishUnlink(ShelfResult(ok: false, title: "Couldn't unlink", detail: "LocalDrop didn't answer. Try again."))
        }
        if engine == .connected { sendUnlink() }
    }

    private func sendUnlink() {
        guard unlinkStep == .waiting else { return }
        unlinkStep = .sent
        localDrop.command("unlink") { [weak self] ok, value in
            // Ended already (a `link-error`, the time limit or Cancel): the next `ready` says what is true.
            guard let self, self.unlinkStep == .sent else { return }
            // The page resolves `false` when it couldn't save the new identity.
            let unlinked = ok && value as? Bool == true
            if unlinked { self.isLinked = false }
            let detail = ShareShelfLogic.isUnknownCommand(value as? String)
                ? "This LocalDrop server doesn't support linking yet." : "LocalDrop couldn't unlink. Try again."
            self.finishUnlink(unlinked ? ShelfResult(ok: true, title: "Unlinked", detail: "Your browser is its own device again.")
                                 : ShelfResult(ok: false, title: "Couldn't unlink", detail: detail))
        }
    }

    private func finishUnlink(_ outcome: ShelfResult) {
        guard unlinkStep == .waiting || unlinkStep == .sent else { return }
        cancelUnlink()
        showShelfResult(outcome, autoClose: 5)
        scheduleIdleShutdown()
    }

    private func cancelUnlink() {
        guard unlinkStep != .idle else { return }
        linkTask?.cancel()
        unlinkStep = .idle
    }

    // MARK: Engine lifecycle

    private func ensureEngine() {
        idleTask?.cancel()
        idleTask = nil
        if !localDrop.isRunning {
            engine = .starting
            peers = []
            localDrop.start(server: serverURL)
        }
    }

    /// LocalDrop closes itself after 2 minutes with nothing to do.
    private func scheduleIdleShutdown() {
        idleTask?.cancel()
        guard localDrop.isRunning else { return }
        idleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(ShareShelfLogic.idleShutdown))
            guard !Task.isCancelled, let self else { return }
            self.idleTask = nil
            if self.canStopEngine { self.stopEngine() } else if !self.alwaysReady { self.scheduleIdleShutdown() }
        }
    }

    private var canStopEngine: Bool {
        !alwaysReady && !isReceiving && batch == nil && activeIncoming.isEmpty && pendingOffers.isEmpty
            && link == nil && unlinkStep != .waiting && unlinkStep != .sent && screen != .unlink
            && screen != .wifi && screen != .key && screen != .sending && screen != .incoming
    }

    private func stopEngine() {
        endLink()
        cancelUnlink()
        localDrop.stop()
        engine = .stopped
        peers = []
        pairingKey = nil
        pendingKeyRequest = false
        keyPeersServed = []
        transfers = [:]
    }

    private func leaveKey() {
        guard pairingKey != nil || pendingKeyRequest else { return }
        pendingKeyRequest = false
        pairingKey = nil
        keyPeersServed = []
        localDrop.command("leaveKey")
    }

    private func showShelfResult(_ r: ShelfResult, autoClose seconds: Double) {
        result = r
        show(.result)
        resultTask?.cancel()
        resultTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.screen == .result else { return }
            self.result = nil
            if self.receivedText != nil { self.show(.text) }
            else if !self.pendingOffers.isEmpty { self.show(.incoming) }
            else { self.show(.closed) }
            self.scheduleIdleShutdown()
        }
    }

    // MARK: Events

    private func handle(_ event: LocalDropEvent) {
        switch event {
        case .ready(let name, let linked):
            deviceName = name
            isLinked = linked
        case .connection(let connected):
            engine = connected ? .connected : .offline
            if connected, pendingKeyRequest {
                pendingKeyRequest = false
                localDrop.command("createKey")
            }
            if connected {
                // A page that loads while WebKit counts it as hidden registers behind its siblings.
                if isReceiving { claimActive() }
                sendCreateLink()
                sendUnlink()
            } else if link?.sent == true {
                finishLink(ShelfResult(ok: false, title: "Connection lost", detail: "Nothing was linked. Try again."))
            }
        case .peers(let list):
            peers = list
            sendToNewKeyPeers()
        case .keyCreated(let key, let link, let expires):
            if let url = URL(string: link) { pairingKey = PairingKey(code: key, link: url, expires: expires) }
            keyError = nil
        case .keyJoined:
            break
        case .keyLeft:
            pairingKey = nil
        case .keyError(let message):
            keyError = message
            pairingKey = nil
        case .linkCreated(let code, let expiresAt):
            linkCreated(code: code, expiresAt: expiresAt)
        case .linkRequest(let request):
            linkRequested(request)
        case .linkDone(let browser):
            isLinked = true
            finishLink(ShelfResult(ok: true, title: "Linked with \(browser)", detail: "Both now appear to others as one device."),
                       cancelOnPage: false)
        case .linkEnded(let reason):
            let text = ShareShelfLogic.linkEndedText(reason)
            finishLink(ShelfResult(ok: false, title: text.title, detail: text.detail), cancelOnPage: false)
        case .linkError(let message):
            finishLink(ShelfResult(ok: false, title: "Couldn't link", detail: message))
            finishUnlink(ShelfResult(ok: false, title: "Couldn't unlink", detail: message))
        case .filesPicked(let requestId, let count):
            if count > 0, batch?.requestId == requestId { fallbackTask?.cancel() }
        case .sendError(let requestId, let message):
            if requestId == nil || batch?.requestId == requestId { failBatch(message) }
        case .transfer(let item):
            ingest(item)
        case .saved(let name, let url):
            if activeIncoming.isEmpty { localDrop.setBusy(batch != nil) }
            showShelfResult(ShelfResult(ok: true, title: "Saved \(name)", detail: "In Downloads › LocalDrop", revealURL: url), autoClose: 5)
        case .saveFailed(let name):
            showShelfResult(ShelfResult(ok: false, title: "Couldn't save \(name)", detail: "Check that Vela may write to your Downloads folder."), autoClose: 6)
        case .callDeclined(let peerName):
            if screen == .closed || screen == .receive {
                showShelfResult(ShelfResult(ok: false, title: "\(peerName) called", detail: "Calls aren't in the notch yet, so LocalDrop declined it."), autoClose: 5)
            }
        case .loadFailed(let message):
            engine = .offline
            if batch != nil { failBatch(message) }
            finishLink(ShelfResult(ok: false, title: "Couldn't link", detail: message))
            finishUnlink(ShelfResult(ok: false, title: "Couldn't unlink", detail: message))
        }
        if engine != .stopped, screen == .closed, idleTask == nil, !alwaysReady { scheduleIdleShutdown() }
    }

    private func ingest(_ item: LocalDropTransfer) {
        transfers[item.id] = item

        // Outgoing items created after the batch started belong to it.
        if var b = batch, !item.isIncoming, !item.isText, b.peerIds.contains(item.peerId) {
            if !b.transferIds.contains(item.id) {
                b.transferIds.insert(item.id)
                batch = b
                fallbackTask?.cancel()
            }
            let items = batchTransfers
            if items.count >= b.fileCount * b.peerIds.count, items.allSatisfy(\.isFinished) {
                finishBatch()
            }
            return
        }

        if item.isIncoming, item.isText, item.status == .completed {
            receivedText = item
            if screen != .sending && screen != .incoming { show(.text) }
            return
        }

        if item.isIncoming, !item.isText, item.status == .waitingAccept, screen != .incoming {
            screenBeforeIncoming = (screen == .result || screen == .text) ? .closed : screen
            show(.incoming)
        }
        if item.isIncoming, !item.isText, item.status == .transferring { localDrop.setBusy(true) }
        if item.isIncoming, item.isFinished, item.status != .completed, screen == .incoming, pendingOffers.isEmpty {
            returnFromIncoming()
        }
        // Drop finished items we no longer need so the dictionary stays small.
        if item.isFinished, batch == nil || !(batch?.transferIds.contains(item.id) ?? false) {
            transfers[item.id] = nil
        }
    }

    /// "Anywhere, with a key": when the other device joins, the offer goes out by itself.
    private func sendToNewKeyPeers() {
        guard screen == .key, pairingKey != nil, batch == nil, !files.isEmpty else { return }
        guard let joined = peers.first(where: { $0.scope == "key" && !keyPeersServed.contains($0.id) }) else { return }
        keyPeersServed.insert(joined.id)
        startBatch(peerIds: [joined.id], peerName: joined.name)
    }
}
