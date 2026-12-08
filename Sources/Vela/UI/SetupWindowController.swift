import AppKit
import SwiftUI
import VelaCore

/// Guided, local-privacy Setup & Permissions window shown on first launch (or from Menubar -> Setup & Permissions…).
@MainActor
public final class SetupWindowController {
    private let store: VelaStore
    private var window: NSWindow?

    public init(store: VelaStore) {
        self.store = store
    }

    public func show() {
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let contentView = SetupPermissionsView(store: store, onDone: { [weak self] in
            self?.window?.close()
            if let store = self?.store, !store.hasCompletedOnboardingTour {
                store.startOnboardingTour()
            }
        })
        let hosting = NSHostingView(rootView: contentView)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 468, height: 650),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Vela Setup & Permissions"
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isMovableByWindowBackground = true
        win.isOpaque = false
        win.backgroundColor = .clear
        win.contentMinSize = NSSize(width: 468, height: 420)
        win.contentMaxSize = NSSize(width: 468, height: 1200)
        // Whole window is native Liquid Glass; appearance follows the system (light + dark)
        let glass = NSGlassEffectView()
        glass.style = .regular
        glass.cornerRadius = 16
        hosting.sizingOptions = []
        glass.contentView = hosting
        win.contentView = glass
        win.center()
        win.isReleasedWhenClosed = false
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.window = win
    }
}

private struct SetupPermissionsView: View {
    let store: VelaStore
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack(spacing: 10) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 40, height: 40)
                } else {
                    NotchBotDoodleView(status: .working, accentHex: "#6EA8FF")
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to Vela")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                    Text("100% local on your Mac • No cloud, no telemetry")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.top, 8)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    // Section 1: Auto-Detected AI Agents
                    VStack(alignment: .leading, spacing: 8) {
                        Text("AUTO-DETECTED AI AGENTS")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)

                        ForEach(store.integrationStatuses) { item in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(Color(hex: item.accentHex))
                                    .frame(width: 8, height: 8)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.displayName)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(.primary)
                                    Text(item.isInstalled
                                         ? (item.isConnected ? "Connected automatically" : "Detected on this Mac")
                                         : "Not installed yet")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Toggle("", isOn: Binding(
                                    get: { item.isConnected },
                                    set: { newValue in
                                        Task { await store.setIntegrationConnected(newValue, id: item.id) }
                                    }
                                ))
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .disabled(!item.isInstalled && !item.isConnected)
                            }
                            .roundedFill(Color.primary.opacity(0.06), radius: 12, h: 12, v: 9)
                        }
                    }

                    // Section 2: Guided macOS System Permissions (Optional)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("OPTIONAL MACOS PERMISSIONS")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)

                        PermissionGuideRow(
                            icon: "sparkles",
                            iconColor: Color(hex: "#93C5FD"),
                            title: "Apple Intelligence (On-Device)",
                            detail: store.aiAvailable
                                ? "Active on Apple Silicon — summarizes long alerts locally."
                                : "Enable in System Settings → Apple Intelligence & Siri for on-device summaries.",
                            badgeText: store.aiAvailable ? "Active" : "Settings →",
                            badgeGreen: store.aiAvailable,
                            action: {
                                openSystemSettings("x-apple.systempreferences:com.apple.Siri-Settings.extension")
                            }
                        )

                        PermissionGuideRow(
                            icon: "globe",
                            iconColor: Color(hex: "#38BDF8"),
                            title: "Browser Active Tab Peek (Optional)",
                            detail: "Launching & searching Chrome, Brave, DuckDuckGo, and Safari needs zero permissions. Only enable Automation if you want Active Tab Peek.",
                            badgeText: "Automation →",
                            badgeGreen: false,
                            action: {
                                openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
                            }
                        )

                        PermissionGuideRow(
                            icon: "power",
                            iconColor: Color(hex: "#34D399"),
                            title: "Start Vela at Login",
                            detail: store.isLaunchAtLoginEnabled
                                ? "Enabled via macOS Login Items — Vela starts automatically."
                                : "Automatically launch Vela in your notch whenever you log in.",
                            badgeText: store.isLaunchAtLoginEnabled ? "Enabled ✓" : "Enable",
                            badgeGreen: store.isLaunchAtLoginEnabled,
                            action: {
                                store.setLaunchAtLogin(!store.isLaunchAtLoginEnabled)
                            }
                        )

                        PermissionGuideRow(
                            icon: "arrow.down.circle",
                            iconColor: Color(hex: "#A78BFA"),
                            title: "Software Updates (v\(store.lifecycleService.currentAppVersion))",
                            detail: store.updateStatusMessage
                                ?? ((store.updateInfo?.isUpdateAvailable == true)
                                    ? "Vela v\(store.updateInfo!.latestVersion) is available on GitHub Releases."
                                    : "Checks GitHub Releases silently — zero telemetry."),
                            badgeText: (store.updateInfo?.isUpdateAvailable == true)
                                ? "Download →"
                                : (store.isCheckingUpdates ? "Checking…" : "Check Now"),
                            badgeGreen: store.updateInfo?.isUpdateAvailable == true,
                            action: {
                                if let info = store.updateInfo, info.isUpdateAvailable {
                                    NSWorkspace.shared.open(info.downloadURL)
                                } else {
                                    Task { await store.checkForUpdates(silent: false) }
                                }
                            }
                        )

                        PermissionGuideRow(
                            icon: "waveform.badge.mic",
                            iconColor: Color(hex: "#F472B6"),
                            title: "System Audio Recording (Meeting Transcriber)",
                            detail: store.meetingPermissions.state(.systemAudio).isGranted
                                ? "Allowed. Vela can hear the other people on your calls."
                                : (store.meetingPermissions.state(.systemAudio) == .denied
                                    ? "Blocked — permission belongs to an older Vela build. \(TCCReset.explanation)"
                                    : "Lets the Meeting Transcriber hear remote voices. macOS asks the first time you press Transcribe."),
                            badgeText: store.meetingPermissions.state(.systemAudio).isGranted
                                ? "Allowed ✓"
                                : (store.meetingPermissions.state(.systemAudio) == .denied ? "Reset & ask again" : "Grant"),
                            badgeGreen: store.meetingPermissions.state(.systemAudio).isGranted,
                            action: {
                                if store.meetingPermissions.state(.systemAudio) == .denied {
                                    Task { await store.resetSystemAudioPermission() }
                                } else {
                                    Task { await store.requestMeetingPermission(.systemAudio) }
                                }
                            }
                        )

                        PermissionGuideRow(
                            icon: "calendar",
                            iconColor: Color(hex: "#38BDF8"),
                            title: "Calendar (Optional — Meeting Transcriber)",
                            detail: store.meetingPermissions.state(.calendar).isGranted
                                ? "Allowed. Meeting notes use the event title and attendees. Read-only, never leaves your Mac."
                                : "Names meeting notes after your calendar event and lists attendees. Read-only and local.",
                            badgeText: store.meetingPermissions.state(.calendar).isGranted ? "Allowed ✓" : "Grant",
                            badgeGreen: store.meetingPermissions.state(.calendar).isGranted,
                            action: {
                                Task { await store.requestMeetingPermission(.calendar) }
                            }
                        )

                        PermissionGuideRow(
                            icon: "internaldrive",
                            iconColor: Color(hex: "#FBBF24"),
                            title: "Full Disk Access (Optional — Cleaner)",
                            detail: "Only needed if you want Vela's Storage Heatmap to scan protected folders like Desktop, Documents, and Movies without prompts.",
                            badgeText: "Disk Access →",
                            badgeGreen: false,
                            action: {
                                openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
                            }
                        )
                    }

                    // Section 3: Shortcuts & Gestures Cheat Sheet
                    VStack(alignment: .leading, spacing: 6) {
                        Text("SHORTCUTS & GESTURES")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)

                        VStack(spacing: 5) {
                            ShortcutHintRow(keys: "⌃⌥Space", action: "Open / close Vela Hub (or un-hide Notch)")
                            ShortcutHintRow(keys: "Hover notch", action: "Opens the hub (change under On Hover: Expand / Peek / Off)")
                            ShortcutHintRow(keys: "← / → · Swipe", action: "Switch tabs (two-finger swipe or arrow keys)")
                            ShortcutHintRow(keys: "⌘1 … ⌘7", action: "Jump directly to any tab (⌘[ / ⌘] also work)")
                            ShortcutHintRow(keys: "⌘↩ / ⌘⌫", action: "Allow or Deny a live permission banner")
                            ShortcutHintRow(keys: "⌃⌥,", action: "Open this Setup & Permissions window")
                        }
                        .roundedFill(Color.primary.opacity(0.06), radius: 12, h: 12, v: 9)
                    }
                }
                .padding(.bottom, 4)
            }
            .scrollIndicators(.automatic)
            .scrollEdgeEffectStyle(.soft, for: .vertical)

            HStack {
                Text("Press Esc anytime to collapse the Notch")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") {
                    onDone()
                }
                .buttonStyle(.glassProminent)
                .tint(Color(hex: "#6EA8FF"))
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 22)
        .padding(.bottom, 18)
        .frame(minWidth: 468, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity, alignment: .top)
        .onAppear {
            Task { await store.refreshIntegrations() }
            store.meetingPermissions.refresh()
        }
    }

    private func openSystemSettings(_ urlString: String) {
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct ShortcutHintRow: View {
    let keys: String
    let action: String

    var body: some View {
        HStack(spacing: 8) {
            Text(keys)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.accentColor)
                .roundedFill(Color.primary.opacity(0.07), radius: 5, h: 6, v: 2.5)
            Text(action)
                .font(.system(size: 11))
                .foregroundStyle(.primary.opacity(0.8))
            Spacer(minLength: 0)
        }
    }
}

private struct PermissionGuideRow: View {
    let icon: String
    let iconColor: Color
    let title: String
    let detail: String
    let badgeText: String
    let badgeGreen: Bool
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: 26, height: 26)
                .background(iconColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            Button(badgeText, action: action)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(badgeGreen ? Color.green : Color.primary)
                .buttonStyle(.glass)
                .controlSize(.small)
                .fixedSize()
        }
        .roundedFill(Color.primary.opacity(0.06), radius: 12, h: 12, v: 9)
    }
}

