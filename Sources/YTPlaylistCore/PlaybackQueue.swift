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
    public let tracks: [PlaylistTrack]
    public private(set) var currentIndex: Int
    public private(set) var isShuffling: Bool
    public private(set) var repeatMode: RepeatMode

    /// Play order as indices into `tracks`. Sequentially 0..<n, or a
    /// shuffled permutation when shuffling.
    public private(set) var order: [Int]

    public init(tracks: [PlaylistTrack], startIndex: Int = 0) {
        self.tracks = tracks
        self.currentIndex = tracks.isEmpty ? 0 : min(max(startIndex, 0), tracks.count - 1)
        self.isShuffling = false
        self.repeatMode = .off
        self.order = Array(tracks.indices)
    }

    /// Position of the current track inside `order`.
    private var orderPosition: Int {
        order.firstIndex(of: currentIndex) ?? 0
    }

    public var currentTrack: PlaylistTrack? {
        guard tracks.indices.contains(currentIndex) else { return nil }
        return tracks[currentIndex]
    }

    public var hasNext: Bool {
        repeatMode != .off || orderPosition + 1 < order.count
    }

    public var hasPrevious: Bool {
        repeatMode != .off || orderPosition > 0
    }

    /// Advance. Returns the new current track, or `nil` at the end when
    /// repeat is off (playback stops).
    @discardableResult
    public mutating func next() -> PlaylistTrack? {
        guard !tracks.isEmpty else { return nil }
        if repeatMode == .one { return currentTrack }
        let nextPosition = orderPosition + 1
        if nextPosition < order.count {
            currentIndex = order[nextPosition]
            return currentTrack
        }
        if repeatMode == .all {
            currentIndex = order[0]
            return currentTrack
        }
        return nil
    }

    /// Go back. Returns the new current track, or `nil` at the start
    /// when repeat is off.
    @discardableResult
    public mutating func previous() -> PlaylistTrack? {
        guard !tracks.isEmpty else { return nil }
        let previousPosition = orderPosition - 1
        if previousPosition >= 0 {
            currentIndex = order[previousPosition]
            return currentTrack
        }
        if repeatMode == .all {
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

    /// Cycle repeat off -> all -> one -> off.
    public mutating func cycleRepeatMode() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }
}
