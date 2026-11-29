import SwiftUI
import VelaCore

struct MeetingsTabView: View {
    let store: VelaStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Top bar: Detected meeting / Recording state + Start / Stop button
            HStack(spacing: 8) {
                if store.isRecordingMeeting {
                    HStack(spacing: 7) {
                        MeetingRecWaveView(audioLevel: store.meetingAudioLevel)
                        Text(store.detectedMeeting?.appName ?? "Recording")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                        if let start = store.meetingStartedAt {
                            TimelineView(.periodic(from: .now, by: 1)) { ctx in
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
                            transcriptRow(speaker: seg.speaker, text: seg.text, isLive: false)
                        }
                        if !store.liveYouTranscript.isEmpty {
                            transcriptRow(speaker: .you, text: store.liveYouTranscript, isLive: true)
                        }
                        if !store.liveMeetingTranscript.isEmpty {
                            transcriptRow(speaker: .meeting, text: store.liveMeetingTranscript, isLive: true)
                        }
                    }
                }
                .frame(maxHeight: 136)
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
                        .lineLimit(3)
                }
                .padding(10)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                VStack(spacing: 5) {
                    Text("Zoom · Google Meet · Teams · FaceTime · Slack")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.68))
                    Text("Click Transcribe to capture You + Meeting audio 100% locally. When stopped, Apple Intelligence generates notes directly inside Apple Notes.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.44))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
            }
        }
        .onAppear {
            store.scanForActiveMeeting()
        }
    }

    private func transcriptRow(speaker: MeetingSpeaker, text: String, isLive: Bool) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(speaker.rawValue)
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .foregroundStyle(speaker == .you ? Color(hex: "#38BDF8") : Color(hex: "#34D399"))
                .frame(width: 48, alignment: .leading)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(isLive ? 0.65 : 0.9))
                .italic(isLive)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
