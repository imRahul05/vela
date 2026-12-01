import SwiftUI
import VelaCore

struct AskTabView: View {
    @Bindable var store: VelaStore
    @FocusState private var isInputFocused: Bool
    @State private var dispatchSelection: String = "apple" // "apple", "auto", or HandoffTarget.rawValue

    private let suggestions = [
        "Open localhost:3000 in Brave",
        "Search SwiftUI notch in DuckDuckGo",
        "Focus Antigravity"
    ]

    private func submitPrompt() {
        let prompt = store.askPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        if store.isHandoffPluginInstalled && dispatchSelection != "apple" {
            let explicitTarget: HandoffTarget? = (dispatchSelection == "auto") ? nil : HandoffTarget(rawValue: dispatchSelection)
            store.askPrompt = ""
            _ = store.dispatchDirectPrompt(prompt, target: explicitTarget, workspaceOverride: store.lastWorkspacePath)
        } else {
            Task { await store.runAskCommand() }
        }
    }

    @ViewBuilder
    private var askRoutePills: some View {
        if store.isHandoffPluginInstalled {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    routePill(id: "apple", label: "Apple AI", symbol: "sparkles", tint: Color(hex: "#93C5FD"))
                    routePill(id: "auto", label: "Auto Route", symbol: "arrow.triangle.branch", tint: Color(hex: "#34D399"))
                    ForEach(store.availableHandoffTargets) { target in
                        routePill(id: target.rawValue, label: target.displayName, symbol: nil, tint: Color(hex: target.accentHex))
                    }
                }
            }
        }
    }

    private var askLeadingIconColor: Color {
        if dispatchSelection == "apple" {
            return store.aiAvailable ? Color(hex: "#93C5FD") : Color.white.opacity(0.4)
        }
        return Color(hex: "#34D399")
    }

    private var askSendTint: Color {
        dispatchSelection == "apple" ? Color(hex: "#93C5FD") : Color(hex: "#34D399")
    }

    private var askInputPlaceholder: String {
        dispatchSelection == "apple"
            ? "Ask Vela (e.g. \"open localhost:3000 in Brave\")…"
            : "Dispatch task (e.g. \"verify auth diff\" or \"fix failing test\")…"
    }

    @ViewBuilder
    private var askTrailingControls: some View {
        if store.isAskRunning {
            ProgressView()
                .controlSize(.small)
                .tint(.white)
        } else {
            Button {
                isInputFocused = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
                }
            } label: {
                Image(systemName: "mic.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.68))
                    .frame(width: 20, height: 20)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Speak with macOS Dictation")

            if !store.askPrompt.isEmpty {
                Button {
                    submitPrompt()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(askSendTint)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var askInputRow: some View {
        HStack(spacing: 8) {
            Image(systemName: dispatchSelection == "apple" ? "sparkles" : "arrow.triangle.swap")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(askLeadingIconColor)

            TextField(askInputPlaceholder, text: $store.askPrompt)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.white)
                .focused($isInputFocused)
                .onSubmit {
                    submitPrompt()
                }

            askTrailingControls
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
        )
    }

    @ViewBuilder
    private var askReplyOrSuggestions: some View {
        if let reply = store.askReply, !reply.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: "#34D399"))
                Text(reply)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(2)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(0.05))
            )
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(suggestions, id: \.self) { chip in
                        Button {
                            store.askPrompt = chip
                            Task { await store.runAskCommand() }
                        } label: {
                            Text(chip)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.72))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color.white.opacity(0.06), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            askRoutePills

            // Command input powered by Apple Intelligence (FoundationModels) or Direct Agent Dispatch
            askInputRow

            askReplyOrSuggestions

            HStack(spacing: 5) {
                Circle()
                    .fill(store.aiAvailable ? Color(hex: "#34D399") : Color(hex: "#FBBF24"))
                    .frame(width: 5, height: 5)
                Text(store.aiAvailable ? "Apple Intelligence on-device active" : "Smart fallback active (enable Apple Intelligence in System Settings)")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.42))
                Spacer()
            }
        }
    }

    private func routePill(id: String, label: String, symbol: String?, tint: Color) -> some View {
        let active = dispatchSelection == id
        return Button {
            dispatchSelection = id
        } label: {
            HStack(spacing: 4) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(active ? tint : .white.opacity(0.55))
                } else {
                    Circle()
                        .fill(tint)
                        .frame(width: 5, height: 5)
                }
                Text(label)
                    .font(.system(size: 9.5, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(active ? .white : .white.opacity(0.62))
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(active ? tint.opacity(0.22) : Color.white.opacity(0.06), in: Capsule())
            .overlay(Capsule().strokeBorder(active ? tint.opacity(0.5) : Color.clear, lineWidth: 0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
