import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Choose Lyrics (Yingxia `MusicLyricsChoice`,
// `Sources/TVCore/MusicLyricsChoice.swift`, adapted)
//
// A catalog entry whose lyrics the listener can pick for a song:
// the lyrics found by themselves can belong to another recording
// (a live cut, a cover, a different edit) and run out of time
// with what plays, or be another song's. Ported from Yingxia
// `MusicLyricsCandidate` (`:6-29`) and `MusicLyricsSearch`
// (`:32-112`). Adaptation: Yingxia's catalogs are
// `MusicCatalogSource & MusicLyricsSource` (they fetch lyrics
// themselves); Aloha's catalogs only search — the lyric fetch
// goes through `OnlineLyrics.fetch`, the same closure
// `LyricsLoader` already carries as `lyricFetch`.

/// A catalog entry whose lyrics the listener can pick for a song
/// (Yingxia `MusicLyricsCandidate`,
/// `Sources/TVCore/MusicLyricsChoice.swift:6-29`).
public struct MusicLyricsCandidate: Identifiable, Hashable, Codable, Sendable {
    public var platform: MusicPlatform
    public var songID: String
    public var title: String
    public var artists: [String]
    public var album: String?
    /// Seconds, as the catalog lists it.
    public var duration: Double?

    public var id: String { platform.rawValue + ":" + songID }
    public var artistLine: String { artists.joined(separator: " / ") }

    public init(platform: MusicPlatform, songID: String, title: String, artists: [String], album: String? = nil, duration: Double? = nil) {
        self.platform = platform; self.songID = songID; self.title = title; self.artists = artists
        self.album = album.flatMap { $0.isEmpty ? nil : $0 }; self.duration = duration.flatMap { $0 > 0 ? $0 : nil }
    }

    /// A search result's entry in `platform`; nil when that
    /// catalog didn't list it.
    public init?(_ track: PlaylistTrack, platform: MusicPlatform) {
        guard let songID = track.songID(for: platform) else { return nil }
        self.init(platform: platform, songID: songID, title: track.title, artists: track.artist.map { [$0] } ?? [],
                  album: track.album, duration: track.durationSeconds)
    }
}

/// Lyrics to choose from: a search of the catalogs that have
/// lyrics (QQ Music and NetEase), the entries closest to the
/// song playing first, then the catalogs' own order, taking
/// turns between them (Yingxia `MusicLyricsSearch`,
/// `Sources/TVCore/MusicLyricsChoice.swift:32-48`).
public struct MusicLyricsSearch: Sendable {
    public typealias Catalog = any MusicCatalogSource
    let catalogs: [Catalog]
    let timeout: TimeInterval
    let lyricFetch: @Sendable (MusicPlatform, String) async throws -> Lyrics

    public init(catalogs: [Catalog], timeout: TimeInterval = 8,
                lyricFetch: (@Sendable (MusicPlatform, String) async throws -> Lyrics)? = nil) {
        self.catalogs = catalogs
        self.timeout = timeout
        self.lyricFetch = lyricFetch ?? { platform, songID in
            try await OnlineLyrics.fetch(platform: platform, songID: songID, session: .shared)
        }
    }

    public init(session: URLSession = .shared, timeout: TimeInterval = 8) {
        self.init(catalogs: [QQMusicCatalog(session: session), NeteaseMusicCatalog(session: session)], timeout: timeout,
                  lyricFetch: { [session] platform, songID in
                      try await OnlineLyrics.fetch(platform: platform, songID: songID, session: session)
                  })
    }

    /// What the search starts with: the title and the first artist.
    public static func query(for track: PlaylistTrack) -> String {
        ([track.title] + [track.artist].compactMap { $0 }.prefix(1)).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// The first page of each catalog's results for `query`,
    /// ranked against `track`. Catalogs that fail are left out.
    public func candidates(_ query: String, near track: PlaylistTrack?) async -> [MusicLyricsCandidate] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let timeout = timeout
        let lists = await withTaskGroup(of: (Int, [MusicLyricsCandidate]).self) { group in
            for (index, catalog) in catalogs.enumerated() {
                group.addTask {
                    let tracks = (try? await lyricsSearchWithTimeout(timeout) { try await catalog.search(query, page: 1) }) ?? []
                    return (index, tracks.compactMap { MusicLyricsCandidate($0, platform: catalog.platform) })
                }
            }
            var found = Array(repeating: [MusicLyricsCandidate](), count: catalogs.count)
            for await (index, list) in group { found[index] = list }
            return found
        }
        return Self.ranked(lists, near: track)
    }

    /// The lyrics of a chosen entry; nil when its catalog has
    /// none or doesn't answer.
    public func lyrics(for candidate: MusicLyricsCandidate) async -> Lyrics? {
        try? await lyricsSearchWithTimeout(timeout) { try await lyricFetch(candidate.platform, candidate.songID) }
    }

    /// Each catalog's list in its own order, merged: closest to
    /// `track` first, then by place in its list, the catalogs
    /// taking turns. Repeats go.
    static func ranked(_ lists: [[MusicLyricsCandidate]], near track: PlaylistTrack?) -> [MusicLyricsCandidate] {
        var entries: [(candidate: MusicLyricsCandidate, score: Int, place: Int, catalog: Int)] = []
        var seen = Set<String>()
        for (catalog, list) in lists.enumerated() {
            for (place, candidate) in list.enumerated() where seen.insert(candidate.id).inserted {
                entries.append((candidate, track.map { closeness(candidate, to: $0) } ?? 0, place, catalog))
            }
        }
        return entries.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.place != $1.place { return $0.place < $1.place }
            return $0.catalog < $1.catalog
        }.map(\.candidate)
    }

    /// How well an entry fits the song: the same title counts
    /// most (less for another version), then a shared artist,
    /// then a length within the usual tolerance.
    static func closeness(_ candidate: MusicLyricsCandidate, to track: PlaylistTrack) -> Int {
        var score = 0
        let title = MusicMatching.normalize(MusicMatching.baseTitle(candidate.title))
        let wanted = MusicMatching.normalize(MusicMatching.baseTitle(track.title))
        if !wanted.isEmpty, !title.isEmpty {
            // Another recording of the song (a live cut, a remix)
            // has its own timing: it counts less.
            if title == wanted { score += MusicVersionTag.tags(in: candidate.title) == MusicVersionTag.tags(in: track.title) ? 4 : 2 }
            else if title.contains(wanted) || wanted.contains(title) { score += 1 }
        }
        let artists = Set(candidate.artists.map(MusicMatching.normalize).filter { !$0.isEmpty })
        if track.artist.map({ artists.contains(MusicMatching.normalize($0)) }) == true { score += 2 }
        if let a = candidate.duration, let b = track.durationSeconds, abs(a - b) <= MusicMatching.durationTolerance(b) { score += 1 }
        return score
    }
}

/// Runs `body`, throwing `URLError(.timedOut)` when it takes
/// longer than `seconds`. The same race as
/// `MusicServers.withTimeout` (Yingxia `MusicHTTP.withTimeout`);
/// Aloha has no shared equivalent, so the race lives where it
/// is used.
func lyricsSearchWithTimeout<T: Sendable>(_ seconds: TimeInterval, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await body() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw URLError(.timedOut)
        }
        guard let value = try await group.next() else { throw URLError(.timedOut) }
        group.cancelAll()
        return value
    }
}

/// One AMLL TTML DB search hit (Yingxia
/// `MusicTTMLSearchResult`, used by `MusicLyricsPicker`): the
/// record id, the names as the service lists them, and the
/// service name for the row's caption.
public struct MusicTTMLSearchResult: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var artists: [String]
    public var album: String?
    public var sourceName: String

    public init(id: String, title: String, artists: [String], album: String? = nil, sourceName: String = "AMLL TTML DB") {
        self.id = id; self.title = title; self.artists = artists
        self.album = album.flatMap { $0.isEmpty ? nil : $0 }; self.sourceName = sourceName
    }
}
