import Foundation

/// Pure presentation rules for the Now Playing notch wings and card (kept out of the views so they are testable).
public enum NowPlayingPresentation {
    /// A paused track stops occupying the notch after this long.
    public static let pausedHideDelay: TimeInterval = 30

    /// Music is the lowest-priority collapsed content: it is shown only when nothing else wants the wings.
    public static func isAvailable(installed: Bool, hasInfo: Bool, higherPriorityActive: Bool) -> Bool {
        installed && hasInfo && !higherPriorityActive
    }

    public static func showsWings(available: Bool, pausedLongerThanGrace: Bool) -> Bool {
        available && !pausedLongerThanGrace
    }

    /// Playback progress in 0...1; nil when the duration is unknown (live streams) so the scrubber is hidden.
    public static func progress(elapsed: TimeInterval, duration: TimeInterval) -> Double? {
        guard duration > 0 else { return nil }
        return min(max(elapsed / duration, 0), 1)
    }

    /// Maps a 0...1 scrubber fraction to a seek time.
    public static func seekTime(fraction: Double, duration: TimeInterval) -> TimeInterval {
        min(max(fraction, 0), 1) * max(duration, 0)
    }

    /// `m:ss` (or `h:mm:ss`) clock text.
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? Int(min(max(0, seconds), 359_999)) : 0 // a player can report any number
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// Players ordered for display: playing first, then the system "current" one, then by name (case-insensitive),
    /// with bundle id as the final tie-break so the order is stable.
    public static func ordered(_ players: [NowPlayingPlayer]) -> [NowPlayingPlayer] {
        players.sorted { a, b in
            if a.isPlaying != b.isPlaying { return a.isPlaying }
            if a.isCurrent != b.isCurrent { return a.isCurrent }
            let cmp = a.name.localizedCaseInsensitiveCompare(b.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return a.bundleID < b.bundleID
        }
    }

    /// The player the UI should show: the user's pick while it still exists, otherwise the system's active
    /// (current) player, otherwise the first ordered one.
    public static func selectedPlayer(in players: [NowPlayingPlayer], preferredBundleID: String?) -> NowPlayingPlayer? {
        let list = ordered(players)
        if let preferredBundleID, let match = list.first(where: { $0.bundleID == preferredBundleID }) { return match }
        return list.first(where: \.isCurrent) ?? list.first
    }

    /// A user pick that no longer matches any player is dropped so the card falls back to the active player.
    public static func reconciledSelection(_ preferredBundleID: String?, in players: [NowPlayingPlayer]) -> String? {
        guard let preferredBundleID, players.contains(where: { $0.bundleID == preferredBundleID }) else { return nil }
        return preferredBundleID
    }

    /// The switcher row only appears when there is something to switch between.
    public static func showsSwitcher(playerCount: Int) -> Bool { playerCount >= 2 }

    /// Extra card height taken by the switcher row.
    public static let switcherRowHeight: Double = 30
}
