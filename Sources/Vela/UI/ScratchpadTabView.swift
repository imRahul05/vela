import AppKit
import SwiftUI
import VelaCore

struct ScratchpadTabView: View {
    @Bindable var store: VelaStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField("Jot or dictate a prompt for any agent…", text: $store.scratchpadDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white)
                    .onSubmit {
                        Task { await store.saveScratchpadDraft() }
                    }

                Button {
                    NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
                } label: {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(hex: "#38BDF8"))
                        .frame(width: 24, height: 24)
                        .background(Color(hex: "#38BDF8").opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Dictate with macOS Voice")

                Button {
                    Task { await store.saveScratchpadDraft() }
                } label: {
                    Text("Save")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(store.scratchpadDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.1), lineWidth: 0.75)
            )

            if let feedback = store.scratchpadFeedback {
                Text(feedback)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(hex: "#34D399"))
            }

            if store.scratchpadNotes.isEmpty {
                VStack(spacing: 5) {
                    Text("No saved prompts yet")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                    Text("Dictate or type reusable prompts here, pin favorites, and 1-click copy into Claude Code, Antigravity, or Codex.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.42))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 6) {
                        ForEach(store.scratchpadNotes) { note in
                            HStack(spacing: 8) {
                                Text(note.text)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.white.opacity(0.9))
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                Button {
                                    store.copyScratchpadNote(note)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.white.opacity(0.75))
                                }
                                .buttonStyle(.plain)
                                .help("Copy prompt")

                                Button {
                                    Task { await store.togglePinScratchpadNote(note) }
                                } label: {
                                    Image(systemName: note.isPinned ? "pin.fill" : "pin")
                                        .font(.system(size: 10))
                                        .foregroundStyle(note.isPinned ? Color(hex: "#FBBF24") : .white.opacity(0.4))
                                }
                                .buttonStyle(.plain)

                                Button {
                                    Task { await store.deleteScratchpadNote(note) }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.white.opacity(0.38))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
                .frame(maxHeight: 142)
            }
        }
    }
}
