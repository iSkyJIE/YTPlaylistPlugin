import Foundation

// MARK: - Favorites ("喜欢")
//
// Liked songs, liked collections and liked artists, persisted as
// one JSON file in
// the module's data directory — the same pattern as PlaylistStore
// (atomic write, ISO-8601 dates, a corrupt file reads as empty
// rather than crashing the plugin). A liked track keeps its full
// PlaylistTrack (identity + metadata only, never an audio URL —
// audio is resolved fresh at play time, like every other track).
// A liked collection keeps its MusicCollection, so the detail page
// can reopen it without a new search.

/// The liked set: songs, collections and artists, each in liked
/// order (newest first). Artists (1.0.107, Yingxia #5389) ride in
/// the same file; a favorites file written before them has no
/// `artists` key and must still read — hence the hand-written
/// decoder below (the synthesized one would throw on the missing
/// key and the whole liked set would read as empty).
public struct Favorites: Codable, Sendable {
    public var tracks: [PlaylistTrack]
    public var collections: [MusicCollection]
    public var artists: [MusicLikedArtist]

    public init(tracks: [PlaylistTrack] = [], collections: [MusicCollection] = [], artists: [MusicLikedArtist] = []) {
        self.tracks = tracks
        self.collections = collections
        self.artists = artists
    }

    private enum CodingKeys: String, CodingKey {
        case tracks, collections, artists
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tracks = try container.decode([PlaylistTrack].self, forKey: .tracks)
        collections = try container.decode([MusicCollection].self, forKey: .collections)
        artists = try container.decodeIfPresent([MusicLikedArtist].self, forKey: .artists) ?? []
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

    // MARK: Liked artists (1.0.107, Yingxia #5389)
    //
    // Yingxia `Favorites.contains(artist:)` / `toggle(artist:)` /
    // `setArtwork(_:forArtist:)` (`Sources/TVCore/Favorites.swift:476-496`,
    // HEAD 1e1ac37), in this store's file-backed shape: each call
    // loads, changes and saves, and returns the new set like the
    // song/collection toggles above. Yingxia's `onArtistsChange`
    // iCloud hook has no counterpart here (no sync in the plugin).

    /// Whether an artist is liked, however the name is spelled.
    public func isLiked(artist name: String) -> Bool {
        let id = MusicLikedArtist.key(name)
        return load().artists.contains { $0.id == id }
    }

    /// Like an artist, to the top, or unlike them. Returns the new
    /// set plus whether the artist is liked now.
    public func toggle(artist: MusicLikedArtist) throws -> (Favorites, Bool) {
        var favorites = load()
        let liked: Bool
        if let index = favorites.artists.firstIndex(where: { $0.id == artist.id }) {
            favorites.artists.remove(at: index)
            liked = false
        } else {
            favorites.artists.insert(artist, at: 0)
            liked = true
        }
        try save(favorites)
        return (favorites, liked)
    }

    /// A liked artist's picture, once their page has found one.
    /// Returns the new set; unchanged (and unsaved) when the artist
    /// is not liked or already carries that picture.
    @discardableResult
    public func setArtwork(_ artwork: URL, forArtist name: String) throws -> Favorites {
        var favorites = load()
        let id = MusicLikedArtist.key(name)
        guard let index = favorites.artists.firstIndex(where: { $0.id == id }),
              favorites.artists[index].artwork != artwork else { return favorites }
        favorites.artists[index].artwork = artwork
        try save(favorites)
        return favorites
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
