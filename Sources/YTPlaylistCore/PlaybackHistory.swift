import Foundation

// MARK: - Playback history + resume points (Yingxia `MusicQueue`
// history / resume, adapted)
//
// What was played, and where it stopped. The player records a
// track when it starts and updates the position when the track
// changes, pauses, or stops; the home view shows the recent list
// ("最近播放") and a track with a saved position resumes from it
// instead of from the start — unless the position is within the
// first 1 s (a fresh start anyway) or the track is finished
// (within 1 s of its end, so it restarts from 0).
//
// Persisted as one JSON file in the module's data directory, the
// same pattern as FavoritesStore (atomic write, ISO-8601 dates, a
// corrupt file reads as empty). Only identity + metadata + a
// position are stored — never an audio URL. The resume rules are
// Yingxia's (`PlaybackHistoryEntry`, `PlaybackHistory.swift:
// 157-168`): a position past 1 s resumes, a finished track
// (within 1 s of its end) restarts from 0, and a track barely
// started has no resume point.

/// One history entry: a song played on its own, an album or
/// playlist played from its page, or a saved list played from its
/// page (Yingxia `MusicHistoryEntry`,
/// `Sources/TVCore/MusicQueue.swift:226-231`: both `track` and
/// `collection` are optional; `id` is the collection's id when
/// there is one, else the track's). (1.0.53) Files saved before
/// 1.0.53 decode unchanged: `collection` is optional, so a saved
/// file without the key reads as nil, and a track-only entry
/// keeps its old shape. (1.0.54, Task H) `savedPlaylistID` is the
/// saved-list half of that rule — a YouTube/Spotify list the user
/// saved and played from its page. Yingxia has no counterpart: its
/// history only knows catalog collections. Only the id is stored,
/// never the tracks: the row resolves the live list from the
/// saved-lists store at render time, so a rename or sync shows
/// fresh, and a deleted list renders no row. Files saved before
/// 1.0.54 decode unchanged (missing key reads as nil).
public struct PlaybackHistoryEntry: Codable, Sendable, Equatable {
    public var track: PlaylistTrack?
    public var collection: MusicCollection?
    public var savedPlaylistID: String?
    public var lastPositionSeconds: Double
    public var playedAt: Date

    /// The dedup key (Yingxia `MusicHistoryEntry.id`,
    /// `MusicQueue.swift:230`): the collection's id, else the
    /// track's key — plus, for a saved list, its id under the
    /// `saved:` prefix (a track key can never carry that prefix).
    public var id: String {
        if let collection { return collection.id }
        if let savedPlaylistID { return "saved:" + savedPlaylistID }
        if let track { return PlaybackHistoryStore.trackKey(track) }
        return ""
    }

    public init(track: PlaylistTrack?, lastPositionSeconds: Double, collection: MusicCollection? = nil, savedPlaylistID: String? = nil, playedAt: Date = Date()) {
        self.track = track
        self.lastPositionSeconds = lastPositionSeconds
        self.collection = collection
        self.savedPlaylistID = savedPlaylistID
        self.playedAt = playedAt
    }
}

/// Where listening stopped, to continue from: the WHOLE queue
/// and the second within its current song — Yingxia
/// `MusicResumePoint` (`Sources/TVCore/MusicQueue.swift:202-211`,
/// ported 1.0.41). `shuffled` records whether the queue is in
/// shuffled order, and `order` the play order to put back
/// (Yingxia keeps the shuffled tracks in `queue` and the
/// unshuffled list in `unshuffled`; this plugin's queue keeps
/// the canonical list in `tracks` and the play order in a
/// separate `order` permutation — `tracks` IS the unshuffled
/// list, `order` the shuffled one). `source` is the queue's
/// name (the playlist/album title) for the continue card's
/// subtitle — Yingxia's `MusicQueue.source` (`MusicQueue.swift:13`).
public struct PlaybackResumePoint: Codable, Sendable, Equatable {
    public var tracks: [PlaylistTrack]
    public var currentIndex: Int
    public var position: Double
    public var savedAt: Date
    public var isShuffling: Bool
    /// Play order as indices into `tracks` (sequential when not
    /// shuffling, the shuffled permutation when shuffling).
    public var order: [Int]
    public var source: String?
    /// The album or playlist the queue plays (Yingxia
    /// `MusicQueue.collection`, `MusicQueue.swift:11`), so a
    /// resumed queue still records the collection — not the song
    /// — in Recently Played. Absent in points saved before 1.0.53;
    /// decodes as nil, so old saves load.
    public var collection: MusicCollection?

    public init(tracks: [PlaylistTrack], currentIndex: Int, position: Double, savedAt: Date = Date(), isShuffling: Bool = false, order: [Int]? = nil, source: String? = nil, collection: MusicCollection? = nil) {
        self.tracks = tracks
        self.currentIndex = tracks.isEmpty ? 0 : min(max(currentIndex, 0), tracks.count - 1)
        self.position = position
        self.savedAt = savedAt
        self.isShuffling = isShuffling
        self.order = order ?? Array(tracks.indices)
        self.source = source
        self.collection = collection
    }

    public var currentTrack: PlaylistTrack? {
        tracks.indices.contains(currentIndex) ? tracks[currentIndex] : nil
    }

    /// Whether this point is a real resume point: Yingxia shows
    /// the Continue card whenever a point exists and no track is
    /// playing (`MusicView.swift:355` — `store.music.track == nil
    /// ? library.resumePoint : nil`), with no position gate — a
    /// point at 0 (the queue ended, then the listener stopped)
    /// restarts the last track from the top, and a point a few
    /// seconds in resumes there. The only thing that hides the
    /// card is an empty queue.
    public var isResumable: Bool {
        currentTrack != nil
    }
}

public struct PlaybackHistory: Codable, Sendable {
    public var entries: [PlaybackHistoryEntry]
    /// Where listening stopped (whole queue). Absent in files
    /// saved before 1.0.41 — decodes as nil, so old saves load.
    public var resumePoint: PlaybackResumePoint?

    public init(entries: [PlaybackHistoryEntry] = [], resumePoint: PlaybackResumePoint? = nil) {
        self.entries = entries
        self.resumePoint = resumePoint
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
    /// is none. Yingxia's rule (`PlaybackHistoryEntry`,
    /// `PlaybackHistory.swift:157-168`): a finished track
    /// (`position >= duration - 1`) resumes from 0, and a track
    /// barely started (`position <= 1`) has no resume point.
    public func resumePosition(for track: PlaylistTrack) -> Double? {
        let key = Self.trackKey(track)
        guard let entry = load().entries.first(where: { $0.track.map(Self.trackKey) == key }) else {
            return nil
        }
        let position = entry.lastPositionSeconds
        guard position > 1 else { return nil }
        if let duration = track.durationSeconds, position >= duration - 1 {
            return nil
        }
        return position
    }

    /// Record (or refresh) a track's position. The entry moves to
    /// the front; the list is capped at `maxEntries`.
    public func record(track: PlaylistTrack, position: Double) throws {
        var history = load()
        let key = Self.trackKey(track)
        history.entries.removeAll { $0.track.map(Self.trackKey) == key }
        history.entries.insert(
            PlaybackHistoryEntry(track: track, lastPositionSeconds: max(0, position)),
            at: 0)
        history.entries = Array(history.entries.prefix(Self.maxEntries))
        try save(history)
    }

    /// Record a song started playing on its own: it moves to the
    /// top, once, keeping the position `record(track:position:)`
    /// last saved for it (0 on first play) — Yingxia
    /// `MusicLibrary.recordPlay(_ track:)`
    /// (`MusicQueue.swift:266-268`). Called when the track starts
    /// playing; the position itself is still only written by
    /// `record(track:position:)` on pause, stop, or track change.
    public func recordPlay(track: PlaylistTrack) throws {
        var history = load()
        let key = Self.trackKey(track)
        let position = history.entries.first(where: { $0.track.map(Self.trackKey) == key })?.lastPositionSeconds ?? 0
        history.entries.removeAll { $0.track.map(Self.trackKey) == key }
        history.entries.insert(
            PlaybackHistoryEntry(track: track, lastPositionSeconds: position),
            at: 0)
        history.entries = Array(history.entries.prefix(Self.maxEntries))
        try save(history)
    }

    /// Record an album or playlist started playing: the album or
    /// playlist moves to the top, once — Yingxia
    /// `MusicLibrary.recordPlay(_ collection:)`
    /// (`MusicQueue.swift:271-273`): \"A song of an album or
    /// playlist started playing: the album or playlist moves to
    /// the top.\" The collection is recorded instead of each song
    /// (`MusicQueue.collection`, `MusicQueue.swift:11`).
    public func record(collection: MusicCollection) throws {
        var history = load()
        history.entries.removeAll { $0.collection?.id == collection.id }
        history.entries.insert(
            PlaybackHistoryEntry(track: nil, lastPositionSeconds: 0, collection: collection),
            at: 0)
        history.entries = Array(history.entries.prefix(Self.maxEntries))
        try save(history)
    }

    /// Record a saved list started playing: the list moves to the
    /// top, once — the saved-list half of 1.0.53's collection rule
    /// (1.0.54, Task H, Jack 2026-12-09 00:54 HST). Only the id is
    /// stored; the row resolves the live list at render time.
    public func record(savedPlaylistID: String) throws {
        var history = load()
        history.entries.removeAll { $0.savedPlaylistID == savedPlaylistID }
        history.entries.insert(
            PlaybackHistoryEntry(track: nil, lastPositionSeconds: 0, savedPlaylistID: savedPlaylistID),
            at: 0)
        history.entries = Array(history.entries.prefix(Self.maxEntries))
        try save(history)
    }

    public func clear() throws {
        try save(PlaybackHistory())
    }

    /// The saved resume point (whole queue), or nil when there
    /// is none.
    public func resumePoint() -> PlaybackResumePoint? {
        load().resumePoint
    }

    /// Save (or clear, with nil) the resume point. A no-op when
    /// it is unchanged — Yingxia's `MusicLibrary.saveResumePoint`
    /// (`MusicQueue.swift:295-298`) skips the write the same way.
    /// The history entries are untouched.
    public func saveResumePoint(_ point: PlaybackResumePoint?) throws {
        var history = load()
        guard history.resumePoint != point else { return }
        history.resumePoint = point
        try save(history)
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
