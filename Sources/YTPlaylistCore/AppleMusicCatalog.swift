import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Apple Music metadata (iTunes Search API)
//
// Metadata only — songs, albums and artists as Apple lists them:
// title, artist, album, cover, release date, genre, track list.
// This is NOT a playback catalog: there is no MusicKit key and no
// Yingxia Cloudflare Worker here (the roadmap §3 hard rule), so
// nothing from this catalog plays. It enriches the artist and
// album pages (bigger artwork, release date, genre, an artist's
// other albums) and appears in search as a clearly labelled
// metadata section.
//
// The source is Apple's public iTunes Search API — anonymous, no
// key, no login. Storefronts are tried by UI language (Yingxia:
// cn/tw/jp/kr/us): Chinese music is tried in CN first, then TW,
// then US (verified live 2026-12-07: "周杰伦 晴天" returns 0 in
// CN/US and 2 in TW — an empty storefront falls through to the next).

/// One metadata record from Apple Music (iTunes Search API).
public struct AppleMusicMetadata: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        case song
        case album
        case artist
    }

    public var kind: Kind
    public var trackID: String?
    public var collectionID: String?
    public var artistID: String?
    public var title: String
    public var artist: String?
    public var album: String?
    public var artworkURLString: String?
    public var releaseDate: String?
    public var genre: String?
    public var trackCount: Int?
    public var trackNumber: Int?
    public var durationSeconds: Double?
    public var isrc: String?

    public init(
        kind: Kind,
        trackID: String? = nil,
        collectionID: String? = nil,
        artistID: String? = nil,
        title: String,
        artist: String? = nil,
        album: String? = nil,
        artworkURLString: String? = nil,
        releaseDate: String? = nil,
        genre: String? = nil,
        trackCount: Int? = nil,
        trackNumber: Int? = nil,
        durationSeconds: Double? = nil,
        isrc: String? = nil
    ) {
        self.kind = kind
        self.trackID = trackID
        self.collectionID = collectionID
        self.artistID = artistID
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkURLString = artworkURLString
        self.releaseDate = releaseDate
        self.genre = genre
        self.trackCount = trackCount
        self.trackNumber = trackNumber
        self.durationSeconds = durationSeconds
        self.isrc = isrc
    }

    public var id: String {
        kind.rawValue + ":" + (trackID ?? collectionID ?? artistID ?? title)
    }

    public var artworkURL: URL? {
        guard let artworkURLString else { return nil }
        return URL(string: artworkURLString)
    }

    /// Display artist: nil when the artist is missing or blank —
    /// same rule as `PlaylistTrack.displayArtist`, so rows render
    /// no subtitle instead of an empty line.
    public var displayArtist: String? {
        guard let artist, !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return artist
    }

    /// "2014" from an ISO release date.
    public var year: String? {
        releaseDate.map { String($0.prefix(4)) }
    }
}

/// Apple's public iTunes Search API, anonymous and keyless.
public struct AppleMusicCatalog: Sendable {
    public let session: URLSession
    static let timeout: TimeInterval = 6
    static let searchEndpoint = URL(string: "https://itunes.apple.com/search")!
    static let lookupEndpoint = URL(string: "https://itunes.apple.com/lookup")!
    /// Storefronts tried in order, by UI language (Yingxia
    /// `AppleMusicCatalog`: cn/tw/jp/kr/us by language). Chinese
    /// music is tried in CN first, then TW — CN answers empty
    /// for some queries (verified live 2026-12-07: "周杰伦 晴天"
    /// returns 0 in CN/US and 2 in TW), and an empty storefront
    /// simply falls through to the next.
    public static var storefronts: [String] {
        switch Locale.current.language.languageCode?.identifier {
        case "zh": return ["CN", "TW", "US"]
        case "ja": return ["JP", "TW", "US"]
        case "ko": return ["KR", "TW", "US"]
        default: return ["TW", "US"]
        }
    }
    public static let pageSize = 25

    public init(session: URLSession = .shared) { self.session = session }

    /// Song metadata for a query (title / artist / album / cover /
    /// release date / genre). Tries each storefront until one
    /// answers non-empty.
    public func searchSongs(_ query: String) async throws -> [AppleMusicMetadata] {
        try await search(query, entity: "song", kind: .song)
    }

    /// Album metadata for a query.
    public func searchAlbums(_ query: String) async throws -> [AppleMusicMetadata] {
        try await search(query, entity: "album", kind: .album)
    }

    /// Artist metadata for a query.
    public func searchArtists(_ query: String) async throws -> [MusicArtist] {
        for country in Self.storefronts {
            let results = try await searchArtists(query, country: country)
            if !results.isEmpty { return results }
        }
        return []
    }

    /// The tracks of an album (lookup by collection ID).
    public func albumTracks(collectionID: String) async throws -> [AppleMusicMetadata] {
        for country in Self.storefronts {
            let tracks = try await lookup(id: collectionID, entity: "song", country: country, kind: .song)
            if !tracks.isEmpty { return tracks }
        }
        return []
    }

    /// An artist's albums (lookup by artist ID).
    public func artistAlbums(artistID: String) async throws -> [AppleMusicMetadata] {
        for country in Self.storefronts {
            let albums = try await lookup(id: artistID, entity: "album", country: country, kind: .album)
            if !albums.isEmpty { return albums }
        }
        return []
    }

    private func search(_ query: String, entity: String, kind: AppleMusicMetadata.Kind) async throws -> [AppleMusicMetadata] {
        for country in Self.storefronts {
            var components = URLComponents(url: Self.searchEndpoint, resolvingAgainstBaseURL: false)!
            components.queryItems = [
                URLQueryItem(name: "term", value: query),
                URLQueryItem(name: "media", value: "music"),
                URLQueryItem(name: "entity", value: entity),
                URLQueryItem(name: "limit", value: String(Self.pageSize)),
                URLQueryItem(name: "country", value: country),
            ]
            let results = try await fetchMetadata(url: components.url!, kind: kind)
            if !results.isEmpty { return results }
        }
        return []
    }

    private func searchArtists(_ query: String, country: String) async throws -> [MusicArtist] {
        var components = URLComponents(url: Self.searchEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "musicArtist"),
            URLQueryItem(name: "limit", value: String(Self.pageSize)),
            URLQueryItem(name: "country", value: country),
        ]
        return try await fetchArtists(url: components.url!)
    }

    private func lookup(id: String, entity: String, country: String, kind: AppleMusicMetadata.Kind) async throws -> [AppleMusicMetadata] {
        var components = URLComponents(url: Self.lookupEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "entity", value: entity),
            URLQueryItem(name: "limit", value: "200"),
            URLQueryItem(name: "country", value: country),
        ]
        return try await fetchMetadata(url: components.url!, kind: kind, skipFirst: true)
    }

    private func fetchMetadata(url: URL, kind: AppleMusicMetadata.Kind, skipFirst: Bool = false) async throws -> [AppleMusicMetadata] {
        // Per-run answer cache (Yingxia caches Apple answers
        // per run): the same album/artist page opened twice in
        // one run must not re-fetch. Keyed by the full request
        // URL; in-memory only, never persisted.
        if let cached = Self.cache[url.absoluteString] {
            return Self.dropFirstIfNeeded(cached, skipFirst: skipFirst)
        }
        let (data, response) = try await session.fetchData(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SourceError.invalidResponse("Apple Music HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        let parsed = try Self.parseSearch(data, kind: kind, skipFirst: false)
        Self.cache[url.absoluteString] = parsed
        return Self.dropFirstIfNeeded(parsed, skipFirst: skipFirst)
    }

    /// The lookup endpoints return the looked-up record first,
    /// then its children — drop it when `skipFirst` is set. Kept
    /// separate so the cache stores the full answer.
    private static func dropFirstIfNeeded(_ parsed: [AppleMusicMetadata], skipFirst: Bool) -> [AppleMusicMetadata] {
        skipFirst && !parsed.isEmpty ? Array(parsed.dropFirst()) : parsed
    }

    /// In-memory per-run cache, keyed by request URL. Guarded by
    /// a lock: the catalog is a value type created fresh at every
    /// call site, so the cache must live on the type itself.
    private static var cache: [String: [AppleMusicMetadata]] {
        get { cacheLock.lock(); defer { cacheLock.unlock() }; return _cache }
        set { cacheLock.lock(); defer { cacheLock.unlock() }; _cache = newValue }
    }
    private static var _cache: [String: [AppleMusicMetadata]] = [:]
    private static let cacheLock = NSLock()

    private func fetchArtists(url: URL) async throws -> [MusicArtist] {
        let (data, response) = try await session.fetchData(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SourceError.invalidResponse("Apple Music HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        return try Self.parseArtists(data)
    }

    /// Parse a search (or lookup) response body. Pure, tested.
    /// `skipFirst` drops the lookup's own record (the album or
    /// artist the lookup asked about) and keeps only its children.
    public static func parseSearch(_ data: Data, kind: AppleMusicMetadata.Kind, skipFirst: Bool = false) throws -> [AppleMusicMetadata] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SourceError.invalidResponse("Apple Music: not JSON")
        }
        var results = root.jsonArray("results") ?? []
        if skipFirst, !results.isEmpty { results.removeFirst() }
        return results.compactMap { metadata($0, kind: kind) }
    }

    /// Parse an artist search response body. Pure, tested.
    public static func parseArtists(_ data: Data) throws -> [MusicArtist] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SourceError.invalidResponse("Apple Music: not JSON")
        }
        return (root.jsonArray("results") ?? []).compactMap { result in
            guard let id = result.jsonString("artistId"),
                  let name = result.jsonString("artistName") else { return nil }
            return MusicArtist(
                artistID: id, name: name, platform: nil,
                artworkURLString: result.jsonString("artworkUrl100").map(Self.largerArtwork))
        }
    }

    /// One metadata record. Pure.
    static func metadata(_ result: [String: Any], kind: AppleMusicMetadata.Kind) -> AppleMusicMetadata? {
        guard let title = result.jsonString("trackName") ?? result.jsonString("collectionName") ?? result.jsonString("artistName"),
              !title.isEmpty else { return nil }
        let milliseconds = result.jsonDouble("trackTimeMillis")
        return AppleMusicMetadata(
            kind: kind,
            trackID: result.jsonString("trackId"),
            collectionID: result.jsonString("collectionId"),
            artistID: result.jsonString("artistId"),
            title: title,
            artist: result.jsonString("artistName"),
            album: result.jsonString("collectionName"),
            artworkURLString: result.jsonString("artworkUrl100").map(largerArtwork),
            releaseDate: result.jsonString("releaseDate").map { String($0.prefix(10)) },
            genre: result.jsonString("primaryGenreName"),
            trackCount: result.jsonInt("trackCount"),
            trackNumber: result.jsonInt("trackNumber"),
            durationSeconds: milliseconds.map { $0 / 1000 },
            isrc: result.jsonString("isrc"))
    }

    /// iTunes artwork comes at 100px; the 600px variant is the
    /// same URL with the size swapped.
    static func largerArtwork(_ url100: String) -> String {
        url100.replacingOccurrences(of: "100x100bb", with: "600x600bb")
    }
}
