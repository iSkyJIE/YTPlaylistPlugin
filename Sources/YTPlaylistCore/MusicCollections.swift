import Foundation

// MARK: - Collections (Yingxia `MusicCollections.swift`, `MusicCollectionCatalogs.swift`, `MusicNeteaseCollections.swift`)
//
// An album or a playlist in one catalog: the search lists it, the
// detail page fetches its tracks when opened. Adapted from Yingxia's
// collection model and ranking — the same shapes (kind / platform /
// collectionID / title / subtitle / artwork / trackCount / year) and
// Yingxia's exact ranking (`MusicCollections.rank`, HEAD 1e1ac37),
// against this plugin's PlaylistTrack and `MusicMatching` fold.

/// An album or a playlist in one catalog. Its tracks are fetched
/// when the detail page opens.
public struct MusicCollection: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable, Hashable {
        case album
        case playlist
    }

    public var kind: Kind
    public var platform: MusicPlatform
    public var collectionID: String
    public var title: String
    /// The artist of an album, the creator of a playlist.
    public var subtitle: String?
    public var artworkURLString: String?
    public var trackCount: Int?
    /// An album's release year.
    public var year: String?

    public init(
        kind: Kind,
        platform: MusicPlatform,
        collectionID: String,
        title: String,
        subtitle: String? = nil,
        artworkURLString: String? = nil,
        trackCount: Int? = nil,
        year: String? = nil
    ) {
        self.kind = kind
        self.platform = platform
        self.collectionID = collectionID
        self.title = title
        self.subtitle = subtitle.flatMap { $0.isEmpty ? nil : $0 }
        self.artworkURLString = artworkURLString
        self.trackCount = trackCount.flatMap { $0 > 0 ? $0 : nil }
        self.year = year.flatMap { $0.isEmpty ? nil : $0 }
    }

    public var id: String { platform.rawValue + ":" + kind.rawValue + ":" + collectionID }

    public var artworkURL: URL? {
        guard let artworkURLString else { return nil }
        return URL(string: artworkURLString)
    }
}

/// An artist as a catalog lists them — shown on the artist page,
/// not played. `platform` is nil for Apple Music metadata artists
/// (their songs live in the Apple catalog, not in a playable one).
public struct MusicArtist: Identifiable, Hashable, Sendable {
    public var artistID: String
    public var name: String
    public var platform: MusicPlatform?
    public var artworkURLString: String?
    public var albumCount: Int?
    public var songCount: Int?

    public init(
        artistID: String,
        name: String,
        platform: MusicPlatform? = nil,
        artworkURLString: String? = nil,
        albumCount: Int? = nil,
        songCount: Int? = nil
    ) {
        self.artistID = artistID
        self.name = name
        self.platform = platform
        self.artworkURLString = artworkURLString
        self.albumCount = albumCount
        self.songCount = songCount
    }

    public var id: String { (platform?.rawValue ?? "apple") + ":" + artistID }

    public var artworkURL: URL? {
        guard let artworkURLString else { return nil }
        return URL(string: artworkURLString)
    }
}

/// Albums and playlists in a catalog: search, and their tracks.
public protocol MusicCollectionSource: Sendable {
    var platform: MusicPlatform { get }
    func searchCollections(_ query: String, kind: MusicCollection.Kind, page: Int) async throws -> [MusicCollection]
    /// The tracks in order, at most `MusicCollections.trackLimit`.
    func tracks(of collection: MusicCollection) async throws -> [PlaylistTrack]
}

public enum MusicCollections {
    /// A playlist can hold thousands of songs; a queue this long is
    /// plenty to play through.
    public static let trackLimit = 500

    /// Best first: the title the query names, then an album whose
    /// title AND artist the query names, then an artist who is the
    /// whole query (by name, or by pinyin typed in Latin letters:
    /// "xufei" is 许飞), then titles holding the query, then a
    /// subtitle (artist/creator) the query mentions; ties keep
    /// catalog order. An artist's own albums come before someone
    /// else's titled "… ft. Xufei Gao" (Yingxia `MusicCollections.rank`,
    /// `Sources/TVCore/MusicCollections.swift:62-84`, HEAD 1e1ac37).
    public static func rank(_ collections: [MusicCollection], query: String) -> [MusicCollection] {
        let core = MusicMatching.coreQuery(query)
        let scores: [Int] = collections.map { collection in
            let title = MusicMatching.foldedAlphanumerics(collection.title)
            let owner = MusicMatching.foldedAlphanumerics(collection.subtitle ?? "")
            var score = 0
            if title == core { score = 100 }
            else if !title.isEmpty && core.contains(title) && !owner.isEmpty && core.contains(owner) { score = 110 }
            else if !core.isEmpty && MusicMatching.names(core, artist: collection.subtitle ?? "", whole: true) { score = 70 }
            else if !title.isEmpty && (core.contains(title) || title.contains(core)) { score = 60 }
            else if MusicMatching.mentions(core, artist: collection.subtitle ?? "") { score = 40 }
            return score
        }
        let order = collections.indices.sorted { a, b in
            scores[a] == scores[b] ? a < b : scores[a] > scores[b]
        }
        return order.map { collections[$0] }
    }
}

/// The album a song is on, as its page opens ("Go to Album"): from
/// an album ID the song's catalog listed, or else (a song saved
/// before those were kept, or one only Migu or Kuwo listed) by
/// searching albums for its album name and artist. Adapted from
/// Yingxia's `MusicAlbumLookup` (QQ + NetEase only — Kuwo/Migu
/// listings name the album but carry no album ID).
public enum MusicAlbumLookup {
    /// The catalogs whose album pages open, in the order tried.
    public static let platforms: [MusicPlatform] = [.qq, .netease]

    /// Whether "Go to Album" has anything to look for: a sourced
    /// song that names its album.
    public static func canLook(_ track: PlaylistTrack) -> Bool {
        track.source != nil && track.source != .youtube && track.source != .spotify
            && !(track.album ?? "").isEmpty
    }

    /// The album from an ID the song carries, without a request.
    /// (Yingxia `MusicAlbumLookup.known`, `Sources/TVCore/MusicCollections.swift:93-100`,
    /// HEAD 1e1ac37.) A song of the listener's own server or folder opens its album there,
    /// never a catalog's — so the own-library branch comes first, before the catalog guard
    /// (`!track.isOwn`): an own song's album IDs are server/local IDs, and the catalog branch
    /// below would never match them. The own branch is deliberately NOT guarded by `canLook`:
    /// Aloha's `canLook` means "a catalog song" (a source is set, not YouTube/Spotify), while
    /// an own song carries no `source` at all — it is identified by its server/local catalog
    /// IDs. Yingxia's `canLook` is the opposite test (`source == nil`, where `source` is a
    /// TV episode), so it passes for own songs; requiring Aloha's `canLook` here made this
    /// branch dead — own tracks never satisfied it.
    public static func known(_ track: PlaylistTrack) -> MusicCollection? {
        if let title = track.album, !title.isEmpty,
           let platform = [MusicPlatform.server, .local].first(where: { track.albumIDs?[$0] != nil }),
           let id = track.albumIDs?[platform] {
            return MusicCollection(
                kind: .album, platform: platform, collectionID: id, title: title,
                subtitle: track.artist, artworkURLString: track.coverURLString)
        }
        guard canLook(track), !track.isOwn, let title = track.album, let ids = track.albumIDs,
              let platform = platforms.first(where: { ids[$0] != nil }),
              let id = ids[platform] else { return nil }
        return MusicCollection(
            kind: .album, platform: platform, collectionID: id, title: title,
            subtitle: track.artist, artworkURLString: track.coverURLString)
    }

    /// The album, from an ID the song carries, or else the first
    /// catalog whose album search lists it. (1.0.93) The guard here
    /// is the album name, not `canLook`: Yingxia's `find`
    /// (`Sources/TVCore/MusicCollections.swift:105`, 36053c0) guards
    /// `canLook`, and Yingxia's `canLook` (`:90`) is
    /// `track.source == nil` — where `source` is `MusicSourceEpisode?`
    /// (`MusicModels.swift:59-60`), set only for an episode of a
    /// TVBox source. A song whose catalog identity was never kept —
    /// Yingxia's own comment on `MusicAlbumLookup` says "a song saved
    /// before those were kept" — is found by this name search, and a
    /// cached song is exactly that: `DownloadedTrack` keeps the album
    /// name but no album IDs. `known()` above still guards `canLook`,
    /// so an ID-based lookup keeps needing a catalog source (the
    /// `CollectionParsingTests.testAlbumLookupKnown` pin: a YouTube
    /// track's stray album IDs open nothing).
    public static func find(_ track: PlaylistTrack, in sources: [any MusicCollectionSource]) async -> MusicCollection? {
        if let known = known(track) { return known }
        // (1.0.99, G14) Yingxia `find` (`MusicCollections.swift:105`) also guards `!track.isOwn`:
        // an own song with no album ID has no catalog album to find — its album lives on its own
        // server or in its own folder, and a catalog name search would open someone else's album.
        guard !track.isOwn, let title = track.album, !title.isEmpty else { return nil }
        let query = ([title] + [track.artist].compactMap { $0 }).joined(separator: " ")
        for platform in platforms {
            guard let source = sources.first(where: { $0.platform == platform }),
                  let albums = try? await source.searchCollections(query, kind: .album, page: 1) else { continue }
            if Task.isCancelled { return nil }
            if let album = best(albums, for: track) { return album }
        }
        return nil
    }

    /// The album named as the song names it, by one of its artists:
    /// catalogs list other artists' albums of that name ("Greatest
    /// Hits"), which are not this song's.
    static func best(_ albums: [MusicCollection], for track: PlaylistTrack) -> MusicCollection? {
        let title = SourcedSearch.normalize(track.album ?? "")
        let artist = SourcedSearch.normalize(track.artist ?? "")
        guard !title.isEmpty else { return nil }
        return albums.first { album in
            guard album.kind == .album, SourcedSearch.normalize(album.title) == title else { return false }
            let owner = SourcedSearch.normalize(album.subtitle ?? "")
            return owner.isEmpty || artist.isEmpty || owner.contains(artist) || artist.contains(owner)
        }
    }
}
