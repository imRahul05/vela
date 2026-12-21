import AppKit
import Foundation

/// One tile in the shelf's "From your Mac" row.
struct SystemShareTile: Identifiable, Equatable {
    enum Kind: Equatable { case service(String), more }

    let id: String
    let title: String
    let symbol: String
    let image: NSImage?
    let kind: Kind

    static func == (a: SystemShareTile, b: SystemShareTile) -> Bool { a.id == b.id }
}

/// macOS's own share options. Vela only hands the files over; AirDrop, Mail, Messages or the app takes it from there.
@MainActor
final class SystemShareServices: NSObject {
    /// (service title, finished without error)
    var onFinish: ((String, Bool) -> Void)?

    private var services: [String: NSSharingService] = [:]
    private var activePicker: NSSharingServicePicker?
    private var pickerDone: (() -> Void)?

    /// Apps people usually mean when they say "share": shown as tiles when installed and offering a share extension.
    private static let featuredApps = ["WhatsApp", "Telegram"]

    func tiles(for items: [URL]) -> [SystemShareTile] {
        services = [:]
        var tiles: [SystemShareTile] = []

        let fixed: [(NSSharingService.Name, String, String)] = [
            (.sendViaAirDrop, "AirDrop", "dot.radiowaves.left.and.right"),
            (.composeMessage, "Messages", "message.fill"),
            (.composeEmail, "Mail", "envelope.fill")
        ]
        for (name, title, symbol) in fixed {
            guard let service = NSSharingService(named: name), service.canPerform(withItems: items) else { continue }
            services[title] = service
            tiles.append(SystemShareTile(id: title, title: title, symbol: symbol, image: service.image, kind: .service(title)))
        }

        for service in Self.installedServices(for: items) {
            let title = service.title
            guard services[title] == nil,
                  Self.featuredApps.contains(where: { title.localizedCaseInsensitiveContains($0) }) else { continue }
            let short = Self.featuredApps.first { title.localizedCaseInsensitiveContains($0) } ?? title
            services[short] = service
            tiles.append(SystemShareTile(id: short, title: short, symbol: "square.and.arrow.up", image: service.image, kind: .service(short)))
        }

        tiles.append(SystemShareTile(id: "more", title: "More…", symbol: "ellipsis", image: nil, kind: .more))
        return tiles
    }

    /// `sharingServices(forItems:)` is deprecated since macOS 13 but still the only way to list share extensions
    /// as tiles; "More…" uses the supported `NSSharingServicePicker` for everything else.
    @available(macOS, deprecated: 13.0)
    private static func installedServices(for items: [URL]) -> [NSSharingService] {
        NSSharingService.sharingServices(forItems: items)
    }

    func perform(_ tile: SystemShareTile, items: [URL]) {
        guard case .service(let key) = tile.kind, let service = services[key] else { return }
        service.delegate = self
        // Vela is a menu-bar app: bring it forward so AirDrop's or the app's window opens in front.
        NSApp.activate()
        service.perform(withItems: items)
    }

    func showPicker(items: [URL], anchor: NSView, onChosen: @escaping () -> Void) {
        let picker = NSSharingServicePicker(items: items)
        picker.delegate = self
        activePicker = picker
        pickerDone = onChosen
        NSApp.activate()
        picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }
}

extension SystemShareServices: NSSharingServiceDelegate {
    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        onFinish?(displayName(of: sharingService), true)
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        // Closing AirDrop or Mail without sending reports a "cancelled" error: that isn't worth a message.
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSUserCancelledError { return }
        onFinish?(displayName(of: sharingService), false)
    }

    private func displayName(of service: NSSharingService) -> String {
        services.first { $0.value === service }?.key ?? service.title
    }
}

extension SystemShareServices: @preconcurrency NSSharingServicePickerDelegate {
    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, delegateFor sharingService: NSSharingService) -> NSSharingServiceDelegate? {
        self
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        if service != nil { pickerDone?() }
        pickerDone = nil
        activePicker = nil
    }
}
