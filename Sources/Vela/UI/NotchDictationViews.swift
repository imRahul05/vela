import SwiftUI
import VelaCore

// Dictation drop-down pieces; the audio level / AI polish state are read here, not in NotchRootView.body.

struct DictationTopBar: View {
    let store: VelaStore
    let hasHardwareNotch: Bool
    let notchWidth: CGFloat
    let notchEarRadius: CGFloat
    let notchHeight: CGFloat

    @ViewBuilder
    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                switch store.dictationPhase {
                case .listening(let engine):
                    MeetingRecWaveView(audioLevel: store.dictationAudioLevel)
                    Text(engine == .neuralSpeech ? "Neural" : "Dictation")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color(hex: "#6EE7B7"))
                        .lineLimit(1)
                case .polishing:
                    Image(systemName: "sparkles")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(hex: "#A78BFA"))
                    Text("Polishing")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color(hex: "#C4B5FD"))
                case .inserted(_, let autoPasted):
                    Image(systemName: autoPasted ? "checkmark.circle.fill" : "doc.on.clipboard.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(autoPasted ? Color(hex: "#34D399") : Color(hex: "#FBBF24"))
                    Text(autoPasted ? "Typed" : "Copied · ⌘V")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(autoPasted ? Color(hex: "#6EE7B7") : Color(hex: "#FDE68A"))
                case .error:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(hex: "#F87171"))
                    Text("Dictation")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color(hex: "#FCA5A5"))
                case .idle:
                    EmptyView()
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if hasHardwareNotch {
                Color.clear
                    .frame(width: notchWidth + 14)
            }

            HStack(spacing: 6) {
                Spacer(minLength: 0)
                if case .listening = store.dictationPhase {
                    Button {
                        store.toggleUniversalDictation()
                    } label: {
                        Text("Done · ⌥D")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(.black)
                            .capsuleChip(Color.white, h: 8.5, v: 3)
                    }
                    .buttonStyle(.plain)
                    .help("Finish & insert text (⌥D)")

                    Button {
                        store.cancelUniversalDictation()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white.opacity(0.65))
                            .frame(width: 18, height: 18)
                            .background(Color.white.opacity(0.10), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Cancel dictation")
                } else if case .inserted(_, true) = store.dictationPhase, !store.lastDictatedText.isEmpty {
                    Button {
                        store.copyLastDictatedText()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text("Copy")
                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        }
                        .foregroundStyle(.white.opacity(0.85))
                        .capsuleChip(Color.white.opacity(0.12), h: 7.5, v: 3)
                    }
                    .buttonStyle(.plain)
                    .help("Copy dictated text to clipboard")
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 14 + notchEarRadius)
        .frame(height: notchHeight)
    }

}

struct DictationBottomBar: View {
    let store: VelaStore
    let metaLabel: String
    let notchEarRadius: CGFloat

    @ViewBuilder
    var body: some View {
        HStack(spacing: 8) {
            if store.aiAvailable {
                Button {
                    store.dictationAIPolishEnabled.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(store.dictationAIPolishEnabled ? "AI Polish: On" : "AI Polish: Off")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(store.dictationAIPolishEnabled ? Color.black : Color.white.opacity(0.75))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(
                        store.dictationAIPolishEnabled ? Color(hex: "#34D399") : Color.white.opacity(0.10),
                        in: Capsule()
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Toggle on-device Apple Intelligence polish before inserting")
            } else {
                Text("On-Device Speech")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.5))
            }

            Spacer(minLength: 6)

            Text(metaLabel)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.48))
                .lineLimit(1)
        }
        .padding(.horizontal, 14 + notchEarRadius)
        .frame(height: 36)
        .background(Color.white.opacity(0.035))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.09))
                .frame(height: 0.75)
        }
    }

}
