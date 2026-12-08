import Foundation

// MARK: - Playlist store
//
// Persists saved playlists as one JSON file in the module's data
// directory (on device: the directory the host hands the module via
// `GnoixModuleContext.storage.dataDirectory`).
//
// What is stored: playlist id, title, the pasted source text, declared
// count, completeness flag and the track list (videoId + title + artist
// + duration + cover URL). What is NEVER stored: audio URLs — the
// `PlaylistTrack` model has no such field at all, so no code path can
// write one to disk by accident. Audio is resolved fresh at play time.

public actor PlaylistStore {
    public let directory: URL
    private var fileURL: URL { directory.appendingPathComponent("playlists.json") }

    public init(directory: URL) {
        self.directory = directory
    }

    /// All saved playlists, newest first.
    public func loadAll() -> [SavedPlaylist] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        // Must match the encoder in save() (ISO-8601); the default
        // strategy expects a numeric timestamp and would fail every
        // decode, silently returning an empty list.
        decoder.dateDecodingStrategy = .iso8601
        guard let playlists = try? decoder.decode([SavedPlaylist].self, from: data) else {
            return []
        }
        return playlists.sorted { $0.savedDate > $1.savedDate }
    }

    /// Add a playlist (replaces any saved list with the same id) and
    /// persist. Returns the new list.
    @discardableResult
    public func add(_ playlist: SavedPlaylist) throws -> [SavedPlaylist] {
        var all = loadAll()
        all.removeAll { $0.playlistId == playlist.playlistId }
        all.insert(playlist, at: 0)
        try save(all)
        return all
    }

    /// Remove a playlist by id. Returns the new list.
    @discardableResult
    public func remove(playlistId: String) throws -> [SavedPlaylist] {
        var all = loadAll()
        all.removeAll { $0.playlistId == playlistId }
        try save(all)
        return all
    }

    /// Rename a saved playlist (the shelf / list context menu).
    /// Only the user-chosen name changes: the upstream title,
    /// tracks and sync state are untouched, and a later refresh
    /// keeps the rename (see `SavedPlaylist.customTitle`).
    /// Renaming an unknown id is a no-op returning the list.
    @discardableResult
    public func rename(playlistId: String, newTitle: String) throws -> [SavedPlaylist] {
        var all = loadAll()
        guard let index = all.firstIndex(where: { $0.playlistId == playlistId }) else { return all }
        all[index] = all[index].renamed(to: newTitle)
        try save(all)
        return all
    }

    /// Re-fetch bookkeeping: replace the track list of a saved playlist
    /// (keeps its original save date ordering by re-inserting at top).
    @discardableResult
    public func update(_ playlist: SavedPlaylist) throws -> [SavedPlaylist] {
        try add(playlist)
    }

    private func save(_ playlists: [SavedPlaylist]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(playlists)
        try data.write(to: fileURL, options: .atomic)
    }
}
