import AppKit
import Foundation
import VelaCore

/// One tile in the shelf's "From your Mac" row.
struct SystemShareTile: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Tier 1: Native macOS `NSSharingService` (AirDrop, Messages, Apple Mail, or app share extension).
        case service(String)
        /// Tier 2: Direct `NSWorkspace.open(items, withApplicationAt:)` with automatic Tier 3 fallback.
        case appOpen(URL, String)
        /// Tier 3: Copy file URLs to clipboard and focus app or open webmail compose (e.g. Gmail in Chrome).
        case clipboardHandoff(appURL: URL?, webURL: URL?, title: String, detail: String)
        /// System `NSSharingServicePicker` overflow menu.
        case more
    }

    let id: String
    let title: String
    let symbol: String
    let image: NSImage?
    let kind: Kind

    static func == (a: SystemShareTile, b: SystemShareTile) -> Bool {
        a.id == b.id && a.title == b.title && a.kind == b.kind
    }
}

/// macOS's own share options plus auto-discovered messaging & mail connectors.
/// Uses a 3-tier handoff cascade so AirDrop/Messages stay native while WhatsApp, Telegram Lite,
/// Gmail (browser), Slack, Discord, Signal, and Teams work reliably with zero Accessibility permissions.
@MainActor
final class SystemShareServices: NSObject {
    /// (service title, finished without error, optional detail message)
    var onFinish: ((String, Bool, String?) -> Void)?

    private var services: [String: NSSharingService] = [:]
    private var activePicker: NSSharingServicePicker?
    private var pickerDone: (() -> Void)?

    func tiles(for items: [URL]) -> [SystemShareTile] {
        services = [:]
        var tiles: [SystemShareTile] = []
        var addedIDs: Set<String> = []

        // 1. Fixed native macOS services (AirDrop & Messages)
        let fixed: [(NSSharingService.Name, String, String, String)] = [
            (.sendViaAirDrop, "airdrop", "AirDrop", "dot.radiowaves.left.and.right"),
            (.composeMessage, "messages", "Messages", "message.fill")
        ]
        for (name, id, title, symbol) in fixed {
            guard let service = NSSharingService(named: name), service.canPerform(withItems: items) else { continue }
            services[title] = service
            addedIDs.insert(id)
            tiles.append(SystemShareTile(id: id, title: title, symbol: symbol, image: service.image, kind: .service(title)))
        }

        // 2. Smart Mail tile — respects the user's real default `mailto:` handler (Apple Mail, Spark/Outlook, or Chrome/Gmail)
        if let mailTile = buildMailTile(for: items) {
            addedIDs.insert("mail")
            tiles.append(mailTile)
        }

        // 3. Auto-discovered messaging connectors (WhatsApp, Telegram/Telegram Lite, Slack, Discord, Signal, Teams)
        let extensions = Self.installedServices(for: items)
        for connector in ShareShelfLogic.knownAppConnectors {
            guard !addedIDs.contains(connector.id) else { continue }

            // Tier 1: Prefer a native macOS Share Extension if the installed version ships one (e.g. App Store Telegram)
            if let extService = extensions.first(where: { $0.title.localizedCaseInsensitiveContains(connector.title) }) {
                services[connector.title] = extService
                addedIDs.insert(connector.id)
                tiles.append(SystemShareTile(
                    id: connector.id,
                    title: connector.title,
                    symbol: "square.and.arrow.up",
                    image: extService.image,
                    kind: .service(connector.title)
                ))
                continue
            }

            // Tier 2 / Tier 3: Detect installed .app bundle directly via NSWorkspace
            guard let appURL = firstInstalledAppURL(bundleIDs: connector.bundleIdentifiers) else { continue }
            let icon = NSWorkspace.shared.icon(forFile: appURL.path)
            addedIDs.insert(connector.id)

            if connector.preferDirectOpen && appAcceptsAllItems(items, appURL: appURL) {
                tiles.append(SystemShareTile(
                    id: connector.id,
                    title: connector.title,
                    symbol: "square.and.arrow.up",
                    image: icon,
                    kind: .appOpen(appURL, connector.title)
                ))
            } else {
                tiles.append(SystemShareTile(
                    id: connector.id,
                    title: connector.title,
                    symbol: "square.and.arrow.up",
                    image: icon,
                    kind: .clipboardHandoff(
                        appURL: appURL,
                        webURL: nil,
                        title: connector.title,
                        detail: "Files copied — press ⌘V in \(connector.title) to send."
                    )
                ))
            }
        }

        tiles.append(SystemShareTile(id: "more", title: "More…", symbol: "ellipsis", image: nil, kind: .more))
        return tiles
    }

    private func buildMailTile(for items: [URL]) -> SystemShareTile? {
        let mailtoURL = URL(string: "mailto:")!
        let defaultMailURL = NSWorkspace.shared.urlForApplication(toOpen: mailtoURL)
        let bundle = defaultMailURL.flatMap { Bundle(url: $0) }
        let bundleID = bundle?.bundleIdentifier
        let appName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? defaultMailURL?.deletingPathExtension().lastPathComponent
        let title = ShareShelfLogic.mailTileTitle(defaultHandlerBundleID: bundleID, appName: appName)

        // Browser as default mailto: handler (e.g., Gmail in Chrome)
        if ShareShelfLogic.isBrowserBundleID(bundleID), let browserURL = defaultMailURL {
            let mailIcon = NSSharingService(named: .composeEmail)?.image
            return SystemShareTile(
                id: "mail",
                title: title,
                symbol: "envelope.fill",
                image: mailIcon,
                kind: .clipboardHandoff(
                    appURL: browserURL,
                    webURL: ShareShelfLogic.gmailComposeURL,
                    title: title,
                    detail: "Files copied — press ⌘V in \(title) to attach."
                )
            )
        }

        // Apple Mail as default handler (or no custom handler set)
        if bundleID == nil || bundleID?.lowercased() == "com.apple.mail" {
            guard let service = NSSharingService(named: .composeEmail), service.canPerform(withItems: items) else { return nil }
            services["Mail"] = service
            return SystemShareTile(id: "mail", title: "Mail", symbol: "envelope.fill", image: service.image, kind: .service("Mail"))
        }

        // 3rd-party native mail app (Spark, Mimestream, Outlook, Thunderbird, etc.)
        if let appURL = defaultMailURL {
            let icon = NSWorkspace.shared.icon(forFile: appURL.path)
            if appAcceptsAllItems(items, appURL: appURL) {
                return SystemShareTile(id: "mail", title: title, symbol: "envelope.fill", image: icon, kind: .appOpen(appURL, title))
            }
            return SystemShareTile(
                id: "mail",
                title: title,
                symbol: "envelope.fill",
                image: icon,
                kind: .clipboardHandoff(
                    appURL: appURL,
                    webURL: nil,
                    title: title,
                    detail: "Files copied — press ⌘V in \(title) to attach."
                )
            )
        }
        return nil
    }

    private func firstInstalledAppURL(bundleIDs: [String]) -> URL? {
        for bundleID in bundleIDs {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return url
            }
        }
        return nil
    }

    private func appAcceptsAllItems(_ items: [URL], appURL: URL) -> Bool {
        guard let info = Bundle(url: appURL)?.infoDictionary,
              let docTypes = info["CFBundleDocumentTypes"] as? [[String: Any]] else {
            return false
        }
        var declared: [String] = []
        for entry in docTypes {
            if let utis = entry["LSItemContentTypes"] as? [String] {
                declared.append(contentsOf: utis)
            }
        }
        let exts = items.map { $0.pathExtension.lowercased() }
        return ShareShelfLogic.declaredContentTypesAccept(fileExtensions: exts, declaredIdentifiers: declared)
    }

    /// `sharingServices(forItems:)` is deprecated since macOS 13 but still the only way to list share extensions
    /// as tiles; "More…" uses the supported `NSSharingServicePicker` for everything else.
    @available(macOS, deprecated: 13.0)
    private static func installedServices(for items: [URL]) -> [NSSharingService] {
        NSSharingService.sharingServices(forItems: items)
    }

    func perform(_ tile: SystemShareTile, items: [URL]) {
        switch tile.kind {
        case .service(let key):
            guard let service = services[key] else { return }
            service.delegate = self
            // Vela is a menu-bar app: bring it forward so AirDrop's or the app's window opens in front.
            NSApp.activate()
            service.perform(withItems: items)

        case .appOpen(let appURL, let title):
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open(items, withApplicationAt: appURL, configuration: config) { [weak self] _, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if error == nil {
                        self.onFinish?(title, true, "Handed to \(title).")
                    } else {
                        // Self-healing fallback to Tier 3 clipboard handoff if the app rejects direct open
                        self.performClipboardHandoff(
                            items: items,
                            appURL: appURL,
                            webURL: nil,
                            title: title,
                            detail: "Files copied — press ⌘V in \(title) to send."
                        )
                    }
                }
            }

        case .clipboardHandoff(let appURL, let webURL, let title, let detail):
            performClipboardHandoff(items: items, appURL: appURL, webURL: webURL, title: title, detail: detail)

        case .more:
            break
        }
    }

    private func performClipboardHandoff(items: [URL], appURL: URL?, webURL: URL?, title: String, detail: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(items as [NSURL])

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true

        if let webURL, let appURL {
            NSWorkspace.shared.open([webURL], withApplicationAt: appURL, configuration: config) { [weak self] _, error in
                Task { @MainActor [weak self] in
                    if error == nil {
                        self?.onFinish?(title, true, detail)
                    } else {
                        NSWorkspace.shared.open(webURL)
                        self?.onFinish?(title, true, detail)
                    }
                }
            }
        } else if let webURL {
            NSWorkspace.shared.open(webURL)
            onFinish?(title, true, detail)
        } else if let appURL {
            NSWorkspace.shared.openApplication(at: appURL, configuration: config) { [weak self] _, error in
                Task { @MainActor [weak self] in
                    if error == nil {
                        self?.onFinish?(title, true, detail)
                    } else {
                        self?.onFinish?(title, false, "Couldn't open \(title).")
                    }
                }
            }
        }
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
        onFinish?(displayName(of: sharingService), true, nil)
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        // Closing AirDrop or Messages without sending reports a "cancelled" error: that isn't worth a message.
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSUserCancelledError { return }
        onFinish?(displayName(of: sharingService), false, nil)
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
