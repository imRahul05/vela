import Foundation

/// Pure helpers for renaming diarized speakers and for the labels that end up in exported notes.
public enum MeetingSpeakerNaming {
    public static func clean(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Sets (or, for an empty name, clears) the name for every remote line carrying `label`.
    public static func rename(_ segments: [MeetingTranscriptSegment], label: String, to name: String) -> [MeetingTranscriptSegment] {
        let cleaned = clean(name)
        return segments.map { seg in
            guard seg.speaker == .meeting, seg.speakerLabel == label else { return seg }
            var copy = seg
            copy.speakerName = cleaned.isEmpty ? nil : cleaned
            return copy
        }
    }

    /// Applies the end-of-meeting re-clustering (`utteranceID -> label`) and re-attaches user names by label.
    public static func applyRecluster(
        _ segments: [MeetingTranscriptSegment],
        labels: [Int: String],
        names: [String: String]
    ) -> [MeetingTranscriptSegment] {
        segments.map { seg in
            guard seg.speaker == .meeting else { return seg }
            var copy = seg
            if let id = seg.utteranceID, let label = labels[id] { copy.speakerLabel = label }
            if let label = copy.speakerLabel { copy.speakerName = names[label] }
            return copy
        }
    }

    /// Rebuilds the label -> name map from saved lines (checkpoint recovery).
    public static func namesByLabel(_ segments: [MeetingTranscriptSegment]) -> [String: String] {
        var map: [String: String] = [:]
        for seg in segments where seg.speaker == .meeting {
            if let l = seg.speakerLabel, let n = seg.speakerName, !n.isEmpty { map[l] = n }
        }
        return map
    }

    /// Distinct remote cluster labels in order of first appearance.
    public static func remoteLabels(_ segments: [MeetingTranscriptSegment]) -> [String] {
        var seen = Set<String>()
        return segments.compactMap { seg -> String? in
            guard seg.speaker == .meeting, let l = seg.speakerLabel, seen.insert(l).inserted else { return nil }
            return l
        }
    }

    /// If exactly one remote participant is on the invite (the user excluded), that is almost certainly the other voice.
    public static func suggestedRemoteName(participants: [String], userName: String?) -> String? {
        let remote = remoteParticipants(participants, userName: userName)
        return remote.count == 1 ? remote[0] : nil
    }

    public static func remoteParticipants(_ participants: [String], userName: String?) -> [String] {
        let me = clean(userName ?? "").lowercased()
        let first = me.split(separator: " ").first.map(String.init) ?? ""
        return participants.filter { p in
            let n = clean(p).lowercased()
            guard !n.isEmpty else { return false }
            guard !me.isEmpty else { return true }
            return n != me && n != first && !n.contains(me) && !(me.contains(n) && n.count > 2)
        }
    }

    /// Exports label your own lines with your full name; the live UI keeps "You".
    public static func exportSegments(_ segments: [MeetingTranscriptSegment], userFullName: String?) -> [MeetingTranscriptSegment] {
        let name = clean(userFullName ?? "")
        guard !name.isEmpty else { return segments }
        return segments.map { seg in
            guard seg.speaker == .you else { return seg }
            var copy = seg
            copy.speakerName = name
            return copy
        }
    }
}
