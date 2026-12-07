import Foundation

// MARK: - Playback history + resume points (Yingxia `MusicQueue`
// history / resume, adapted)
//
// What was played, and where it stopped. The player records a
// track when it starts and updates the position when the track
// changes, pauses, or stops; the home view shows the recent list
// ("最近播放") and a track with a saved position resumes from it
// instead of from the start — unless the position is within the
// first 10 s (a fresh start anyway) or the last 10 s (the track
// was effectively finished).
//
// Persisted as one JSON file in the module's data directory, the
// same pattern as FavoritesStore (atomic write, ISO-8601 dates, a
// corrupt file reads as empty). Only identity + metadata + a
// position are stored — never an audio URL.

/// One history entry: the track, where it stopped, when it was
/// last played.
public struct PlaybackHistoryEntry: Codable, Sendable, Equatable {
    public var track: PlaylistTrack
    public var lastPositionSeconds: Double
    public var playedAt: Date

    public init(track: PlaylistTrack, lastPositionSeconds: Double, playedAt: Date = Date()) {
        self.track = track
        self.lastPositionSeconds = lastPositionSeconds
        self.playedAt = playedAt
    }
}

public struct PlaybackHistory: Codable, Sendable {
    public var entries: [PlaybackHistoryEntry]

    public init(entries: [PlaybackHistoryEntry] = []) {
        self.entries = entries
    }
}

public actor PlaybackHistoryStore {
    public let directory: URL
    private var fileURL: URL { directory.appendingPathComponent("playback-history.json") }
    /// How many entries the history keeps (newest first).
    public static let maxEntries = 50

    public init(directory: URL) {
        self.directory = directory
    }

    /// All entries, newest first.
    public func load() -> PlaybackHistory {
        guard let data = try? Data(contentsOf: fileURL) else { return PlaybackHistory() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let history = try? decoder.decode(PlaybackHistory.self, from: data) else {
            return PlaybackHistory()
        }
        return history
    }

    /// The recent entries, newest first, at most `limit`.
    public func recent(limit: Int = 10) -> [PlaybackHistoryEntry] {
        Array(load().entries.prefix(limit))
    }

    /// The saved resume position for a track, or nil when there
    /// is none (or it is not a resumable one: within the first
    /// 10 s, or within the last 10 s of the track).
    public func resumePosition(for track: PlaylistTrack) -> Double? {
        let key = Self.trackKey(track)
        guard let entry = load().entries.first(where: { Self.trackKey($0.track) == key }) else {
            return nil
        }
        let position = entry.lastPositionSeconds
        guard position > 10 else { return nil }
        if let duration = track.durationSeconds, position > duration - 10 {
            return nil
        }
        return position
    }

    /// Record (or refresh) a track's position. The entry moves to
    /// the front; the list is capped at `maxEntries`.
    public func record(track: PlaylistTrack, position: Double) throws {
        var history = load()
        let key = Self.trackKey(track)
        history.entries.removeAll { Self.trackKey($0.track) == key }
        history.entries.insert(
            PlaybackHistoryEntry(track: track, lastPositionSeconds: max(0, position)),
            at: 0)
        history.entries = Array(history.entries.prefix(Self.maxEntries))
        try save(history)
    }

    public func clear() throws {
        try save(PlaybackHistory())
    }

    /// Track identity, same key as FavoritesStore.trackKey.
    public static func trackKey(_ track: PlaylistTrack) -> String {
        "\(track.effectiveSource.rawValue):\(track.videoId)"
    }

    private func save(_ history: PlaybackHistory) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(history)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }
}
