import SwiftUI
import VelaCore

struct AskTabView: View {
    @Bindable var store: VelaStore
    @FocusState private var isInputFocused: Bool

    private let suggestions = [
        "Open localhost:3000 in Brave",
        "Search SwiftUI notch in DuckDuckGo",
        "Focus Antigravity"
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Command input powered by Apple Intelligence (FoundationModels)
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(store.aiAvailable ? Color(hex: "#93C5FD") : .white.opacity(0.4))

                TextField("Ask Vela (e.g. \"open localhost:3000 in Brave\")…", text: $store.askPrompt)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                    .focused($isInputFocused)
                    .onSubmit {
                        Task { await store.runAskCommand() }
                    }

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
                            Task { await store.runAskCommand() }
                        } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(Color(hex: "#93C5FD"))
                        }
                        .buttonStyle(.plain)
                    }
                }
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
}
