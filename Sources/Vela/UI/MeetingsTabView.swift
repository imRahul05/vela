import SwiftUI
import VelaCore

struct MeetingsTabView: View {
    let store: VelaStore

    @ViewBuilder
    private var meetingsTopBar: some View {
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
                        .capsuleChip(Color(hex: "#FBBF24").opacity(0.16), h: 8, v: 5)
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
                        .capsuleChip(Color(hex: "#EF4444"), h: 10, v: 5)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                if store.hasUnsavedMeeting {
                    Button {
                        Task { await store.saveMeetingToNotes() }
                    } label: {
                        Text("Save to Apple Notes")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color(hex: "#34D399"))
                            .capsuleChip(Color(hex: "#34D399").opacity(0.16), h: 10, v: 5)
                    }
                    .buttonStyle(.plain)
                }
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
                    .capsuleChip(Color(hex: "#34D399"), h: 10, v: 5)
                }
                .buttonStyle(.plain)
                .disabled(store.isSummarizingMeeting)
            }
        }
    }

    @ViewBuilder
    private var meetingsTemplateRow: some View {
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
                .capsuleFill(Color(hex: "#A78BFA").opacity(0.14), h: 6, v: 2)
            }
        }
    }

    @ViewBuilder
    private var meetingsRecordingBanner: some View {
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

                // Live System Audio (Meeting) meter; the missing-audio case gets its own banner below
                if store.isSystemAudioActive {
                    HStack(spacing: 5) {
                        Text("Meeting")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(Color(hex: "#34D399"))
                        ProgressView(value: store.meetingRemoteAudioLevel)
                            .tint(Color(hex: "#34D399"))
                            .frame(width: 54)
                    }
                }

                Spacer()
            }
        }
    }

    @ViewBuilder
    private var meetingsMetadataLine: some View {
        if store.isRecordingMeeting || !store.meetingParticipants.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                if let title = store.meetingTitle, store.isRecordingMeeting {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                }
                if store.isRecordingMeeting, let line = MeetingMetadataFormatter.participantsLine(store.meetingParticipants) {
                    Text(line)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                }
            }
        }
    }

    /// Visible (not just a status string) when remote voices are not being captured.
    @ViewBuilder
    private var meetingsCaptureBanner: some View {
        if case .remoteVoicesMissing(let needsScreenCapture) = store.meetingCaptureBanner {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(hex: "#FBBF24"))
                Text(MeetingCaptureStatus.bannerText + " —")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                Button {
                    store.fixSystemAudio()
                } label: {
                    Text(needsScreenCapture ? "Grant" : "Fix")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.black)
                        .capsuleFill(Color(hex: "#FBBF24"), h: 8, v: 3)
                }
                .buttonStyle(.plain)
                Button {
                    Task { await store.resetSystemAudioPermission() }
                } label: {
                    Text("Reset & ask again")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .capsuleFill(Color.white.opacity(0.14), h: 8, v: 3)
                }
                .buttonStyle(.plain)
                .help(TCCReset.explanation)
                Button {
                    Task { await store.retrySystemAudio() }
                } label: {
                    Text("Retry")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .capsuleFill(Color.white.opacity(0.1), h: 8, v: 3)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color(hex: "#FBBF24").opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    /// Compact permission checklist shown before the first recording (and whenever something is missing).
    @ViewBuilder
    private var meetingsPermissionChecklist: some View {
        let perms = store.meetingPermissions
        if !store.isRecordingMeeting, perms.needsAttention || perms.state(.calendar) == .notDetermined {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(MeetingPermissionKind.allCases) { kind in
                    permissionRow(kind, state: perms.state(kind))
                }
            }
            .padding(8)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func permissionRow(_ kind: MeetingPermissionKind, state: MeetingPermissionState) -> some View {
        let granted = state.isGranted
        let color = granted ? Color(hex: "#34D399") : (kind.isRequired ? Color(hex: "#F87171") : Color(hex: "#FBBF24"))
        return HStack(spacing: 7) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 10))
                .foregroundStyle(color)
            Text(kind.title + (kind.isRequired ? "" : " (optional)"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
            Text(kind == .systemAudio && !granted && state == .denied
                 ? "Blocked — permission belongs to an older Vela build"
                 : (kind == .systemAudio && !granted && state == .notDetermined ? "Not verified yet" : kind.detail))
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(1)
            Spacer(minLength: 4)
            if !granted {
                if kind == .systemAudio && state == .denied {
                    Button {
                        Task { await store.resetSystemAudioPermission() }
                    } label: {
                        Text("Reset & ask again")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(color)
                            .capsuleFill(color.opacity(0.16), h: 7, v: 2.5)
                    }
                    .buttonStyle(.plain)
                    .help(TCCReset.explanation)
                }
                Button {
                    if kind == .systemAudio && state == .denied {
                        store.meetingPermissions.openSettings(.systemAudio)
                    } else {
                        Task { await store.requestMeetingPermission(kind) }
                    }
                } label: {
                    Text(state == .denied || state == .restricted ? "Open Settings" : "Grant")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(color)
                        .capsuleFill(color.opacity(0.16), h: 7, v: 2.5)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var meetingsUpNextRow: some View {
        if !store.isRecordingMeeting, let event = store.upNextEvent {
            HStack(spacing: 8) {
                Image(systemName: "calendar")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(hex: "#38BDF8"))
                TimelineView(.periodic(from: .now, by: DisplayActivity.shared.isLive ? 30 : 3600)) { ctx in
                    Text(MeetingEventMatcher.upNextLabel(event, now: ctx.date))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    Task { await store.startMeetingRecording(for: event) }
                } label: {
                    Text("Record")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.black)
                        .capsuleFill(Color(hex: "#34D399"), h: 8, v: 3)
                }
                .buttonStyle(.plain)
                .disabled(store.isSummarizingMeeting)
            }
        }
    }

    @ViewBuilder
    private var meetingsContentSection: some View {
        if store.isRecordingMeeting || !store.meetingSegments.isEmpty {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(store.meetingSegments) { seg in
                        transcriptRow(
                            label: seg.displaySpeaker,
                            color: speakerColor(for: seg),
                            text: seg.text,
                            isLive: false,
                            isHighlighted: seg.isHighlighted,
                            renameLabel: seg.speaker == .meeting ? seg.speakerLabel : nil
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
                    .capsuleFill(Color(hex: "#FBBF24"), h: 8, v: 3.5)

                    Button("Copy MD") {
                        store.copyLastMeetingMarkdown()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
                    .capsuleFill(Color.white.opacity(0.1), h: 8, v: 3.5)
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
                            .capsuleChip(Color(hex: "#38BDF8").opacity(0.14), h: 8, v: 3.5)
                    }
                    .buttonStyle(.plain)

                    if store.isHandoffPluginInstalled, let firstTarget = store.availableHandoffTargets.first {
                        Button {
                            store.handOffLastMeetingToAgent(target: firstTarget)
                        } label: {
                            Label("Send to \(firstTarget.displayName) ↗", systemImage: "arrow.triangle.swap")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Color(hex: "#34D399"))
                                .capsuleChip(Color(hex: "#34D399").opacity(0.14), h: 8, v: 3.5)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Top bar: Detected meeting / Recording state + Mark & Stop/Transcribe buttons
            meetingsTopBar

            // Smart Note Template Selector (General · Standup · 1:1 · Interview) + Diarization badge
            meetingsTemplateRow

            meetingsMetadataLine

            meetingsRecordingBanner

            meetingsCaptureBanner

            meetingsPermissionChecklist

            meetingsUpNextRow

            if let status = store.meetingStatusMessage {
                Text(status)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(2)
            }

            // Live Transcript Feed OR Saved Note Summary OR Empty State
            meetingsContentSection
        }
        .onAppear {
            store.scanForActiveMeeting()
            store.meetingsTabDidAppear()
        }
        .onDisappear {
            store.meetingsTabDidDisappear()
        }
    }

    private func speakerColor(for seg: MeetingTranscriptSegment) -> Color {
        if seg.speaker == .you { return Color(hex: "#38BDF8") }
        switch seg.speakerLabel ?? seg.displaySpeaker {
        case "Speaker 2": return Color(hex: "#A78BFA")
        case "Speaker 3": return Color(hex: "#FBBF24")
        case "Speaker 4": return Color(hex: "#F472B6")
        default: return Color(hex: "#34D399")
        }
    }

    private func transcriptRow(label: String, color: Color, text: String, isLive: Bool, isHighlighted: Bool, renameLabel: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 6) {
            if let renameLabel {
                SpeakerNameButton(store: store, clusterLabel: renameLabel, displayName: label, color: color)
            } else {
                Text(label)
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundStyle(color)
                    .frame(width: 54, alignment: .leading)
                    .lineLimit(1)
            }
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

/// Click a remote speaker label to name that speaker everywhere: type a name or pick a calendar participant.
private struct SpeakerNameButton: View {
    let store: VelaStore
    let clusterLabel: String
    let displayName: String
    let color: Color

    @State private var isOpen = false
    @State private var draft = ""

    var body: some View {
        Button {
            draft = store.meetingSpeakerNames[clusterLabel] ?? ""
            isOpen = true
        } label: {
            Text(displayName)
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .foregroundStyle(color)
                .underline(isOpen, color: color)
                .frame(width: 54, alignment: .leading)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .help("Rename \(clusterLabel)")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Name \(clusterLabel)")
                    .font(.system(size: 11, weight: .semibold))
                TextField("Name", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .onSubmit { apply(draft) }
                let people = store.remoteParticipantNames
                if !people.isEmpty {
                    Text("From the calendar event")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                    ForEach(people, id: \.self) { person in
                        Button(person) { apply(person) }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                    }
                }
                HStack {
                    Button("Reset") { apply("") }
                    Spacer()
                    Button("Save") { apply(draft) }
                        .keyboardShortcut(.defaultAction)
                }
                .font(.system(size: 11))
            }
            .padding(12)
        }
    }

    private func apply(_ name: String) {
        store.renameSpeaker(label: clusterLabel, to: name)
        isOpen = false
    }
}
