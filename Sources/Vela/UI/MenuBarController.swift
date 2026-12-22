import AppKit
import Foundation
import VelaCore

@MainActor
public final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let store: VelaStore
    private let displayManager: DisplayManager
    private let setupController: SetupWindowController
    private let phoneController: PhoneCompanionWindowController
    private let shortcutLabel: String

    public init(
        store: VelaStore,
        displayManager: DisplayManager,
        setupController: SetupWindowController,
        phoneController: PhoneCompanionWindowController,
        shortcutLabel: String
    ) {
        self.store = store
        self.displayManager = displayManager
        self.setupController = setupController
        self.phoneController = phoneController
        self.shortcutLabel = shortcutLabel
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "Vela")
            image?.isTemplate = true
            button.image = image
        }

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let toggleItem = NSMenuItem(
            title: "Toggle Vela Hub (\(shortcutLabel))",
            action: #selector(toggleHub),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let hideNotchItem = NSMenuItem(
            title: store.isNotchHidden ? "Show Notch" : "Hide Notch (Keep Running)",
            action: #selector(toggleNotchVisibility),
            keyEquivalent: ""
        )
        hideNotchItem.target = self
        menu.addItem(hideNotchItem)

        menu.addItem(.separator())

        menu.addItem(NSMenuItem.sectionHeader(title: "Agents"))
        // Auto-Integrations & Adapters
        let adaptersMenu = NSMenu()
        for status in store.integrationStatuses {
            let label = status.isInstalled ? status.displayName : "\(status.displayName) (Not Installed)"
            let item = NSMenuItem(title: label, action: #selector(toggleIntegration(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = status.id
            item.state = status.isConnected ? .on : .off
            item.isEnabled = status.isInstalled || status.isConnected
            adaptersMenu.addItem(item)
        }
        adaptersMenu.addItem(.separator())

        let openFolder = NSMenuItem(title: "Open Custom Adapters Folder…", action: #selector(openAdaptersFolder), keyEquivalent: "")
        openFolder.target = self
        adaptersMenu.addItem(openFolder)

        let reloadAdapters = NSMenuItem(title: "Reload Custom Adapters", action: #selector(reloadCustomAdapters), keyEquivalent: "")
        reloadAdapters.target = self
        adaptersMenu.addItem(reloadAdapters)

        let adaptersRoot = NSMenuItem(title: "Integrations & Adapters (\(store.adapterDescriptors.count))", action: nil, keyEquivalent: "")
        adaptersRoot.submenu = adaptersMenu
        menu.addItem(adaptersRoot)

        // Test Alerts Submenu (Claude Code, Antigravity, Codex, Custom)
        let testMenu = NSMenu()
        let samples: [(String, String, AgentStatus, String, String, String?)] = [
            ("Claude Code — Done", "claude-code", .done, "Auth refactor finished", "Updated middleware and all 24 tests passed.", "http://localhost:3000"),
            ("Antigravity — Needs Input", "antigravity", .needsAttention, "Approve deployment plan?", "Waiting for your review before running build.", nil),
            ("Codex — Done", "codex", .done, "Migration complete", "Generated schema diff and verified rollback.", nil),
            ("Ad-Hoc Custom Agent", "my-agent", .done, "Zero-config adapter works!", "Auto-registered dynamically with zero code changes.", nil)
        ]
        for (idx, sample) in samples.enumerated() {
            let item = NSMenuItem(title: sample.0, action: #selector(sendSampleAlert(_:)), keyEquivalent: "")
            item.target = self
            item.tag = idx
            testMenu.addItem(item)
        }
        let testRoot = NSMenuItem(title: "Send Test Alert", action: nil, keyEquivalent: "")
        testRoot.submenu = testMenu
        menu.addItem(testRoot)

        // Approval style (how the notch presents an agent permission request)
        let approvalMenu = NSMenu()
        for (style, title) in [(ApprovalPromptStyle.compact, "Compact (stay in notch height)"), (.expanded, "Expanded (grow into alert card)")] {
            let item = NSMenuItem(title: title, action: #selector(selectApprovalStyle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = style.rawValue
            item.state = store.approvalPromptStyle == style ? .on : .off
            approvalMenu.addItem(item)
        }
        let approvalRoot = NSMenuItem(title: "Approval Style", action: nil, keyEquivalent: "")
        approvalRoot.submenu = approvalMenu
        menu.addItem(approvalRoot)

        let hapticItem = NSMenuItem(title: "Haptic Feedback", action: #selector(toggleHaptics), keyEquivalent: "")
        hapticItem.target = self
        hapticItem.state = store.hapticsEnabled ? .on : .off
        menu.addItem(hapticItem)

        let batteriesItem = NSMenuItem(title: "Device Batteries in Header", action: #selector(toggleHeaderBatteries), keyEquivalent: "")
        batteriesItem.target = self
        batteriesItem.state = store.showHeaderBatteries ? .on : .off
        menu.addItem(batteriesItem)

        let hoverMenu = NSMenu()
        for action in NotchHoverAction.allCases {
            let item = NSMenuItem(title: action.title, action: #selector(selectHoverAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action.rawValue
            item.state = store.hoverAction == action ? .on : .off
            hoverMenu.addItem(item)
        }
        let hoverRoot = NSMenuItem(title: "On Hover", action: nil, keyEquivalent: "")
        hoverRoot.submenu = hoverMenu
        menu.addItem(hoverRoot)

        let dndItem = NSMenuItem(title: "Do Not Disturb", action: #selector(toggleDND), keyEquivalent: "")
        dndItem.target = self
        dndItem.state = store.isDoNotDisturb ? .on : .off
        menu.addItem(dndItem)

        let awayItem = NSMenuItem(title: "Away Detection (Phase 2 Relay)", action: #selector(toggleAwayMode), keyEquivalent: "")
        awayItem.target = self
        awayItem.state = store.awayModeEnabled ? .on : .off
        menu.addItem(awayItem)

        addShareItems(to: menu)

        menu.addItem(NSMenuItem.sectionHeader(title: "Notch"))
        // Notch Appearance Submenu (Shape & Size)
        let appearanceMenu = NSMenu()
        let shapeHeader = NSMenuItem(title: "Notch Shape", action: nil, keyEquivalent: "")
        shapeHeader.isEnabled = false
        appearanceMenu.addItem(shapeHeader)
        for style in NotchShapeStyle.allCases {
            let item = NSMenuItem(title: style.displayName, action: #selector(selectNotchShape(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = style.rawValue
            item.state = (store.notchShapeStyle == style) ? .on : .off
            appearanceMenu.addItem(item)
        }
        appearanceMenu.addItem(.separator())
        let sizeHeader = NSMenuItem(title: "Notch Size (or drag bottom-right corner)", action: nil, keyEquivalent: "")
        sizeHeader.isEnabled = false
        appearanceMenu.addItem(sizeHeader)
        for preset in NotchSizePreset.allCases {
            let item = NSMenuItem(title: preset.displayName, action: #selector(selectNotchSize(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.rawValue
            item.state = (store.activeNotchSizePreset == preset) ? .on : .off
            appearanceMenu.addItem(item)
        }
        let resetSizeItem = NSMenuItem(title: "Reset to Auto Size", action: #selector(resetNotchSize), keyEquivalent: "")
        resetSizeItem.target = self
        appearanceMenu.addItem(resetSizeItem)

        let appearanceRoot = NSMenuItem(title: "Notch Appearance", action: nil, keyEquivalent: "")
        appearanceRoot.submenu = appearanceMenu
        menu.addItem(appearanceRoot)

        // Multi-Monitor Display Switcher
        let displayMenu = NSMenu()
        for display in displayManager.displays {
            let title = display.isBuiltIn ? "\(display.name) (Built-in)" : display.name
            let item = NSMenuItem(title: title, action: #selector(selectDisplay(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = NSNumber(value: display.id)
            item.state = (displayManager.activeDisplay?.id == display.id) ? .on : .off
            displayMenu.addItem(item)
        }
        let displayRoot = NSMenuItem(title: "Display", action: nil, keyEquivalent: "")
        displayRoot.submenu = displayMenu
        menu.addItem(displayRoot)

        if store.isNowPlayingPluginInstalled {
            let npRoot = NSMenuItem(title: "Now Playing", action: nil, keyEquivalent: "")
            let npMenu = NSMenu()
            let styleHeader = NSMenuItem(title: "Music style", action: nil, keyEquivalent: "")
            styleHeader.isEnabled = false
            npMenu.addItem(styleHeader)
            for (style, title) in [(NowPlayingStyle.inNotch, "In notch"), (.bubble, "Separate bubble")] {
                let item = NSMenuItem(title: title, action: #selector(selectNowPlayingStyle(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = style.rawValue
                item.state = store.nowPlayingStyle == style ? .on : .off
                npMenu.addItem(item)
            }
            npMenu.addItem(.separator())
            let layoutHeader = NSMenuItem(title: "Notch layout", action: nil, keyEquivalent: "")
            layoutHeader.isEnabled = false
            npMenu.addItem(layoutHeader)
            for (layout, title) in [(NowPlayingWingLayout.artAndBars, "Art + bars"), (.leftOnly, "Left only"), (.rightOnly, "Right only")] {
                let item = NSMenuItem(title: title, action: #selector(selectNowPlayingLayout(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = layout.rawValue
                item.state = store.nowPlayingWingLayout == layout ? .on : .off
                npMenu.addItem(item)
            }
            npMenu.addItem(.separator())
            let indicatorHeader = NSMenuItem(title: "Playing indicator", action: nil, keyEquivalent: "")
            indicatorHeader.isEnabled = false
            npMenu.addItem(indicatorHeader)
            for (indicator, title) in [(NowPlayingIndicator.stillBars, "Still bars"), (.movingBars, "Moving bars"), (.glyph, "Music icon")] {
                let item = NSMenuItem(title: title, action: #selector(selectNowPlayingIndicator(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = indicator.rawValue
                item.state = store.nowPlayingIndicator == indicator ? .on : .off
                npMenu.addItem(item)
            }
            npRoot.submenu = npMenu
            menu.addItem(npRoot)
        }

        let chargingBorderItem = NSMenuItem(title: "Charging Border Effect", action: #selector(toggleChargingBorder), keyEquivalent: "")
        chargingBorderItem.target = self
        chargingBorderItem.state = store.chargingBorderEnabled ? .on : .off
        menu.addItem(chargingBorderItem)

        let tabPeekItem = NSMenuItem(title: "Active Tab Peek (Opt-in)", action: #selector(toggleTabPeek), keyEquivalent: "")
        tabPeekItem.target = self
        tabPeekItem.state = store.activeTabPeekEnabled ? .on : .off
        menu.addItem(tabPeekItem)


        menu.addItem(NSMenuItem.sectionHeader(title: "Plugins"))
        // Plugins Submenu (grouped by category; Install / Remove any plugin on demand)
        let pluginsMenu = NSMenu()
        for group in PluginCategory.grouped(BuiltInPluginTemplates.allTemplates) {
            pluginsMenu.addItem(NSMenuItem.sectionHeader(title: group.category.displayName))
            for template in group.templates {
                let installed = store.isPluginInstalled(template.id)
                let title = installed ? "Remove \(template.name)" : "Install \(template.name)"
                let item = NSMenuItem(title: title, action: #selector(togglePlugin(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = template.id
                item.state = installed ? .on : .off
                pluginsMenu.addItem(item)
            }
        }
        pluginsMenu.addItem(.separator())

        let openPluginsFolder = NSMenuItem(title: "Open Plugins Folder…", action: #selector(openPluginsFolder), keyEquivalent: "")
        openPluginsFolder.target = self
        pluginsMenu.addItem(openPluginsFolder)

        let pluginsRoot = NSMenuItem(title: "Plugins (\(store.installedPlugins.count) installed)", action: nil, keyEquivalent: "")
        pluginsRoot.submenu = pluginsMenu
        menu.addItem(pluginsRoot)

        if store.isDictationPluginInstalled {
            let dictationRoot = NSMenuItem(title: "Universal Dictation (⌥D)", action: nil, keyEquivalent: "")
            let dictationMenu = NSMenu()
            let toggleTitle: String = {
                if case .listening = store.dictationPhase { return "Stop & Insert Text (⌥D)" }
                return "Start Dictation (⌥D)"
            }()
            let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(toggleUniversalDictation), keyEquivalent: "")
            toggleItem.target = self
            dictationMenu.addItem(toggleItem)

            let polishItem = NSMenuItem(title: "Polish with Apple Intelligence (Opt-in)", action: #selector(toggleDictationAIPolish), keyEquivalent: "")
            polishItem.target = self
            polishItem.state = store.dictationAIPolishEnabled ? .on : .off
            polishItem.isEnabled = store.aiAvailable
            dictationMenu.addItem(polishItem)

            if !UniversalDictationService.hasAccessibilityPermission {
                dictationMenu.addItem(.separator())
                let axItem = NSMenuItem(title: "Enable Auto-Paste (Accessibility)…", action: #selector(requestDictationAccessibility), keyEquivalent: "")
                axItem.target = self
                dictationMenu.addItem(axItem)
            }
            dictationRoot.submenu = dictationMenu
            menu.addItem(dictationRoot)
        }

        if store.isDiarizationPluginInstalled {
            let speakerItem = NSMenuItem(title: store.betterSpeakerSeparationTitle, action: #selector(toggleBetterSpeakerSeparation), keyEquivalent: "")
            speakerItem.target = self
            speakerItem.state = store.isBetterSpeakerSeparationOn ? .on : .off
            speakerItem.isEnabled = store.speakerModelProgress == nil
            menu.addItem(speakerItem)
        }

        if store.isPhonePluginInstalled {
            let phoneItem = NSMenuItem(title: "Phone Companion & QR Code…", action: #selector(openPhoneCompanion), keyEquivalent: "")
            phoneItem.target = self
            menu.addItem(phoneItem)
        }


        menu.addItem(NSMenuItem.sectionHeader(title: "App"))
        let setupItem = NSMenuItem(title: "Setup & Permissions…", action: #selector(openSetupWindow), keyEquivalent: ",")
        setupItem.keyEquivalentModifierMask = [.control, .option]
        setupItem.target = self
        menu.addItem(setupItem)

        let tourItem = NSMenuItem(title: "Quick Start Guide (3-Step Tour)", action: #selector(startQuickGuide), keyEquivalent: "")
        tourItem.target = self
        menu.addItem(tourItem)

        // Shortcuts & Gestures Quick Reference Submenu
        let shortcutsMenu = NSMenu()
        let shortcutRows: [String] = [
            "\(shortcutLabel)  —  Open / Close Vela Hub",
            "← / → or Two-Finger Swipe  —  Switch Tabs",
            "⌘1 … ⌘7  —  Jump Directly to Tab",
            "⌘[ / ⌘] or ⌃Tab  —  Prev / Next Tab",
            "⌘↩ / ⌘⌫  —  Allow / Deny Approval Banner",
            "⌃⌥,  —  Setup & Permissions",
            "Esc  —  Collapse Notch"
        ]
        for row in shortcutRows {
            let item = NSMenuItem(title: row, action: nil, keyEquivalent: "")
            item.isEnabled = false
            shortcutsMenu.addItem(item)
        }
        let shortcutsRoot = NSMenuItem(title: "Shortcuts & Gestures", action: nil, keyEquivalent: "")
        shortcutsRoot.submenu = shortcutsMenu
        menu.addItem(shortcutsRoot)

        let loginItem = NSMenuItem(title: "Start Vela at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = store.isLaunchAtLoginEnabled ? .on : .off
        menu.addItem(loginItem)

        let updateTitle: String
        if let info = store.updateInfo, info.isUpdateAvailable {
            updateTitle = "Download Vela v\(info.latestVersion)…"
        } else {
            updateTitle = store.isCheckingUpdates ? "Checking for Updates…" : "Check for Updates…"
        }
        let updateItem = NSMenuItem(title: updateTitle, action: #selector(checkOrDownloadUpdate), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit Vela", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func toggleHub() {
        store.toggleHub()
    }

    @objc private func toggleNotchVisibility() {
        store.toggleNotchVisibility()
    }

    @objc private func selectDisplay(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        displayManager.selectDisplay(CGDirectDisplayID(num.uint32Value))
    }

    @objc private func sendSampleAlert(_ sender: NSMenuItem) {
        let payloads: [(String, AgentStatus, String, String, String?)] = [
            ("claude-code", .done, "Auth refactor finished", "Updated middleware and all 24 tests passed.", "http://localhost:3000"),
            ("antigravity", .needsAttention, "Approve deployment plan?", "Waiting for your review before running build.", nil),
            ("codex", .done, "Migration complete", "Generated schema diff and verified rollback.", nil),
            ("my-agent", .done, "Zero-config adapter works!", "Auto-registered dynamically with zero code changes.", nil)
        ]
        guard payloads.indices.contains(sender.tag) else { return }
        let p = payloads[sender.tag]
        Task {
            let json: [String: String] = [
                "adapter": p.0,
                "status": p.1.rawValue,
                "title": p.2,
                "message": p.3
            ].merging(p.4.map { ["url": $0] } ?? [:]) { _, new in new }
            if let data = try? JSONSerialization.data(withJSONObject: json),
               let event = try? await store.registry.normalizeEvent(rawData: data) {
                await store.ingest(event: event)
            }
        }
    }

    @objc private func toggleIntegration(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let shouldConnect = (sender.state != .on)
        Task {
            await store.setIntegrationConnected(shouldConnect, id: id)
        }
    }

    @objc private func openSetupWindow() {
        setupController.show()
    }

    @objc private func togglePlugin(_ sender: NSMenuItem) {
        guard let pluginId = sender.representedObject as? String,
              let template = BuiltInPluginTemplates.allTemplates.first(where: { $0.id == pluginId }) else {
            return
        }
        Task {
            if store.isPluginInstalled(pluginId) {
                await store.removePlugin(id: pluginId)
            } else {
                await store.installPlugin(template)
                if pluginId == BuiltInPluginTemplates.clipboardPluginId {
                    store.expand(tab: .clipboard)
                } else if pluginId == BuiltInPluginTemplates.meetingsPluginId {
                    store.expand(tab: .meetings)
                } else if pluginId == BuiltInPluginTemplates.diarizationPluginId {
                    if !store.isMeetingsPluginInstalled {
                        await store.installPlugin(BuiltInPluginTemplates.meetingsManifest)
                    }
                    store.expand(tab: .meetings)
                } else if pluginId == BuiltInPluginTemplates.portsPluginId {
                    store.expand(tab: .ports)
                } else if pluginId == BuiltInPluginTemplates.statsPluginId {
                    store.expand(tab: .stats)
                } else if pluginId == BuiltInPluginTemplates.eyeCarePluginId {
                    store.expand(tab: .eyeCare)
                } else if pluginId == BuiltInPluginTemplates.scratchpadPluginId {
                    store.expand(tab: .notes)
                } else if pluginId == BuiltInPluginTemplates.gitPluginId || pluginId == BuiltInPluginTemplates.handoffPluginId {
                    store.expand(tab: .activity)
                } else if pluginId == BuiltInPluginTemplates.cleanerPluginId {
                    store.expand(tab: .clean)
                } else if pluginId == BuiltInPluginTemplates.phonePluginId {
                    phoneController.show()
                }
            }
        }
    }

    @objc private func openPhoneCompanion() {
        phoneController.show()
    }

    @objc private func openPluginsFolder() {
        Task {
            let dir = await store.pluginManager.directoryURL
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            NSWorkspace.shared.open(dir)
        }
    }

    @objc private func openAdaptersFolder() {
        Task {
            let dir = await store.registry.adaptersFolderURL
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            NSWorkspace.shared.open(dir)
        }
    }

    @objc private func reloadCustomAdapters() {
        Task {
            await store.registry.reloadUserAdapters()
        }
    }

    @objc private func toggleChargingBorder() {
        store.chargingBorderEnabled.toggle()
    }

    @objc private func toggleUniversalDictation() {
        store.toggleUniversalDictation()
    }

    @objc private func selectNowPlayingLayout(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let v = NowPlayingWingLayout(rawValue: raw) {
            store.nowPlayingWingLayout = v
        }
    }

    @objc private func selectApprovalStyle(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let v = ApprovalPromptStyle(rawValue: raw) {
            store.approvalPromptStyle = v
        }
    }

    @objc private func selectNowPlayingStyle(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let v = NowPlayingStyle(rawValue: raw) {
            store.nowPlayingStyle = v
        }
    }

    @objc private func selectNowPlayingIndicator(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let v = NowPlayingIndicator(rawValue: raw) {
            store.nowPlayingIndicator = v
        }
    }

    @objc private func toggleDictationAIPolish() {
        store.dictationAIPolishEnabled.toggle()
    }

    @objc private func toggleBetterSpeakerSeparation() {
        Task { await store.toggleBetterSpeakerSeparation() }
    }

    @objc private func requestDictationAccessibility() {
        store.requestDictationAccessibility()
    }

    // MARK: Share shelf + LocalDrop

    private func addShareItems(to menu: NSMenu) {
        let shelf = ShareShelfModel.shared
        menu.addItem(NSMenuItem.sectionHeader(title: "Share"))

        let shelfItem = NSMenuItem(title: "Share Shelf (Drag a File to the Notch)", action: #selector(toggleShareShelf), keyEquivalent: "")
        shelfItem.target = self
        shelfItem.state = shelf.shelfEnabled ? .on : .off
        menu.addItem(shelfItem)

        let receiveTitle: String
        if let until = shelf.receiveUntil, until > Date() {
            receiveTitle = "Stop Receiving (\(ShareShelfLogic.countdownText(until: until)))"
        } else {
            receiveTitle = "Receive with LocalDrop (10 min)"
        }
        let receiveItem = NSMenuItem(title: receiveTitle, action: #selector(toggleReceiving), keyEquivalent: "")
        receiveItem.target = self
        menu.addItem(receiveItem)

        let readyItem = NSMenuItem(title: "LocalDrop Always Ready", action: #selector(toggleLocalDropAlwaysReady), keyEquivalent: "")
        readyItem.target = self
        readyItem.state = shelf.alwaysReady ? .on : .off
        readyItem.toolTip = "Keeps LocalDrop loaded so files and texts can reach this Mac anytime. Uses more memory."
        menu.addItem(readyItem)

        let linkItem = NSMenuItem(title: shelf.isLinked ? "Unlink My Browser…" : "Link with My Browser…",
                                  action: #selector(toggleBrowserLink), keyEquivalent: "")
        linkItem.target = self
        linkItem.toolTip = shelf.isLinked
            ? "Linked with your browser."
            : "Makes your browser and this Mac show up as one LocalDrop device."
        menu.addItem(linkItem)
    }

    @objc private func toggleBrowserLink() {
        let shelf = ShareShelfModel.shared
        // The code and the Approve question show in the notch, so it has to be visible.
        if store.isNotchHidden { store.showNotch() }
        if shelf.isLinked { shelf.askUnlink() } else { shelf.linkBrowser() }
    }

    @objc private func toggleShareShelf() {
        ShareShelfModel.shared.shelfEnabled.toggle()
    }

    @objc private func toggleReceiving() {
        let shelf = ShareShelfModel.shared
        if shelf.isReceiving { shelf.stopReceiving() } else { shelf.startReceiving() }
    }

    @objc private func toggleLocalDropAlwaysReady() {
        ShareShelfModel.shared.alwaysReady.toggle()
    }

    @objc private func toggleHaptics() {
        store.hapticsEnabled.toggle()
        // Test pulse so the user can feel it right away (only while a finger rests on the trackpad).
        if store.hapticsEnabled { VelaHaptics.expandCollapse() }
    }

    @objc private func toggleHeaderBatteries() {
        store.showHeaderBatteries.toggle()
    }

    @objc private func selectHoverAction(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let v = NotchHoverAction(rawValue: raw) {
            store.hoverAction = v
        }
    }

    @objc private func toggleDND() {
        store.isDoNotDisturb.toggle()
    }

    @objc private func toggleTabPeek() {
        store.activeTabPeekEnabled.toggle()
    }

    @objc private func toggleAwayMode() {
        store.awayModeEnabled.toggle()
    }

    @objc private func toggleLaunchAtLogin() {
        store.setLaunchAtLogin(!store.isLaunchAtLoginEnabled)
    }

    @objc private func checkOrDownloadUpdate() {
        Task { @MainActor in
            let info = await store.checkForUpdates(silent: false)
            let alert = NSAlert()
            if let info, info.isUpdateAvailable {
                alert.messageText = "Vela v\(info.latestVersion) is Available"
                alert.informativeText = "You're currently running Vela v\(info.currentVersion). Download the latest DMG or view the release notes on GitHub."
                alert.alertStyle = .informational
                alert.addButton(withTitle: "Download DMG")
                alert.addButton(withTitle: "Release Notes")
                alert.addButton(withTitle: "Later")
                NSApp.activate(ignoringOtherApps: true)
                let response = alert.runModal()
                if response == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(info.downloadURL)
                } else if response == .alertSecondButtonReturn {
                    NSWorkspace.shared.open(info.releaseURL)
                }
            } else if let info {
                alert.messageText = "You're Up to Date"
                alert.informativeText = "Vela v\(info.currentVersion) is the latest version (latest GitHub release: v\(info.latestVersion))."
                alert.alertStyle = .informational
                alert.addButton(withTitle: "OK")
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            } else {
                alert.messageText = "Couldn't Check for Updates"
                alert.informativeText = "Unable to reach GitHub Releases right now. Check your internet connection and try again."
                alert.alertStyle = .warning
                alert.addButton(withTitle: "OK")
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    @objc private func startQuickGuide() {
        store.startOnboardingTour()
    }

    @objc private func selectNotchShape(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let style = NotchShapeStyle(rawValue: raw) else { return }
        store.notchShapeStyle = style
    }

    @objc private func selectNotchSize(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let preset = NotchSizePreset(rawValue: raw) else { return }
        store.applyNotchSizePreset(preset)
        store.expand()
    }

    @objc private func resetNotchSize() {
        store.resetNotchSize()
    }

    @objc private func toggleBotMotion() {
        store.botMotionEnabled.toggle()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
