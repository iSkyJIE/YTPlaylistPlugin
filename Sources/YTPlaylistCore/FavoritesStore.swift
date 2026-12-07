import Foundation

// MARK: - Favorites ("喜欢")
//
// Liked songs and liked collections, persisted as one JSON file in
// the module's data directory — the same pattern as PlaylistStore
// (atomic write, ISO-8601 dates, a corrupt file reads as empty
// rather than crashing the plugin). A liked track keeps its full
// PlaylistTrack (identity + metadata only, never an audio URL —
// audio is resolved fresh at play time, like every other track).
// A liked collection keeps its MusicCollection, so the detail page
// can reopen it without a new search.

/// The liked set: songs and collections, each in liked order
/// (newest first).
public struct Favorites: Codable, Sendable {
    public var tracks: [PlaylistTrack]
    public var collections: [MusicCollection]

    public init(tracks: [PlaylistTrack] = [], collections: [MusicCollection] = []) {
        self.tracks = tracks
        self.collections = collections
    }
}

public actor FavoritesStore {
    public let directory: URL
    private var fileURL: URL { directory.appendingPathComponent("favorites.json") }

    public init(directory: URL) {
        self.directory = directory
    }

    /// The liked set, newest first within each list.
    public func load() -> Favorites {
        guard let data = try? Data(contentsOf: fileURL) else { return Favorites() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let favorites = try? decoder.decode(Favorites.self, from: data) else {
            return Favorites()
        }
        return favorites
    }

    /// Whether a track is liked. Identity is platform + song ID:
    /// two platforms can reuse the same bare ID.
    public func isLiked(track: PlaylistTrack) -> Bool {
        load().tracks.contains { Self.trackKey($0) == Self.trackKey(track) }
    }

    /// Whether a collection is liked.
    public func isLiked(collection: MusicCollection) -> Bool {
        load().collections.contains { $0.id == collection.id }
    }

    /// Like a track (no-op when already liked). Returns the new set.
    @discardableResult
    public func like(track: PlaylistTrack) throws -> Favorites {
        var favorites = load()
        guard !favorites.tracks.contains(where: { Self.trackKey($0) == Self.trackKey(track) }) else {
            return favorites
        }
        favorites.tracks.insert(track, at: 0)
        try save(favorites)
        return favorites
    }

    /// Unlike a track (no-op when not liked). Returns the new set.
    @discardableResult
    public func unlike(track: PlaylistTrack) throws -> Favorites {
        var favorites = load()
        favorites.tracks.removeAll { Self.trackKey($0) == Self.trackKey(track) }
        try save(favorites)
        return favorites
    }

    /// Toggle a track's liked state. Returns the new set plus
    /// whether the track is liked now.
    public func toggle(track: PlaylistTrack) throws -> (Favorites, Bool) {
        if isLiked(track: track) {
            return (try unlike(track: track), false)
        }
        return (try like(track: track), true)
    }

    /// Like a collection (no-op when already liked). Returns the new set.
    @discardableResult
    public func like(collection: MusicCollection) throws -> Favorites {
        var favorites = load()
        guard !favorites.collections.contains(where: { $0.id == collection.id }) else {
            return favorites
        }
        favorites.collections.insert(collection, at: 0)
        try save(favorites)
        return favorites
    }

    /// Unlike a collection (no-op when not liked). Returns the new set.
    @discardableResult
    public func unlike(collection: MusicCollection) throws -> Favorites {
        var favorites = load()
        favorites.collections.removeAll { $0.id == collection.id }
        try save(favorites)
        return favorites
    }

    /// Toggle a collection's liked state. Returns the new set plus
    /// whether the collection is liked now.
    public func toggle(collection: MusicCollection) throws -> (Favorites, Bool) {
        if isLiked(collection: collection) {
            return (try unlike(collection: collection), false)
        }
        return (try like(collection: collection), true)
    }

    /// Platform + song ID: the stable identity of a track across
    /// saves. YouTube tracks have no platform in `source`, so they
    /// fall back to their videoId alone.
    static func trackKey(_ track: PlaylistTrack) -> String {
        "\(track.effectiveSource.rawValue):\(track.videoId)"
    }

    private func save(_ favorites: Favorites) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(favorites)
        try data.write(to: fileURL, options: .atomic)
    }
}
