import AppKit
import Foundation
import VelaCore

@main
@MainActor
final class VelaAppDelegate: NSObject, NSApplicationDelegate {
    private var store: VelaStore!
    private var displayManager: DisplayManager!
    private var notchController: NotchWindowController!
    private var settingsController: SettingsWindowController!
    private var cleanerController: CleanerWindowController!
    private var phoneController: PhoneCompanionWindowController!
    private var lensController: LensWindowController!
    private var trackpadService: TrackpadControlService!
    private var trackpadHUD: TrackpadHUDWindowController!
    private var menuBarController: MenuBarController!
    private var hotKey: GlobalHotKey!
    private var server: LocalEventServer!

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory) // Menubar + Notch only, no Dock icon
        let delegate = VelaAppDelegate()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installAppIcon()
        installStandardEditMenu()

        #if DEBUG
        if let idx = CommandLine.arguments.firstIndex(of: "--render-previews"),
           CommandLine.arguments.indices.contains(idx + 1) {
            let outURL = URL(fileURLWithPath: CommandLine.arguments[idx + 1], isDirectory: true)
            SnapshotRenderer.renderAll(to: outURL)
            NSApp.terminate(nil)
            return
        }
        #endif

        let store = VelaStore()
        let displayManager = DisplayManager()
        let hotKey = GlobalHotKey()

        self.store = store
        self.displayManager = displayManager
        self.hotKey = hotKey

        hotKey.register(.controlOptionSpace) { [weak store] in
            store?.toggleHub()
        }

        let syncDictationHotKey: (Bool) -> Void = { [weak hotKey, weak store] enabled in
            guard let hotKey else { return }
            if enabled {
                hotKey.register(id: 2, shortcut: .optionD) { [weak store] in
                    store?.toggleUniversalDictation()
                }
            } else {
                hotKey.unregister(id: 2)
            }
        }
        store.onDictationPluginStateChanged = syncDictationHotKey
        syncDictationHotKey(store.isDictationPluginInstalled)

        let shortcutLabel = hotKey.currentShortcut.displayLabel
        let cleanerController = CleanerWindowController(store: store)
        let phoneController = PhoneCompanionWindowController(store: store)
        let lensController = LensWindowController(store: store)
        self.cleanerController = cleanerController
        self.phoneController = phoneController
        self.lensController = lensController

        store.onLensVisibilityChanged = { [weak lensController] visible in
            lensController?.syncVisibility(visible)
        }
        let syncLensHotKeys: (Bool) -> Void = { [weak hotKey, weak store] enabled in
            guard let hotKey else { return }
            if enabled {
                hotKey.register(id: 4, shortcut: .controlS) { [weak store] in
                    store?.toggleLens(autoStartVoice: false)
                }
                hotKey.register(id: 5, shortcut: .controlShiftS) { [weak store] in
                    store?.toggleLens(autoStartVoice: true)
                }
            } else {
                hotKey.unregister(id: 4)
                hotKey.unregister(id: 5)
                store?.dismissLens()
            }
        }
        store.onLensPluginStateChanged = syncLensHotKeys
        syncLensHotKeys(store.isLensPluginInstalled)

        let trackpadService = TrackpadControlService()
        let trackpadHUD = TrackpadHUDWindowController(service: trackpadService, store: store)
        self.trackpadService = trackpadService
        self.trackpadHUD = trackpadHUD
        trackpadService.onToggleVelaHub = { [weak store] in store?.toggleHub() }
        trackpadService.onToggleDictation = { [weak store] in store?.toggleUniversalDictation() }
        trackpadService.onArmedChanged = { [weak trackpadHUD] _ in trackpadHUD?.syncVisibility() }
        trackpadService.onGuideVisibilityChanged = { [weak trackpadHUD] _ in trackpadHUD?.syncVisibility() }
        var wasTrackpadInstalled = store.isTrackpadPluginInstalled
        let syncTrackpadPlugin: (Bool) -> Void = { [weak trackpadService] enabled in
            guard let trackpadService else { return }
            let justEnabled = enabled && !wasTrackpadInstalled
            wasTrackpadInstalled = enabled
            if enabled {
                trackpadService.start()
                if justEnabled && !trackpadService.accessibilityGranted {
                    trackpadService.requestAccessibilityPermission()
                }
            } else {
                trackpadService.stop()
            }
        }
        store.onTrackpadPluginStateChanged = syncTrackpadPlugin
        syncTrackpadPlugin(store.isTrackpadPluginInstalled)

        let settingsController = SettingsWindowController(
            store: store,
            displayManager: displayManager,
            shortcutLabel: shortcutLabel,
            trackpadService: trackpadService,
            openPhone: { [weak phoneController] push in phoneController?.show(push: push) }
        )
        self.settingsController = settingsController
        hotKey.register(id: 3, shortcut: .controlOptionComma) { [weak settingsController] in
            settingsController?.show()
        }

        self.notchController = NotchWindowController(
            store: store,
            displayManager: displayManager,
            shortcutLabel: shortcutLabel,
            onOpenDetailedCleaner: { [weak cleanerController] in
                cleanerController?.show()
            }
        )
        self.menuBarController = MenuBarController(store: store, settings: settingsController, hotKey: hotKey)

        self.server = LocalEventServer(
            port: 7878,
            registry: store.registry,
            approvalBroker: store.approvalBroker,
            onEvent: { [weak store] event in
                await store?.ingest(event: event)
            },
            statusProvider: { [weak store] in
                await MainActor.run {
                    store?.statusSnapshot() ?? LocalEventServer.StatusSnapshot(
                        status: .idle,
                        eventCount: 0,
                        latestEvent: nil,
                        isAway: false
                    )
                }
            }
        )

        do {
            try server.start()
        } catch {
            NSLog("Vela: failed to start LocalEventServer on 127.0.0.1:7878 — \(error.localizedDescription)")
        }

        notchController.show()

        let setupKey = "vela.hasShownSetup"
        if !UserDefaults.standard.bool(forKey: setupKey) {
            UserDefaults.standard.set(true, forKey: setupKey)
            settingsController.show(.agents, firstRun: true)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        server?.stop()
        hotKey?.unregister()
        displayManager?.stopObserving()
        store?.idleMonitor.stop()
        store?.powerMonitor.stop()
        store?.clipboardService.stop()
        store?.stopMeetingRecordingImmediately()
        store?.cancelAllHandoffs()
        store?.stopPhoneCompanionServer()
        store?.dismissLens()
        trackpadService?.stop()
    }

    private func installAppIcon() {
        if let icnsURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: icnsURL) {
            NSApp.applicationIconImage = image
        }
    }

    /// Enables standard ⌘V / ⌘C / ⌘X / ⌘A / ⌘Z keyboard shortcuts in SwiftUI TextFields
    /// for `.accessory` (LSUIElement) apps that have no visible menu bar.
    private func installStandardEditMenu() {
        let mainMenu = NSMenu()
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        editMenu.addItem(withTitle: "Start Dictation…", action: Selector(("startDictation:")), keyEquivalent: "")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu
    }
}
