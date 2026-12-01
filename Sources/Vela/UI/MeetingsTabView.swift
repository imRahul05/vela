import SwiftUI
import VelaCore

struct MeetingsTabView: View {
    let store: VelaStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Top bar: Detected meeting / Recording state + Mark & Stop/Transcribe buttons
            HStack(spacing: 8) {
                if store.isRecordingMeeting {
                    HStack(spacing: 7) {
                        MeetingRecWaveView(audioLevel: max(store.meetingAudioLevel, store.meetingRemoteAudioLevel))
                        Text(store.detectedMeeting?.appName ?? "Recording")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                        if let start = store.meetingStartedAt {
                            TimelineView(.periodic(from: .now, by: DisplayActivity.shared.isLive ? 1 : 3600)) { ctx in
                                let sec = max(0, Int(ctx.date.timeIntervalSince(start)))
                                Text(String(format: "%02d:%02d", sec / 60, sec % 60))
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(Color(hex: "#FCA5A5"))
                            }
                        }
                    }
                } else if let detected = store.detectedMeeting {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color(hex: "#34D399"))
                            .frame(width: 7, height: 7)
                        Text("\(detected.appName) active")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("· \(detected.sourceDetail)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(hex: "#38BDF8"))
                        Text("On-Device Meeting Transcriber")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }

                Spacer()

                if store.isRecordingMeeting {
                    HStack(spacing: 6) {
                        Button {
                            store.highlightCurrentMeetingMoment()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 8.5))
                                Text("Mark")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(Color(hex: "#FBBF24"))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(hex: "#FBBF24").opacity(0.16), in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Bookmark this moment for Key Decisions & Action Items")

                        Button {
                            Task { await store.stopMeetingAndSaveToNotes() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 8.5))
                                Text("Stop & Save")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(hex: "#EF4444"), in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    Button {
                        Task { await store.startMeetingRecording() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "record.circle")
                                .font(.system(size: 10))
                            Text(store.isSummarizingMeeting ? "Saving…" : "Transcribe")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(hex: "#34D399"), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isSummarizingMeeting)
                }
            }

            // Smart Note Template Selector (General · Standup · 1:1 · Interview) + Diarization badge
            HStack(spacing: 5) {
                ForEach(MeetingNoteTemplate.allCases) { tpl in
                    let isSelected = store.selectedMeetingTemplate == tpl
                    Button {
                        store.selectedMeetingTemplate = tpl
                    } label: {
                        Text(tpl.rawValue)
                            .font(.system(size: 9.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : .white.opacity(0.55))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                (isSelected ? Color.white.opacity(0.16) : Color.white.opacity(0.05)),
                                in: Capsule()
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if store.isDiarizationPluginInstalled {
                    HStack(spacing: 3) {
                        Image(systemName: "person.2.wave.2")
                            .font(.system(size: 8.5))
                        Text(SpeakerDiarizationService.hasLocalNeuralModel ? "Neural" : "Multi-Speaker")
                            .font(.system(size: 9, weight: .medium))
                    }
                    .foregroundStyle(Color(hex: "#A78BFA"))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(hex: "#A78BFA").opacity(0.14), in: Capsule())
                }
            }

            if store.isRecordingMeeting {
                HStack(spacing: 10) {
                    // Live Mic (You) meter
                    HStack(spacing: 5) {
                        Text("You")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(Color(hex: "#38BDF8"))
                        ProgressView(value: store.meetingAudioLevel)
                            .tint(Color(hex: "#38BDF8"))
                            .frame(width: 54)
                    }

                    // Live System Audio (Meeting) meter OR 1-click permission button
                    if store.isSystemAudioActive {
                        HStack(spacing: 5) {
                            Text("Meeting")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(Color(hex: "#34D399"))
                            ProgressView(value: store.meetingRemoteAudioLevel)
                                .tint(Color(hex: "#34D399"))
                                .frame(width: 54)
                        }
                    } else {
                        Button {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                NSWorkspace.shared.open(url)
                            }
                        } label: {
                            Text("Enable System Audio →")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Color(hex: "#FBBF24"))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color(hex: "#FBBF24").opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()
                }
            }

            if let status = store.meetingStatusMessage {
                Text(status)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(2)
            }

            // Live Transcript Feed OR Saved Note Summary OR Empty State
            if store.isRecordingMeeting || !store.meetingSegments.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(store.meetingSegments) { seg in
                            transcriptRow(
                                label: seg.displaySpeaker,
                                color: speakerColor(for: seg),
                                text: seg.text,
                                isLive: false,
                                isHighlighted: seg.isHighlighted
                            )
                        }
                        if !store.liveYouTranscript.isEmpty {
                            transcriptRow(label: "You", color: Color(hex: "#38BDF8"), text: store.liveYouTranscript, isLive: true, isHighlighted: false)
                        }
                        if !store.liveMeetingTranscript.isEmpty {
                            transcriptRow(label: "Meeting", color: Color(hex: "#34D399"), text: store.liveMeetingTranscript, isLive: true, isHighlighted: false)
                        }
                    }
                }
                .frame(maxHeight: 126)
            } else if let saved = store.lastSavedMeetingNote {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(saved.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer()
                        Button("Open Notes") {
                            store.openAppleNotesApp()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color(hex: "#FBBF24"), in: Capsule())

                        Button("Copy MD") {
                            store.copyLastMeetingMarkdown()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.white.opacity(0.1), in: Capsule())
                    }

                    Text(saved.summary)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Button {
                            Task { await store.exportLastMeetingActionItemsToReminders() }
                        } label: {
                            Label("Add to Reminders", systemImage: "checklist")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Color(hex: "#38BDF8"))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(Color(hex: "#38BDF8").opacity(0.14), in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        if store.isHandoffPluginInstalled, let firstTarget = store.availableHandoffTargets.first {
                            Button {
                                store.handOffLastMeetingToAgent(target: firstTarget)
                            } label: {
                                Label("Send to \(firstTarget.displayName) ↗", systemImage: "arrow.triangle.swap")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Color(hex: "#34D399"))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(Color(hex: "#34D399").opacity(0.14), in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(10)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                VStack(spacing: 5) {
                    Text("Zoom · Google Meet · Teams · FaceTime · Slack")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.68))
                    Text("Click Transcribe to capture You (AEC Mic) + Meeting audio 100% locally. Star important moments and save structured notes straight to Apple Notes.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.44))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
        }
        .onAppear {
            store.scanForActiveMeeting()
        }
    }

    private func speakerColor(for seg: MeetingTranscriptSegment) -> Color {
        if seg.speaker == .you { return Color(hex: "#38BDF8") }
        switch seg.displaySpeaker {
        case "Speaker 2": return Color(hex: "#A78BFA")
        case "Speaker 3": return Color(hex: "#FBBF24")
        case "Speaker 4": return Color(hex: "#F472B6")
        default: return Color(hex: "#34D399")
        }
    }

    private func transcriptRow(label: String, color: Color, text: String, isLive: Bool, isHighlighted: Bool) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label)
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .foregroundStyle(color)
                .frame(width: 54, alignment: .leading)
                .lineLimit(1)
            Text(isHighlighted ? "★ \(text)" : text)
                .font(.system(size: 11))
                .foregroundStyle(isHighlighted ? Color(hex: "#FDE68A") : .white.opacity(isLive ? 0.65 : 0.9))
                .italic(isLive)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            (isHighlighted ? Color(hex: "#FBBF24").opacity(0.12) : Color.white.opacity(0.045)),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }
}
