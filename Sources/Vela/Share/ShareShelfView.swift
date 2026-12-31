import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers
import VelaCore

/// The card that drops out of the notch: Mac share options + LocalDrop, the Receive window and incoming items.
/// Each screen has a fixed height so the notch panel can report the clickable area without measuring.
struct ShareShelfView: View {
    @Bindable var model: ShareShelfModel
    let topGap: CGFloat
    let reduceMotion: Bool

    static let width: CGFloat = 420
    private static let cornerRadius: CGFloat = 24

    static func height(for model: ShareShelfModel) -> CGFloat {
        switch model.screen {
        case .closed: return 0
        case .picker: return 236 + 48 * CGFloat(pickerPeers(model).count)
        case .wifi: return 244
        case .key: return 236
        case .sending: return 112
        case .result: return 84
        case .receive: return 164
        case .incoming: return 140
        case .text: return 156
        case .link: return 164
        case .linkRequest: return 196
        case .unlink: return 120
        }
    }

    /// One row per device on our key. A third one and up is on the "Same Wi-Fi" list.
    private static func pickerPeers(_ model: ShareShelfModel) -> ArraySlice<LocalDropPeer> {
        model.batch == nil ? model.keyPeers.prefix(2) : []
    }

    private var isOpen: Bool { model.screen != .closed }
    private var height: CGFloat { Self.height(for: model) }
    private var accent: Color { Color(hex: "#6EA8FF") }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        Color.clear
            .frame(width: Self.width, height: isOpen ? height : 0)
            .glassEffect(.regular.tint(Color.black.opacity(0.6)), in: shape)
            .overlay(alignment: .top) {
                if isOpen {
                    content
                        .padding(16)
                        .frame(width: Self.width, height: height, alignment: .top)
                        .transition(.opacity)
                }
            }
            .clipShape(shape)
            .shadow(color: .black.opacity(isOpen ? 0.3 : 0), radius: 12, y: 4)
            .padding(.top, isOpen ? topGap : 0)
            .opacity(isOpen ? 1 : 0)
            .allowsHitTesting(isOpen)
            // Files dropped anywhere on the card (not on a tile) are kept so the user can pick.
            .onDrop(of: [UTType.fileURL], isTargeted: nil) { _ in
                model.dropOnShelf()
                return true
            }
            .animation(VelaMotion.morph(reduceMotion: reduceMotion), value: model.screen)
            .animation(VelaMotion.morph(reduceMotion: reduceMotion), value: height)
            .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var content: some View {
        switch model.screen {
        case .closed: EmptyView()
        case .picker: pickerScreen
        case .wifi: wifiScreen
        case .key: keyScreen
        case .sending: sendingScreen
        case .result: resultScreen
        case .receive: receiveScreen
        case .incoming: incomingScreen
        case .text: textScreen
        case .link: linkScreen
        case .linkRequest: linkRequestScreen
        case .unlink: unlinkScreen
        }
    }

    // MARK: Picker

    private var pickerScreen: some View {
        VStack(alignment: .leading, spacing: 10) {
            fileHeader(trailing: model.isDragging ? "Drop it on where it should go" : nil)

            sectionLabel("From your Mac's share menu")
            if model.systemTiles.count > 6 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.systemTiles) { tile in
                            SystemTileView(tile: tile, isDragging: model.isDragging, fixedWidth: 62) {
                                if tile.kind == .more { model.showMoreSharing(anchor: moreAnchor.view) } else { model.share(with: tile) }
                            }
                            .background { if tile.kind == .more { AnchorView(box: moreAnchor) } }
                        }
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ForEach(model.systemTiles) { tile in
                        SystemTileView(tile: tile, isDragging: model.isDragging, fixedWidth: nil) {
                            if tile.kind == .more { model.showMoreSharing(anchor: moreAnchor.view) } else { model.share(with: tile) }
                        }
                        .background { if tile.kind == .more { AnchorView(box: moreAnchor) } }
                    }
                }
            }

            sectionLabel("LocalDrop · to any phone, tablet or browser")
            ForEach(Self.pickerPeers(model)) { peer in
                PeerRow(peer: peer, note: "Joined with your key") { model.sendToKeyPeer(peer) }
            }
            HStack(spacing: 8) {
                WideTile(symbol: "wifi", title: "Same Wi-Fi", subtitle: "Devices with LocalDrop open", isDragging: model.isDragging) {
                    model.chooseWiFi()
                }
                WideTile(symbol: "key.fill", title: "Anywhere, with a key", subtitle: "Key, QR code or link", isDragging: model.isDragging) {
                    model.chooseKey()
                }
            }
        }
    }

    @State private var moreAnchor = AnchorBox()

    // MARK: LocalDrop: same Wi-Fi

    private var wifiScreen: some View {
        VStack(alignment: .leading, spacing: 10) {
            backHeader(title: wifiTitle)
            if model.nearbyPeers.isEmpty {
                VStack(spacing: 6) {
                    if model.engine == .offline {
                        Image(systemName: "wifi.exclamationmark").font(.system(size: 20)).foregroundStyle(.orange)
                        Text("Can't reach LocalDrop. Check your internet connection.")
                    } else {
                        ProgressView().controlSize(.small)
                        Text("Devices with LocalDrop open in a browser or the app show up here.")
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(model.nearbyPeers) { peer in
                            PeerRow(peer: peer, note: peer.scope == "key" ? "Joined with your key" : nil) { model.send(to: peer) }
                        }
                    }
                }
                .frame(height: 132)
            }
            Spacer(minLength: 0)
            Button {
                model.chooseKey()
            } label: {
                Label("Not here? Use a key", systemImage: "key.fill").font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(accent)
        }
    }

    private var wifiTitle: String {
        if model.batch != nil { return "Still sending, wait for it to finish" }
        switch model.engine {
        case .stopped, .starting: return "Starting LocalDrop…"
        case .offline: return "LocalDrop is offline"
        case .connected:
            let n = model.nearbyPeers.count
            return n == 0 ? "Looking on this Wi-Fi…" : (n == 1 ? "1 device nearby" : "\(n) devices nearby")
        }
    }

    // MARK: LocalDrop: key

    private var keyScreen: some View {
        VStack(alignment: .leading, spacing: 10) {
            backHeader(title: "Anywhere, with a key", file: model.keyQueue.first, backHelp: "Hide")
            if let key = model.pairingKey {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: key.code)
                            .font(.system(size: 30, weight: .semibold, design: .monospaced))
                            .textSelection(.enabled)
                            .accessibilityLabel("Pairing key \(key.code)")
                        Text(verbatim: keyStatus)
                            .font(.system(size: 10.5))
                            .foregroundStyle(model.isReconnecting ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                            .lineLimit(1).truncationMode(.middle)
                        Text(model.keyQueue.isEmpty
                             ? "Drop a file on the notch to send more with this key."
                             : "Scan, type the key, or open the link. Files go out once they accept, also with this card hidden.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(key.link.absoluteString, forType: .string)
                        } label: {
                            Label("Copy link", systemImage: "link").font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    Spacer(minLength: 0)
                    QRCodeImage(text: key.link.absoluteString)
                        .frame(width: 108, height: 108)
                        .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    if let peer = model.keyPeers.first, !model.keyQueue.isEmpty, model.batch == nil {
                        Group {
                            if model.keyPeers.count == 1 {
                                Button { model.sendQueue(to: peer) } label: {
                                    Text(verbatim: "Send to \(peer.name)").lineLimit(1).truncationMode(.tail)
                                }
                            } else {
                                Menu("Send to…") {
                                    ForEach(model.keyPeers) { peer in
                                        Button { model.sendQueue(to: peer) } label: { Text(verbatim: peer.name) }
                                    }
                                }
                            }
                        }
                        .controlSize(.small)
                        .frame(maxWidth: 180, alignment: .leading)
                    }
                    Spacer(minLength: 0)
                    Button("New key") { model.newKey() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .disabled(model.batch != nil)
                    Button("End session") { model.endSession() }.controlSize(.small)
                }
            } else if let error = model.keyError {
                Text(verbatim: error).font(.system(size: 12)).foregroundStyle(.orange)
                Button("Try again") { model.chooseKey() }.controlSize(.small)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.engine == .offline ? "Can't reach LocalDrop. Check your internet connection." : "Making a key…")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
    }

    private var keyStatus: String {
        if model.isReconnecting { return "Reconnecting… your link stays" }
        let waiting = model.keyQueue
        if waiting.count > 1 { return "\(waiting.count) files waiting" }
        if let file = waiting.first { return "\(file.lastPathComponent) is waiting" }
        let joined = model.keyPeers
        if joined.count > 1 { return "\(joined.count) devices are connected" }
        if let peer = joined.first { return "\(peer.name) is connected" }
        return "Made for you, lasts 30 minutes"
    }

    // MARK: Sending

    private var sendingScreen: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                FileBadge(url: model.batch?.urls.first)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: sendingTitle).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(verbatim: sendingSubtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(verbatim: "\(Int((model.batchProgress * 100).rounded()))%")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
            }
            ProgressView(value: model.batchProgress).tint(accent)
            HStack {
                Text(verbatim: model.batchSpeed > 0 ? "\(ShareShelfLogic.byteText(Int64(model.batchSpeed)))/s" : " ")
                    .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { model.cancelBatch() }.controlSize(.small)
            }
        }
    }

    private var sendingTitle: String {
        let urls = model.batch?.urls ?? []
        let count = urls.count
        let name = urls.first?.lastPathComponent ?? "Files"
        return count > 1 ? "\(count) files" : name
    }

    private var sendingSubtitle: String {
        guard let batch = model.batch else { return "" }
        if model.batchTransfers.isEmpty || model.batchTransfers.allSatisfy({ $0.status == .waitingAccept }) {
            return "Waiting for \(batch.peerName) to accept"
        }
        return "To \(batch.peerName)"
    }

    // MARK: Result

    private var resultScreen: some View {
        HStack(spacing: 12) {
            Image(systemName: model.result?.ok == true ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 26))
                .foregroundStyle(model.result?.ok == true ? Color(hex: "#34D399") : Color.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: model.result?.title ?? "").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if let detail = model.result?.detail, !detail.isEmpty {
                    Text(verbatim: detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if model.result?.revealURL != nil {
                Button("Show") { model.revealShelfResult() }.controlSize(.small)
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: Receive window

    private var receiveScreen: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 22)).foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 2) {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(verbatim: receiveTitle(now: context.date)).font(.system(size: 13, weight: .semibold))
                    }
                    Text(verbatim: model.deviceName.isEmpty ? "Starting LocalDrop…" : "Other devices see this Mac as \(model.deviceName)")
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if model.isReceiving {
                    Button("Stop") { model.stopReceiving() }.controlSize(.small)
                }
            }
            Divider().opacity(0.4)
            Toggle(isOn: $model.alwaysReady) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Always ready").font(.system(size: 12, weight: .medium))
                    Text("Keeps LocalDrop loaded so files and texts can reach you anytime. Uses more memory.")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            browserLinkRow
        }
    }

    @ViewBuilder
    private var browserLinkRow: some View {
        if model.isLinked {
            HStack {
                Text("Linked with your browser").foregroundStyle(.secondary)
                Spacer()
                Button("Unlink") { model.askUnlink() }
                    .buttonStyle(.plain)
                    .foregroundStyle(accent)
                    .accessibilityLabel("Unlink your browser")
            }
            .font(.system(size: 11, weight: .medium))
        } else {
            Button {
                model.linkBrowser()
            } label: {
                Label("Link with my browser", systemImage: "globe").font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(accent)
            .help("Makes your browser and this Mac show up as one LocalDrop device")
        }
    }

    private func receiveTitle(now: Date) -> String {
        if let until = model.receiveUntil, until > now {
            return "Ready to receive · " + ShareShelfLogic.countdownText(until: until, now: now)
        }
        return model.alwaysReady ? "Ready to receive · always" : "Not receiving"
    }

    // MARK: Incoming

    private var incomingScreen: some View {
        let offers = model.pendingOffers
        let first = offers.first
        let total = offers.reduce(Int64(0)) { $0 + $1.fileSize }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 22)).foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "\(first?.peerName ?? "A device") wants to send")
                        .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(verbatim: offers.count > 1
                         ? "\(offers.count) files · \(ShareShelfLogic.byteText(total))"
                         : "\(first?.fileName ?? "") · \(ShareShelfLogic.byteText(total))")
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Decline") { model.decline(offers) }
                    .controlSize(.regular)
                Button("Accept") { model.accept(offers) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
            }
            Text("Saved to Downloads › LocalDrop")
                .font(.system(size: 10)).foregroundStyle(.tertiary)
        }
    }

    // MARK: Text

    private var textScreen: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "text.bubble.fill").foregroundStyle(accent)
                Text(verbatim: "\(model.receivedText?.peerName ?? "A device") sent a text")
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer()
            }
            // Shown as plain text: links in it are not clickable, since anyone on the network could send one.
            Text(verbatim: model.receivedText?.text ?? "")
                .font(.system(size: 12))
                .lineLimit(4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack {
                Spacer()
                Button("Dismiss") { model.dismissText() }.controlSize(.small)
                Button("Copy") { model.copyReceivedText() }.buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
    }

    // MARK: Link with my browser

    private var linkScreen: some View {
        let attempt = model.link
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: linkTitle).font(.system(size: 13, weight: .semibold))
            if let code = attempt?.code, attempt?.approved == false {
                Text(verbatim: code)
                    .font(.system(size: 30, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityLabel("Link code \(code)")
                Text("Using another browser? Copy the link and open it there.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.engine == .offline ? "Can't reach LocalDrop. Check your internet connection." : "One moment…")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 56)
            }
            Spacer(minLength: 0)
            HStack {
                if attempt?.url != nil, attempt?.approved == false {
                    Button("Copy link") { model.copyLink() }.controlSize(.small)
                }
                Spacer()
                Button("Cancel") { model.close() }.controlSize(.small)
            }
        }
    }

    private var linkTitle: String {
        if model.link?.approved == true { return "Linking…" }
        return model.link?.code == nil ? "Getting a link code…" : "Finish in your browser"
    }

    @ViewBuilder
    private var linkRequestScreen: some View {
        if let request = model.link?.request {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "Link \(request.browser)?").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(verbatim: request.name)
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                        Text(verbatim: request.os)
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(verbatim: "\(request.check)")
                        .font(.system(size: 40, weight: .bold, design: .monospaced))
                        .accessibilityLabel("Check number \(request.check)")
                }
                Text("Approve only if your browser shows the same number.")
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                Text("Devices that trust this Mac will trust that browser too.")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Button("Cancel") { model.close() }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Decline") { model.declineLink() }.controlSize(.regular)
                    Button("Approve") { model.approveLink() }.buttonStyle(.borderedProminent).controlSize(.regular)
                }
            }
        }
    }

    private var unlinkScreen: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Unlink your browser?").font(.system(size: 13, weight: .semibold))
            Text("It becomes a separate LocalDrop device again.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if model.unlinkStep != .asking {
                    ProgressView().controlSize(.small).accessibilityLabel("Unlinking")
                }
                Spacer()
                Button("Cancel") { model.close() }.controlSize(.small)
                Button("Unlink") { model.confirmUnlink() }
                    .controlSize(.small)
                    .disabled(model.unlinkStep != .asking)
            }
        }
    }

    // MARK: Pieces

    private func fileHeader(trailing: String?) -> some View {
        HStack(spacing: 10) {
            FileBadge(url: model.files.first)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: model.files.count > 1 ? "\(model.files.count) files" : (model.files.first?.lastPathComponent ?? ""))
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(verbatim: trailing ?? totalSizeText)
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                model.close()
            } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.1), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Cancel")
        }
    }

    private var totalSizeText: String {
        let total = model.files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return ShareShelfLogic.byteText(total)
    }

    private func backHeader(title: String, file: URL? = nil, backHelp: String = "Back") -> some View {
        HStack(spacing: 8) {
            Button {
                model.backToPicker()
            } label: {
                Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold))
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.1), in: Circle())
            }
            .buttonStyle(.plain)
            .help(backHelp)
            .accessibilityLabel(backHelp)
            Text(verbatim: title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 0)
            FileBadge(url: file ?? model.files.first).scaleEffect(0.8)
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
    }
}

// MARK: - Tiles

private struct SystemTileView: View {
    let tile: SystemShareTile
    let isDragging: Bool
    var fixedWidth: CGFloat? = nil
    let action: () -> Void
    @State private var isTargeted = false
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Group {
                    if let image = tile.image {
                        Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: tile.symbol).font(.system(size: 17, weight: .medium))
                    }
                }
                .frame(width: 30, height: 30)
                Text(verbatim: tile.title).font(.system(size: 10, weight: .medium)).lineLimit(1)
            }
            .frame(minWidth: fixedWidth, maxWidth: fixedWidth ?? .infinity, minHeight: 62)
            .background(Color.white.opacity(isTargeted ? 0.22 : (isHovering ? 0.12 : 0.06)),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(isTargeted ? 0.5 : 0), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        // Dropping straight onto a tile shares with it in one move ("More…" needs a click, it opens a menu).
        .onDrop(of: [UTType.fileURL], isTargeted: $isTargeted) { _ in
            guard tile.kind != .more else { return false }
            ShareShelfModel.shared.markDropped()
            action()
            return true
        }
        .help(tile.title)
    }
}

private struct WideTile: View {
    let symbol: String
    let title: String
    let subtitle: String
    let isDragging: Bool
    let action: () -> Void
    @State private var isTargeted = false
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(hex: "#6EA8FF"))
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                    Text(verbatim: subtitle).font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(Color.white.opacity(isTargeted ? 0.22 : (isHovering ? 0.12 : 0.06)),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(hex: "#6EA8FF").opacity(isTargeted ? 0.7 : 0), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .onDrop(of: [UTType.fileURL], isTargeted: $isTargeted) { _ in
            ShareShelfModel.shared.markDropped()
            action()
            return true
        }
    }
}

private struct PeerRow: View {
    let peer: LocalDropPeer
    var note: String?
    let action: () -> Void
    @State private var isTargeted = false
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(verbatim: ShareShelfLogic.initials(peer.name))
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 30, height: 30)
                    .background(Color(hex: "#6EA8FF").opacity(0.25), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: peer.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(verbatim: note ?? peer.subtitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: peer.symbol).foregroundStyle(.secondary)
                Image(systemName: "arrow.up.circle.fill").foregroundStyle(Color(hex: "#6EA8FF"))
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background(Color.white.opacity(isTargeted ? 0.2 : (isHovering ? 0.1 : 0.05)),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .onDrop(of: [UTType.fileURL], isTargeted: $isTargeted) { _ in
            ShareShelfModel.shared.markDropped()
            action()
            return true
        }
    }
}

private struct FileBadge: View {
    let url: URL?

    var body: some View {
        Group {
            if let url {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "doc.fill").font(.system(size: 18))
            }
        }
        .frame(width: 30, height: 30)
    }
}

/// QR code drawn with Core Image (built into macOS, nothing bundled).
private struct QRCodeImage: View {
    let text: String

    var body: some View {
        if let image = Self.render(text) {
            Image(nsImage: image).interpolation(.none).resizable().padding(6)
        } else {
            Image(systemName: "qrcode").font(.system(size: 40)).foregroundStyle(.black)
        }
    }

    private static func render(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

/// Gives "More…" a real NSView to anchor Apple's share picker to.
@MainActor
final class AnchorBox {
    weak var view: NSView?
}

private struct AnchorView: NSViewRepresentable {
    let box: AnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}
