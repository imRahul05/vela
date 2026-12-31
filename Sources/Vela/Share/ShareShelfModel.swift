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
        var urls: [URL]
        /// To the device that joined with our key: it goes on with the card closed.
        var isKey: Bool
        var identity: String?
        /// Said with the result, e.g. that the key link had to be closed first.
        var note: String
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
    /// True when the Key / Sending card was opened by hovering the right notch wing (auto-hides when pointer leaves).
    var keyCardOpenedByHover = false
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
    /// Files waiting for someone to open the link. They outlive the card and other drags.
    private(set) var keyQueue: [URL] = []
    /// A key was asked for and hasn't arrived.
    private(set) var isMakingKey = false
    /// The signaling connection dropped during a key session; the page rejoins by itself.
    private(set) var isReconnecting = false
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

    /// Devices for the "Same Wi-Fi" list. One that also joined our key is reported as "key" only, so it is listed too:
    /// it used to vanish from here the moment it was paired.
    var nearbyPeers: [LocalDropPeer] { peers.filter { $0.scope == "lan" } + keyPeers }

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
    /// Devices on this key that nothing goes to unasked: already sent to, or there before the files.
    @ObservationIgnored private var keyServed: Set<String> = []
    /// One-shot: a key that never arrives, expiry, or the quiet time after the last transfer.
    @ObservationIgnored private var keyTask: Task<Void, Never>?
    @ObservationIgnored private var rejoinTask: Task<Void, Never>?
    @ObservationIgnored private var lastKeyTransfer: Date?
    @ObservationIgnored private var departedTask: Task<Void, Never>?
    /// The loaded page rejoins its key after a reconnect (and encrypts only for key peers).
    @ObservationIgnored private var pageKeepsKeys = false
    /// Shown once the card is free, so a result never replaces a drag or a question.
    @ObservationIgnored private var queuedResult: ShelfResult?
    @ObservationIgnored private var screenBeforeIncoming: Screen = .closed
    /// The page failed to load or its process died. It never comes back by itself.
    @ObservationIgnored private var pageIsDead = false
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadAttempts = 0

    private init() {
        localDrop = LocalDropEngine(server: ShareShelfLogic.resolvedServer(UserDefaults.standard.string(forKey: ShareShelfLogic.serverDefaultsKey)))
        localDrop.onEvent = { [weak self] event in self?.handle(event) }
        sharing.onFinish = { [weak self] serviceName, ok, detail in
            self?.systemShareFinished(serviceName: serviceName, ok: ok, detail: detail)
        }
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
        // With a key session the card only hides: the key and the waiting files stay.
        if screen == .key, !hasKeySession { discardKeyQueue() }
        let closingLink = screen == .link || screen == .linkRequest
        if closingLink { endLink() }
        if screen == .unlink { cancelUnlink() }
        isDragging = false
        show(.closed)
        if closingLink { showQueued() }
        if batch == nil { files = [] }
        showQueuedResult()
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
        if next != .key && next != .sending { keyCardOpenedByHover = false }
        let wasOpen = screen != .closed
        if next != .closed, !wasOpen { prepareNotch?() }
        screen = next
        if wasOpen != (next != .closed) { onVisibilityChange?(next != .closed) }
    }

    /// Back arrow on the LocalDrop screens.
    func backToPicker() {
        if screen == .key { close(); return }
        guard batch == nil else { return }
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
        showQueuedResult()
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

    private func systemShareFinished(serviceName: String, ok: Bool, detail: String? = nil) {
        // macOS reports when the share finished (AirDrop, Mail and Messages do; Tier 2/3 connectors supply a hint).
        let title = ok ? (detail != nil ? "Opened \(serviceName)" : "Shared with \(serviceName)") : "\(serviceName) didn't finish"
        let body = detail ?? (ok ? "" : "Nothing was sent.")
        showShelfResult(ShelfResult(ok: ok, title: title, detail: body), autoClose: detail != nil ? 4 : 3)
    }

    // MARK: LocalDrop: sending

    func chooseWiFi() {
        ensureEngine()
        show(.wifi)
    }

    /// Reuses the live key, and adds these files to the ones waiting for it.
    func chooseKey() {
        ensureEngine()
        keyError = nil
        // Waiting files go by themselves only to someone who joins after them. Whoever is on the key
        // already is sent to by hand, so a forwarded link doesn't collect later files.
        if !files.isEmpty {
            keyServed.formUnion(peers.filter { $0.scope == "key" }.map(\.identity))
        }
        keyQueue = ShareShelfLogic.queued(keyQueue, adding: files)
        files = []
        show(.key)
        if pairingKey == nil {
            if !isMakingKey { requestKey() }
        } else {
            scheduleKeyDeadline()
            sendQueueToNewcomer()
        }
    }

    func send(to peer: LocalDropPeer) {
        guard !files.isEmpty, batch == nil else { return }
        if peer.scope == "key" {
            sendToKeyPeer(peer)
            return
        }
        var note = ""
        // An older page would encrypt this with our key, and the other device has no key.
        if hasKeySession, !pageKeepsKeys {
            endKeySession(.byUser)
            note = "Your key link was closed first: this LocalDrop server can't do both."
        }
        startBatch(files, to: peer, isKey: false, note: note, present: true)
    }

    /// The picker's one-drop tile: these files, straight to the device holding our key.
    func sendToKeyPeer(_ peer: LocalDropPeer) {
        guard !files.isEmpty, batch == nil else { return }
        keyServed.insert(peer.identity)
        startBatch(files, to: peer, isKey: true, present: true)
    }

    func cancelBatch() {
        for item in batchTransfers where !item.isFinished {
            localDrop.command("cancel", ["transferId": item.id])
        }
        finishBatch(cancelled: true)
    }

    private func startBatch(_ urls: [URL], to peer: LocalDropPeer, isKey: Bool, note: String = "", present: Bool) {
        guard !urls.isEmpty, batch == nil else { return }
        let requestId = UUID().uuidString
        let peerIds = [peer.id]
        batch = Batch(peerIds: peerIds, peerName: peer.name, fileCount: urls.count, started: Date(), requestId: requestId,
                      urls: urls, isKey: isKey, identity: peer.identity, note: note)
        if present { show(.sending) }
        localDrop.setBusy(true)
        localDrop.pickFiles(urls, peerIds: peerIds, requestId: requestId) { [weak self] ok, value in
            guard let self, self.batch?.requestId == requestId else { return }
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
        guard let batch else { return }
        let items = batchTransfers
        fallbackTask?.cancel()
        self.batch = nil
        if files == batch.urls { files = [] }
        localDrop.setBusy(!activeIncoming.isEmpty)
        report(ShelfResult(ok: false, title: "Not sent", detail: message + requeue(batch, items)), autoClose: 6)
        afterTransfer()
    }

    /// A key transfer that broke off (the other device locked, closed the page or lost its connection): what didn't
    /// arrive waits for the link again. Without this the link stayed open with nothing left to give.
    private func requeue(_ batch: Batch, _ items: [LocalDropTransfer]) -> String {
        guard batch.isKey, hasKeySession else { return "" }
        let arrived = Set(items.filter { $0.status == .completed }.map(\.fileName))
        let unsent = batch.urls.filter { !arrived.contains(ShareShelfLogic.sanitizedFileName($0.lastPathComponent)) }
        guard !unsent.isEmpty else { return "" }
        keyQueue = ShareShelfLogic.queued(unsent, adding: keyQueue)
        // Gone: it gets them by itself when it comes back. Still there: the key card has a button, so a transfer that
        // cannot work isn't tried for ever.
        if let identity = batch.identity, !peers.contains(where: { $0.identity == identity }) { keyServed.remove(identity) }
        return " The link still works, and the files are waiting."
    }

    private func finishBatch(cancelled: Bool = false) {
        guard let batch else { return }
        let items = batchTransfers
        let sent = items.filter { $0.status == .completed }.count
        let declined = items.contains { $0.status == .declined }
        let failed = items.first { $0.status == .error }
        fallbackTask?.cancel()
        self.batch = nil
        for id in batch.transferIds { transfers[id] = nil }
        if files == batch.urls { files = [] }
        localDrop.setBusy(!activeIncoming.isEmpty)
        if cancelled {
            report(ShelfResult(ok: false, title: "Cancelled", detail: batch.note), autoClose: 2)
        } else if sent == items.count, sent > 0 {
            report(ShelfResult(ok: true, title: sent == 1 ? "Sent to \(batch.peerName)" : "\(sent) files sent to \(batch.peerName)", detail: batch.note), autoClose: batch.note.isEmpty ? 3 : 6)
        } else if declined {
            report(ShelfResult(ok: false, title: "\(batch.peerName) declined", detail: sent > 0 ? "\(sent) of \(items.count) files went through." : batch.note), autoClose: 4)
        } else {
            report(ShelfResult(ok: false, title: "Not sent", detail: (failed?.errorMessage ?? "The transfer stopped.") + (failed == nil ? "" : requeue(batch, items))), autoClose: 6)
        }
        afterTransfer()
    }

    /// The key session goes on: restart its quiet time and give waiting files to a newcomer.
    private func afterTransfer() {
        guard hasKeySession else { return }
        lastKeyTransfer = Date()
        scheduleKeyDeadline()
        sendQueueToNewcomer()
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
        // Unlinking changes this Mac's identity, which the key was made with.
        if hasKeySession {
            let unsent = keyQueue.count
            endKeySession(.byUser)
            if unsent > 0 { queuedResult = ShelfResult(ok: false, title: "Your key link was closed", detail: "Nothing was sent.") }
        }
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
        reloadTask?.cancel()
        if pageIsDead { localDrop.stop() }
        pageIsDead = false
        if !localDrop.isRunning {
            engine = .starting
            peers = []
            localDrop.start(server: serverURL)
        }
    }

    /// Tries again by itself while something is waiting for LocalDrop: after 5 s, 10 s, 20 s … up to 5 minutes.
    /// Pressing Receive or picking a LocalDrop tile tries again at once.
    private func reloadLater() {
        pageIsDead = true
        reloadTask?.cancel()
        let delay = min(300, 5 * pow(2, Double(min(reloadAttempts, 6))))
        reloadAttempts += 1
        reloadTask = Task { @MainActor [weak self] in
            self?.localDrop.stop() // here, not inside WebKit's own callback
            try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(delay / 5))
            guard !Task.isCancelled, let self else { return }
            if self.alwaysReady || self.isReceiving || self.screen == .wifi || self.screen == .key { self.ensureEngine() }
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
            && !hasKeySession && !localDrop.isSaving
            && screen != .wifi && screen != .key && screen != .sending && screen != .incoming
    }

    private func stopEngine() {
        endLink()
        cancelUnlink()
        endKeySession(.byUser)
        localDrop.stop()
        engine = .stopped
        peers = []
        pageKeepsKeys = false
        transfers = [:]
    }

    // MARK: Key session

    var hasKeySession: Bool { pairingKey != nil || isMakingKey }

    /// The devices that joined with our key and are connected.
    var keyPeers: [LocalDropPeer] {
        guard pairingKey != nil, !isReconnecting else { return [] }
        return peers.filter { $0.scope == "key" }
    }

    /// The key card with a session, or the progress of what is going out.
    func openKeySession(byHover: Bool = false) {
        guard hasKeySession, screen != .incoming else { return }
        if byHover, isOpen { return }
        keyCardOpenedByHover = byHover
        resultTask?.cancel()
        prepareNotch?()
        show(batch == nil ? .key : .sending)
    }

    func endSession() {
        // The session goes first, so cancelling can't hand the waiting files to a newcomer.
        let sending = batch?.isKey == true
        endKeySession(.byUser)
        if sending { cancelBatch() }
    }

    /// A fresh code. The waiting files move to it.
    func newKey() {
        guard batch == nil, hasKeySession else { return }
        localDrop.command("leaveKey")
        pairingKey = nil
        isReconnecting = false
        keyServed = []
        lastKeyTransfer = nil
        rejoinTask?.cancel()
        requestKey()
    }

    private func requestKey() {
        isMakingKey = true
        if engine == .connected { localDrop.command("createKey") } else { pendingKeyRequest = true }
        keyTask?.cancel()
        keyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            self?.endKeySession(.failed)
        }
    }

    private func keyCreated(code: String, link: String, expires: Date) {
        guard hasKeySession, let url = URL(string: link) else { return }
        isMakingKey = false
        keyError = nil
        // The server's clock may differ from this Mac's.
        let lifetime = min(max(expires.timeIntervalSinceNow, 60), 30 * 60)
        pairingKey = PairingKey(code: code, link: url, expires: Date().addingTimeInterval(lifetime))
        scheduleKeyDeadline()
        sendQueueToNewcomer()
    }

    private func sendQueueToNewcomer() {
        guard batch == nil, !keyQueue.isEmpty, pairingKey != nil, !isReconnecting else { return }
        let joined = keyPeers
        guard let target = ShareShelfLogic.keyAutoTarget(connected: joined.map(\.identity), served: keyServed),
              let peer = joined.first(where: { $0.identity == target }) else { return }
        sendQueue(to: peer)
    }

    /// The waiting files, to one device on the key.
    func sendQueue(to peer: LocalDropPeer) {
        guard batch == nil, !keyQueue.isEmpty else { return }
        let urls = keyQueue.filter { FileManager.default.fileExists(atPath: $0.path) }
        keyQueue = []
        guard !urls.isEmpty else {
            report(ShelfResult(ok: false, title: "Not sent", detail: "The waiting files were moved or deleted."), autoClose: 6)
            return
        }
        keyServed.insert(peer.identity)
        // In the background unless the key card is what's showing.
        startBatch(urls, to: peer, isKey: true, present: screen == .key)
    }

    private var departedBatch: Batch? {
        guard let batch, engine == .connected, !isReconnecting,
              !peers.contains(where: { $0.identity == batch.identity }) else { return nil }
        return batch
    }

    /// A transfer to a device that left can never finish, and would block every later one. The bytes go
    /// directly between the two, so it only counts as dead once nothing has moved for a while.
    private func watchForDepartedPeer() {
        guard let batch = departedBatch else {
            departedTask?.cancel()
            departedTask = nil
            return
        }
        guard departedTask == nil else { return }
        let moved = batchTransfers.reduce(Int64(0)) { $0 + $1.bytesTransferred }
        departedTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self else { return }
            self.departedTask = nil
            guard self.departedBatch?.requestId == batch.requestId else { return }
            if self.batchTransfers.reduce(Int64(0), { $0 + $1.bytesTransferred }) != moved {
                self.watchForDepartedPeer()
            } else {
                for item in self.batchTransfers where !item.isFinished { self.localDrop.command("cancel", ["transferId": item.id]) }
                self.failBatch("\(batch.peerName) left before it finished.")
            }
        }
    }

    private func scheduleKeyDeadline() {
        guard let key = pairingKey else { return }
        let end = ShareShelfLogic.keyDeadline(expires: key.expires, lastTransfer: lastKeyTransfer,
                                              queued: keyQueue.count, busy: batch != nil || !activeIncoming.isEmpty)
        keyTask?.cancel()
        keyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.keyDeadlineReached()
        }
    }

    private func keyDeadlineReached() {
        guard let key = pairingKey else { return }
        let expired = Date() >= key.expires
        if !expired, batch != nil || !activeIncoming.isEmpty {
            scheduleKeyDeadline()
            return
        }
        // A transfer under way finishes on its own; an offer nobody accepted does not outlive its link.
        if expired, batch?.isKey == true, !batchTransfers.contains(where: { $0.status == .transferring }) {
            for item in batchTransfers where !item.isFinished { localDrop.command("cancel", ["transferId": item.id]) }
            endKeySession(.expired)
            failBatch("The link expired before it was accepted.")
            return
        }
        endKeySession(expired ? .expired : .quiet)
    }

    private func endKeySession(_ reason: ShareShelfLogic.KeyEnd) {
        guard hasKeySession else { return }
        let unsent = keyQueue.count
        keyTask?.cancel()
        rejoinTask?.cancel()
        localDrop.command("leaveKey")
        pairingKey = nil
        isMakingKey = false
        pendingKeyRequest = false
        isReconnecting = false
        keyServed = []
        lastKeyTransfer = nil
        keyQueue = []
        if let text = ShareShelfLogic.keyEndedText(reason, unsent: unsent) {
            let outcome = ShelfResult(ok: false, title: text.title, detail: text.detail)
            // A transfer under way keeps its card; this follows its result.
            if batch != nil { queuedResult = outcome } else { report(outcome, autoClose: 8) }
        } else if screen == .key {
            show(.closed)
        }
        scheduleIdleShutdown()
    }

    private func discardKeyQueue() {
        keyQueue = []
        keyError = nil
    }

    /// Shows a result now, or keeps it while a drag, a choice or a question has the card.
    private func report(_ result: ShelfResult, autoClose seconds: Double) {
        if isDragging || [.picker, .wifi, .unlink, .link, .linkRequest].contains(screen) {
            queuedResult = result
        } else {
            showShelfResult(result, autoClose: seconds)
        }
    }

    private func showQueuedResult() {
        guard let next = queuedResult, !isDragging, screen == .closed else { return }
        queuedResult = nil
        showShelfResult(next, autoClose: 6)
    }

    private func showShelfResult(_ r: ShelfResult, autoClose seconds: Double) {
        result = r
        show(.result)
        resultTask?.cancel()
        resultTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.screen == .result else { return }
            self.result = nil
            if let next = self.queuedResult {
                self.queuedResult = nil
                self.showShelfResult(next, autoClose: 6)
            } else if self.receivedText != nil { self.show(.text) }
            else if !self.pendingOffers.isEmpty { self.show(.incoming) }
            else { self.show(.closed) }
            self.scheduleIdleShutdown()
        }
    }

    // MARK: Events

    private func handle(_ event: LocalDropEvent) {
        switch event {
        case .ready(let name, let linked, let keySessions):
            deviceName = name
            isLinked = linked
            pageKeepsKeys = keySessions
            if isReconnecting, !keySessions { endKeySession(.lost) }
        case .connection(let connected):
            engine = connected ? .connected : .offline
            if connected {
                reloadAttempts = 0
                if pendingKeyRequest {
                    pendingKeyRequest = false
                    localDrop.command("createKey")
                }
                if isReconnecting {
                    // The rejoin answers at once; silence means the link is dead.
                    rejoinTask?.cancel()
                    rejoinTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(20))
                        guard !Task.isCancelled else { return }
                        self?.endKeySession(.lost)
                    }
                }
            } else if pairingKey != nil {
                // An older page doesn't rejoin, and its server has already dropped the key.
                if pageKeepsKeys { isReconnecting = true } else { endKeySession(.lost) }
            } else if isMakingKey {
                pendingKeyRequest = true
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
            watchForDepartedPeer()
            sendQueueToNewcomer()
        case .keyCreated(let key, let link, let expires):
            keyCreated(code: key, link: link, expires: expires)
        case .keyJoined(let code):
            guard isReconnecting, code == pairingKey?.code else { break }
            isReconnecting = false
            rejoinTask?.cancel()
            scheduleKeyDeadline()
        case .keyLeft:
            // Our own leaving clears the key first, so this one was the page's doing.
            if pairingKey != nil { endKeySession(.lost) }
        case .keyError(let message):
            keyError = message
            if let key = pairingKey {
                endKeySession(Date() >= key.expires.addingTimeInterval(-60) ? .expired : .lost)
            } else if isMakingKey {
                isMakingKey = false
                pendingKeyRequest = false
                keyTask?.cancel()
                if screen != .key {
                    discardKeyQueue()
                    report(ShelfResult(ok: false, title: "Couldn't make a link", detail: message), autoClose: 6)
                }
            }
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
            afterTransfer()
        case .saveFailed(let name):
            showShelfResult(ShelfResult(ok: false, title: "Couldn't save \(name)", detail: "Check that Vela may write to your Downloads folder."), autoClose: 6)
        case .callDeclined(let peerName):
            if screen == .closed || screen == .receive {
                showShelfResult(ShelfResult(ok: false, title: "\(peerName) called", detail: "Calls aren't in the notch yet, so LocalDrop declined it."), autoClose: 5)
            }
        case .loadFailed(let message):
            engine = .offline
            endKeySession(.lost)
            if batch != nil { failBatch(message) }
            finishLink(ShelfResult(ok: false, title: "Couldn't link", detail: message))
            finishUnlink(ShelfResult(ok: false, title: "Couldn't unlink", detail: message))
            peers = []
            transfers = [:]
            reloadLater()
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
}
