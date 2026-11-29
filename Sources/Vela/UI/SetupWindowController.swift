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
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Vela Setup & Permissions"
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 1.0)
        win.appearance = NSAppearance(named: .darkAqua)
        win.center()
        win.contentView = hosting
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
                        .foregroundStyle(.white)
                    Text("100% local on your Mac • No cloud, no telemetry")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
            }
            .padding(.top, 8)

            // Section 1: Auto-Detected AI Agents
            VStack(alignment: .leading, spacing: 8) {
                Text("AUTO-DETECTED AI AGENTS")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))

                ForEach(store.integrationStatuses) { item in
                    HStack(spacing: 10) {
                        Circle()
                            .fill(Color(hex: item.accentHex))
                            .frame(width: 8, height: 8)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.displayName)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white)
                            Text(item.isInstalled
                                 ? (item.isConnected ? "Connected automatically" : "Detected on this Mac")
                                 : "Not installed yet")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.5))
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
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

            // Section 2: Guided macOS System Permissions (Optional)
            VStack(alignment: .leading, spacing: 8) {
                Text("OPTIONAL MACOS PERMISSIONS")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))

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
                    .foregroundStyle(.white.opacity(0.45))

                VStack(spacing: 5) {
                    ShortcutHintRow(keys: "⌃⌥Space", action: "Open / close Vela Hub (or un-hide Notch)")
                    ShortcutHintRow(keys: "← / → · Swipe", action: "Switch tabs (two-finger swipe or arrow keys)")
                    ShortcutHintRow(keys: "⌘1 … ⌘7", action: "Jump directly to any tab (⌘[ / ⌘] also work)")
                    ShortcutHintRow(keys: "⌘↩ / ⌘⌫", action: "Allow or Deny a live permission banner")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Spacer(minLength: 0)

            HStack {
                Text("Press Esc anytime to collapse the Notch")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
                Spacer()
                Button("Done") {
                    onDone()
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#6EA8FF"))
            }
        }
        .padding(22)
        .frame(width: 468, height: 650)
        .onAppear {
            Task { await store.refreshIntegrations() }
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
                .foregroundStyle(Color(hex: "#7DD3FC"))
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            Text(action)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.75))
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
                    .foregroundStyle(.white)
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.52))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            Button(badgeText, action: action)
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(badgeGreen ? Color(hex: "#34D399") : .white.opacity(0.85))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    (badgeGreen ? Color(hex: "#34D399").opacity(0.15) : Color.white.opacity(0.1)),
                    in: Capsule()
                )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
