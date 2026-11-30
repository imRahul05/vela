import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import VelaCore

/// Sleek window for Vela's optional Phone Companion plugin:
/// 1. Local Wi-Fi / Tailscale QR Code (zero cloud, instant live status + Smart Clipboard mirror).
/// 2. Free 5G Anywhere Push & AES-256-GCM Encrypted Relay (ntfy.sh, Telegram Bot, or free Vercel webhook).
@MainActor
public final class PhoneCompanionWindowController {
    private let store: VelaStore
    private var window: NSWindow?

    public init(store: VelaStore) {
        self.store = store
    }

    public func show() {
        store.collapse()
        store.refreshPhoneAddresses()

        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingView(rootView: PhoneCompanionView(store: store))
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Vela Phone Companion"
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.backgroundColor = NSColor(calibratedRed: 0.055, green: 0.06, blue: 0.075, alpha: 1.0)
        win.appearance = NSAppearance(named: .darkAqua)
        win.center()
        win.contentView = hosting
        win.isReleasedWhenClosed = false
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = win
    }
}

private enum PhoneTab: String, CaseIterable, Identifiable {
    case localQR = "Local Wi-Fi & QR"
    case remote5G = "5G Anywhere ($0)"
    var id: String { rawValue }
}

private struct PhoneCompanionView: View {
    @Bindable var store: VelaStore
    @State private var selectedTab: PhoneTab = .localQR
    @State private var copiedLabel: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Color(hex: "#38BDF8"))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Vela Phone Companion")
                        .font(.system(size: 15, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white)
                    Text("Local Wi-Fi QR dashboard + $0 encrypted 5G push alerts")
                        .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.5))
                }
                Spacer()
                Circle()
                    .fill(store.isPhoneServerRunning ? Color(hex: "#34D399") : Color(hex: "#FBBF24"))
                    .frame(width: 8, height: 8)
            }
            .padding(.top, 8)

            // Segmented Tab Bar
            HStack(spacing: 4) {
                ForEach(PhoneTab.allCases) { tab in
                    let active = selectedTab == tab
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { selectedTab = tab }
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(active ? .black : .white.opacity(0.68))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(active ? Color.white : Color.clear, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Color.white.opacity(0.07), in: Capsule())

            if selectedTab == .localQR {
                localQRView
            } else {
                remote5GView
            }

            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(width: 520, height: 560)
        .onAppear { store.refreshPhoneAddresses() }
    }

    // MARK: - Local Wi-Fi & QR Tab
    private var localQRView: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let urlString = store.phoneLanURL, let qrImage = Self.makeQRCode(from: urlString) {
                HStack(spacing: 16) {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 156, height: 156)
                        .padding(10)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Scan with your Phone Camera")
                            .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white)
                        Text("Opens Vela's live mobile dashboard over your local Wi-Fi—see running Claude Code & Antigravity chats and tap to copy from your Mac's Smart Clipboard.")
                            .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.62))
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 8) {
                            Button("Copy URL") {
                                copy(urlString, label: "Copied Wi-Fi URL")
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(Color.white, in: Capsule())

                            Button("New Token") {
                                store.regeneratePhoneToken()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.08), in: Capsule())
                        }
                    }
                }
                .padding(14)
                .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                Text("Connect your Mac to Wi-Fi to generate a local QR code.")
                    .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            // Free Tailscale 5G Bonus
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "lock.shield.fill")
                        .foregroundStyle(Color(hex: "#34D399"))
                    Text("Zero-Cost 5G via Tailscale (WireGuard Encrypted)")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white)
                }
                if let tsURL = store.phoneTailscaleURL {
                    HStack {
                        Text(tsURL)
                            .font(.system(size: 10, weight: .regular, design: .monospaced))
                            .foregroundStyle(Color(hex: "#34D399"))
                            .lineLimit(1)
                        Spacer()
                        Button("Copy") { copy(tsURL, label: "Copied Tailscale 5G URL") }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white)
                    }
                } else {
                    Text("Optional: Install free Tailscale on your Mac + phone and this exact local dashboard works over 5G anywhere with zero cloud servers.")
                        .font(.system(size: 10, weight: .regular, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if let copiedLabel {
                Text(copiedLabel)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(hex: "#34D399"))
            }
        }
    }

    // MARK: - 5G Anywhere ($0 & Encrypted) Tab
    private var remote5GView: some View {
        VStack(spacing: 10) {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 11) {
                    // 1. ntfy.sh (Easiest Free 5G Push)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("1. ntfy.sh (Free 5G Push — Easiest)")
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white)
                            Spacer()
                            Button("Generate Secret") {
                                store.generateRandomNtfyTopic()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color(hex: "#7DD3FC"))
                        }
                        TextField("Secret topic (e.g. vela-a94f2b81c0)", text: $store.ntfyTopic)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11, weight: .regular, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Text("Install the free 'ntfy' app on iPhone/Android and subscribe to this exact secret topic.")
                            .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.48))
                    }
                    .padding(11)
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                    // 2. Telegram Bot (Free 5G Push)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("2. Telegram Bot (Free 5G Push)")
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white)
                            Spacer()
                            if !store.telegramBotToken.isEmpty && !store.telegramChatId.isEmpty {
                                Text("Configured")
                                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                                    .foregroundStyle(Color(hex: "#34D399"))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color(hex: "#34D399").opacity(0.14), in: Capsule())
                            }
                        }
                        TextField("Bot Token from @BotFather", text: $store.telegramBotToken)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11, weight: .regular, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        TextField("Numeric Chat ID (from @userinfobot)", text: $store.telegramChatId)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11, weight: .regular, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Text("Tip: Tap Start on your new bot in Telegram so it can message you.")
                            .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.48))
                    }
                    .padding(11)
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                    // 3. Dynamic Multi-User Vercel Cloud Companion (AES-256-GCM E2E Encrypted)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(Color(hex: "#34D399"))
                            Text("3. Vela Cloud Web App (Free Vercel · E2E Encrypted)")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white)
                        }
                        TextField("Hosted or self-hosted URL (e.g. https://vela-sync.vercel.app)", text: $store.encryptedWebhookURL)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11, weight: .regular, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                        if let cloudURL = store.cloudPhoneCompanionURL, let qr = Self.makeQRCode(from: cloudURL) {
                            HStack(spacing: 12) {
                                Image(nsImage: qr)
                                    .interpolation(.none)
                                    .resizable()
                                    .frame(width: 96, height: 96)
                                    .padding(6)
                                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                                VStack(alignment: .leading, spacing: 5) {
                                    Text("Scan for 5G Phone Dashboard")
                                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                        .foregroundStyle(.white)
                                    Text("Private channel \(store.phoneChannelId.prefix(8))… · Your AES-256 key stays in the #fragment and never touches Vercel.")
                                        .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.55))
                                        .fixedSize(horizontal: false, vertical: true)
                                    Button("Copy 5G Phone Link") {
                                        copy(cloudURL, label: "Copied encrypted 5G phone link")
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(Color(hex: "#7DD3FC"))
                                }
                            }
                            .padding(.top, 2)
                        } else {
                            Text("Paste your hosted Vercel URL (or self-host web-companion/) to generate your private 5G QR code.")
                                .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.48))
                        }
                    }
                    .padding(11)
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                    Toggle("Only forward to phone when I'm away from Mac", isOn: $store.onlyForwardPhoneWhenAway)
                        .toggleStyle(.switch)
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(.bottom, 4)
            }

            // Pinned Always-Visible Feedback Banner (no scrolling needed!)
            if let status = store.phoneTestStatus ?? copiedLabel {
                let isOK = store.phoneTestStatus != nil ? store.phoneTestSucceeded : true
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: isOK ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(isOK ? Color(hex: "#34D399") : Color(hex: "#FBBF24"))
                        .padding(.top, 1)
                    Text(status)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(
                    (isOK ? Color(hex: "#34D399") : Color(hex: "#FBBF24")).opacity(0.14),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder((isOK ? Color(hex: "#34D399") : Color(hex: "#FBBF24")).opacity(0.35), lineWidth: 0.75)
                )
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // Pinned Action Bar (always visible without scrolling)
            HStack(spacing: 10) {
                Button("Save") {
                    Task { await store.saveAndApplyPhoneRelays() }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.1), in: Capsule())

                Button {
                    Task { await store.sendTestPhoneAlert() }
                } label: {
                    HStack(spacing: 6) {
                        if store.isSendingPhoneTest {
                            ProgressView().controlSize(.mini).tint(.black)
                        }
                        Text(store.isSendingPhoneTest ? "Sending…" : "Save & Send Test Alert")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 7)
                    .background(Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(store.isSendingPhoneTest)

                Spacer()
            }
            .padding(.top, 2)
        }
    }

    private func copy(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedLabel = label
    }

    private static func makeQRCode(from string: String) -> NSImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: 156, height: 156))
    }
}
