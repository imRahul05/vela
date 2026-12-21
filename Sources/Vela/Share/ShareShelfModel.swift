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
        guard shelfEnabled, !urls.isEmpty else { return }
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
        isDragging = false
        show(.closed)
        if batch == nil { files = [] }
        scheduleIdleShutdown()
    }

    private func show(_ next: Screen) {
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
        if isReceiving { show(.receive) } else { startReceiving() }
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
        if back == .receive, !isReceiving { show(.closed) } else { show(back) }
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
            && screen != .wifi && screen != .key && screen != .sending && screen != .incoming
    }

    private func stopEngine() {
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
        case .ready(let name):
            deviceName = name
        case .connection(let connected):
            engine = connected ? .connected : .offline
            if connected, pendingKeyRequest {
                pendingKeyRequest = false
                localDrop.command("createKey")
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
