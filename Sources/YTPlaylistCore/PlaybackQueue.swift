import Foundation

// MARK: - Playback queue (pure logic, no AVPlayer)
//
// Decides WHICH track plays next. The actual audio lives in the plugin
// layer (`PlayerViewModel`, AVPlayer); this type is deliberately free of
// any player or network dependency so it can be unit-tested on Linux.
//
// Behaviour:
//   * Sequential by default, in playlist order.
//   * Shuffle reorders the play order once (Fisher-Yates); the current
//     track stays current. Turning shuffle off restores playlist order
//     with the current track kept.
//   * Repeat `.all` loops to the first track; `.one` repeats the current
//     track; `.off` stops at the end (the player then reports "ended").

public enum RepeatMode: String, Codable, Sendable, CaseIterable {
    case off
    case all
    case one
}

public struct PlaybackQueue: Sendable {
    public private(set) var tracks: [PlaylistTrack]
    public private(set) var currentIndex: Int
    public private(set) var isShuffling: Bool
    public private(set) var repeatMode: RepeatMode
    /// The album or playlist it plays, which the history records
    /// instead of each song — Yingxia `MusicQueue.collection`
    /// (`Sources/TVCore/MusicQueue.swift:11`). Nil for a single
    /// song, or a queue built from loose tracks.
    public private(set) var collection: MusicCollection?

    /// The saved list it plays (a YouTube/Spotify list from the
    /// user's own saved lists), which the history records instead
    /// of each song — the saved-list half of the `collection`
    /// rule (1.0.54, Task H; Yingxia has no counterpart, its
    /// history only knows catalog collections). Nil for a single
    /// song, a catalog collection, or a queue built from loose
    /// tracks. Survives `next()` / `previous()` / `jump(to:)` /
    /// `replaceTracks(_:)` like `collection`: those mutate the
    /// index or the tracks in place, never rebuild the queue.
    public private(set) var savedPlaylist: SavedPlaylist?

    /// Play order as indices into `tracks`. Sequentially 0..<n, or a
    /// shuffled permutation when shuffling.
    public private(set) var order: [Int]

    public init(tracks: [PlaylistTrack], startIndex: Int = 0, collection: MusicCollection? = nil, savedPlaylist: SavedPlaylist? = nil) {
        self.tracks = tracks
        self.currentIndex = tracks.isEmpty ? 0 : min(max(startIndex, 0), tracks.count - 1)
        self.isShuffling = false
        self.repeatMode = .off
        self.order = Array(tracks.indices)
        self.collection = collection
        self.savedPlaylist = savedPlaylist
    }

    /// Restore a saved queue, e.g. from a resume point (1.0.41):
    /// the canonical track list, the current index, and the
    /// saved play order — the shuffled permutation when
    /// shuffling, sequential otherwise. Repeat is not part of
    /// Yingxia's resume point, so it restarts at `.off`. An
    /// `order` that is not a permutation of the track indices
    /// falls back to sequential order rather than trusting it.
    public init(tracks: [PlaylistTrack], startIndex: Int, isShuffling: Bool, order: [Int], collection: MusicCollection? = nil, savedPlaylist: SavedPlaylist? = nil) {
        self.tracks = tracks
        self.currentIndex = tracks.isEmpty ? 0 : min(max(startIndex, 0), tracks.count - 1)
        self.isShuffling = isShuffling
        self.repeatMode = .off
        if order.count == tracks.count, Set(order) == Set(tracks.indices) {
            self.order = order
        } else {
            self.order = Array(tracks.indices)
        }
        self.collection = collection
        self.savedPlaylist = savedPlaylist
    }

    /// Position of the current track inside `order`.
    private var orderPosition: Int {
        order.firstIndex(of: currentIndex) ?? 0
    }

    /// 1-based position of the current track in play order, and the
    /// queue length — the "3/12" line in Now Playing.
    public var queuePosition: (index: Int, total: Int) {
        (orderPosition + 1, order.count)
    }

    public var currentTrack: PlaylistTrack? {
        guard tracks.indices.contains(currentIndex) else { return nil }
        return tracks[currentIndex]
    }

    /// Whether a next track exists to move to: a later track in
    /// play order, or — with Repeat All and more than one track —
    /// the first again. Repeat One does NOT hold Next back (Yingxia
    /// `MusicQueue.nextIndex`, `MusicQueue.swift:178-182`: "Repeat
    /// One doesn't hold Next back, as in Music: Next moves on, and
    /// the song it moves to is the one that repeats") — at the
    /// last track with Repeat One there is nowhere to move to.
    public var hasNext: Bool {
        orderPosition + 1 < order.count || (repeatMode == .all && tracks.count > 1)
    }

    /// Whether a previous track exists: an earlier track in play
    /// order, or — with Repeat All and more than one track — the
    /// last again (Yingxia `MusicQueue.previousIndex`, :186-189).
    public var hasPrevious: Bool {
        orderPosition > 0 || (repeatMode == .all && tracks.count > 1)
    }

    /// Advance. Returns the new current track, or `nil` at the end when
    /// repeat is off (playback stops). With Repeat One, Next still
    /// moves on to the next song — only the song's END replays it
    /// (Yingxia `MusicQueue.nextIndex`: Repeat One doesn't hold
    /// Next back; at the last track there is no next, so it
    /// returns nil there too).
    @discardableResult
    public mutating func next() -> PlaylistTrack? {
        guard !tracks.isEmpty else { return nil }
        let nextPosition = orderPosition + 1
        if nextPosition < order.count {
            currentIndex = order[nextPosition]
            return currentTrack
        }
        if repeatMode == .all && tracks.count > 1 {
            currentIndex = order[0]
            return currentTrack
        }
        return nil
    }

    /// Go back. Returns the new current track, or `nil` at the start
    /// when repeat is off. With Repeat All and more than one track
    /// it wraps to the last (Yingxia `MusicQueue.previousIndex`,
    /// `MusicQueue.swift:186-189` — the wrap needs more than one
    /// track; a single track has nowhere to go back to).
    @discardableResult
    public mutating func previous() -> PlaylistTrack? {
        guard !tracks.isEmpty else { return nil }
        let previousPosition = orderPosition - 1
        if previousPosition >= 0 {
            currentIndex = order[previousPosition]
            return currentTrack
        }
        if repeatMode == .all && tracks.count > 1 {
            currentIndex = order[order.count - 1]
            return currentTrack
        }
        return nil
    }

    /// Jump to a track by playlist index.
    @discardableResult
    public mutating func jump(to index: Int) -> PlaylistTrack? {
        guard tracks.indices.contains(index) else { return nil }
        currentIndex = index
        return currentTrack
    }

    /// Replace the track list with a freshly synced one, keeping the
    /// current track (matched by videoId) and the shuffle/repeat
    /// settings.
    /// - Returns: `true` when the current track is still in the new
    ///   list. `false` when it was removed upstream — the caller
    ///   keeps playing it detached and resumes from the new list
    ///   (index 0) when it ends. An empty new list leaves the queue
    ///   untouched and returns `false`.
    @discardableResult
    public mutating func replaceTracks(_ newTracks: [PlaylistTrack]) -> Bool {
        guard !newTracks.isEmpty else { return false }
        guard let current = currentTrack else {
            tracks = newTracks
            currentIndex = 0
            order = Array(newTracks.indices)
            return false
        }
        tracks = newTracks
        if let idx = newTracks.firstIndex(where: { $0.videoId == current.videoId }) {
            currentIndex = idx
            rebuildOrderKeepingCurrent()
            return true
        }
        currentIndex = 0
        order = Array(newTracks.indices)
        return false
    }

    /// Rebuild `order` around the current track after the list
    /// changed (shuffled: current first, rest re-shuffled).
    private mutating func rebuildOrderKeepingCurrent() {
        if isShuffling {
            var rest = Array(tracks.indices).filter { $0 != currentIndex }
            rest.shuffle()
            order = [currentIndex] + rest
        } else {
            order = Array(tracks.indices)
        }
    }

    /// Toggle shuffle. The current track keeps playing; only the order
    /// of what follows changes.
    public mutating func toggleShuffle() {
        isShuffling.toggle()
        if isShuffling {
            var rest = order.filter { $0 != currentIndex }
            rest.shuffle()
            order = [currentIndex] + rest
        } else {
            order = Array(tracks.indices)
        }
    }

    /// Set shuffle directly (1.0.42, for the lock-screen
    /// `changeShuffleMode` remote command): a no-op when already
    /// in that state, otherwise the same current-first toggle as
    /// `toggleShuffle()`.
    public mutating func setShuffling(_ enabled: Bool) {
        guard enabled != isShuffling else { return }
        toggleShuffle()
    }

    /// Cycle repeat off -> all -> one -> off.
    public mutating func cycleRepeatMode() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }
}

/// The end-of-track stall watch (1.0.104, wave 2): when the
/// player is still waiting within 3 seconds of the end, it
/// gets 3 more seconds before the song is declared ended.
/// Yingxia `MusicQueue` (`MusicQueue.swift:129-133`).
public enum MusicEndStall {
    /// How long the player may wait at the end before the
    /// song is declared ended.
    public static let endStallWait: TimeInterval = 3
    /// How close to the end the wait applies.
    public static let endStallMargin: TimeInterval = 3
    /// How far ahead of the end the clock reports the track
    /// as ended (the tick's early-end lead).
    public static let clockLead: TimeInterval = 3

    /// Whether playback is within the margin of the end.
    /// (`MusicQueue.isAtEnd`: the duration must clear the
    /// margin, so a song shorter than it never counts as
    /// at its end.)
    public static func isAtEnd(position: Double, duration: Double?) -> Bool {
        guard let duration, duration > endStallMargin, position.isFinite else { return false }
        return position >= duration - endStallMargin
    }

    /// Whether playback has run past the end: after a seek, a
    /// FLAC stream opened without exact timing runs its clock
    /// up to 3 s ahead of the sound, past the song's length,
    /// and never posts its end. A clock that far past the
    /// length means the sound is over.
    public static func isPastEnd(position: Double, duration: Double?) -> Bool {
        guard let duration, duration > 0, position.isFinite else { return false }
        return position >= duration + clockLead
    }
}
