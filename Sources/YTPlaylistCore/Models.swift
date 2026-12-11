import Foundation

// MARK: - Models
//
// Everything a saved playlist needs, and nothing it must not store.
//
// A saved playlist keeps ONLY the identity and metadata of its tracks:
// videoId, title, artist (channel name), duration and cover URL. There is
// deliberately NO field for an audio URL anywhere in this file: InnerTube
// audio URLs expire after ~6 hours and are bound to the resolving IP, so
// they are resolved fresh on the phone at play time (see
// InnerTubeClient.resolveAudioURL) and held only in memory for the track
// that is playing. Storing them would silently break playback later.
//
// No matching to other music sources exists in the YouTube path:
// tracks are YouTube videos, played as YouTube audio. Sourced
// tracks (see `PlaylistSource.qq` etc.) are a separate, explicit
// playback path: they carry cross-platform song IDs in
// `PlaylistTrack.catalogIDs` and resolve through the music-source
// channels at play time (see ChannelProviders / SourceResolver).
// Spotify tracks match to YouTube, never to a music source.

// MARK: - Track

/// Where a track comes from. YouTube tracks play their own video;
/// Spotify tracks have no YouTube videoId and play by matching to
/// YouTube at play time (see `InnerTubeClient.searchVideo`); sourced
/// tracks (`qq` / `netease` / `kuwo` / `migu`) carry a catalog song
/// ID and play by resolving it through the music-source channels
/// (see SourceResolver). The property is Optional so old saves
/// (which predate it) decode as nil and default to `.youtube`.
public enum PlaylistSource: String, Codable, Sendable {
    case youtube
    case spotify
    case qq
    case netease
    case kuwo
    case migu
    /// Songs from user-imported music extensions (Phase 4).
    case ext
}

/// One video inside a YouTube playlist: the unit of playback.
/// `id` is the 11-character YouTube videoId.
// MARK: - Search filter labels (Yingxia `MusicSearchFilter`)
//
// A song's release decade, genre and language, as QQ Music lists
// them (`MusicSearchFilter.swift:45-134`): only QQ's search
// entries carry them — another catalog's song carries them when it
// is the same recording as a QQ song, and a song nobody labelled is
// hidden while a filter that needs the label is on
// (`MusicSearchFilter.swift:9-10`). The decade/genre/language
// menus narrow songs and artists by all three, albums by the year
// only, playlists by none (`facets(for:)`,
// `MusicSearchFilter.swift:33-39`).

/// A song's genre as QQ Music lists it. Dance and Electronica are
/// one genre here, as are New Age and Easy Listening (Yingxia
/// `MusicSearchFilter.swift:69-70`).
public enum MusicGenre: String, Codable, Sendable, CaseIterable, Hashable {
    case pop, rock, hipHop, rnb, electronic, folk, jazz, blues, classical, country, latin, metal, reggae, soundtrack, newAge

    /// QQ's `genre` numbers, as its song details name them
    /// (Yingxia `MusicSearchFilter.swift:74-88`, checked
    /// 2026-11-07 against ~130 songs).
    public init?(qqCode: Int) {
        switch qqCode {
        case 1: self = .pop
        case 2: self = .classical
        case 3: self = .jazz
        case 15: self = .blues
        case 19: self = .country
        case 20, 22: self = .electronic
        case 21, 31: self = .newAge
        case 23: self = .folk
        case 27: self = .latin
        case 28: self = .metal
        case 33: self = .rnb
        case 34: self = .hipHop
        case 35: self = .reggae
        case 36: self = .rock
        case 37: self = .soundtrack
        default: return nil
        }
    }
}

/// The language a song is sung in, as QQ Music lists it;
/// `instrumental` has no singing (Yingxia
/// `MusicSearchFilter.swift:96-97`).
public enum MusicLanguage: String, Codable, Sendable, CaseIterable, Hashable {
    case mandarin, cantonese, english, japanese, korean, spanish, instrumental

    /// QQ's `language` numbers, as its song details name them
    /// (Yingxia `MusicSearchFilter.swift:101-111`, checked
    /// 2026-11-07).
    public init?(qqCode: Int) {
        switch qqCode {
        case 0: self = .mandarin
        case 1: self = .cantonese
        case 3: self = .japanese
        case 4: self = .korean
        case 5: self = .english
        case 9: self = .instrumental
        case 16: self = .spanish
        default: return nil
        }
    }
}

public struct PlaylistTrack: Identifiable, Hashable, Codable, Sendable {
    public var id: String { videoId }

    public let videoId: String
    /// For Spotify tracks this is the Spotify track id (22 chars),
    /// not a YouTube videoId — see `source`.
    public let title: String
    /// Channel / uploader display name, when the listing provides one.
    public let artist: String?
    /// Duration in seconds, when the listing provides one (live /
    /// upcoming videos have none).
    public let durationSeconds: Double?
    /// Cover image URL (i.ytimg.com thumbnail). Display only.
    public let coverURLString: String?
    /// `.spotify` for tracks read from a Spotify playlist (they play
    /// by YouTube matching); nil decodes as `.youtube`.
    public let source: PlaylistSource?
    /// Cross-platform song IDs for sourced tracks, keyed by platform
    /// (`[.qq: mid]`, `[.netease: id]`, …). Nil for old saves and
    /// for pure YouTube tracks. `videoId` always holds the primary
    /// platform's song ID (see `songID(for:)`).
    public let catalogIDs: [MusicPlatform: String]?
    /// The album the listing names, when it names one (sourced
    /// tracks only). Used by "Go to Album": the album page opens
    /// from `albumIDs` when the catalog gave one, else by searching
    /// albums for this name + artist (see MusicAlbumLookup).
    public let album: String?
    /// The album's ID per platform, when the listing carries it
    /// (QQ album mid, NetEase album id). Nil for old saves and for
    /// listings without one (Kuwo / Migu name the album only).
    public let albumIDs: [MusicPlatform: String]?
    /// The release year, genre and language, for search filters
    /// (Yingxia `MusicTrack.year/genre/language`,
    /// `MusicModels.swift:65-68`). Only QQ Music's entries carry
    /// them — the other catalogs list no year, genre or language,
    /// so their songs are unlabelled and a filter that needs the
    /// label hides them. Nil decodes for old saves and for
    /// non-QQ tracks.
    public let year: Int?
    public let genre: MusicGenre?
    public let language: MusicLanguage?

    /// Display artist: nil when the listing names no artist or
    /// names only blank text. A downloaded track stores "" when
    /// the listing named no artist, and `??` does not catch "" —
    /// the mini bar showed a blank second line instead of the
    /// "unknown artist" copy (1.0.12).
    public var displayArtist: String? {
        guard let artist, !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return artist
    }

    /// The version kinds the title names (G7, Yingxia
    /// `MusicTrack.tags`, `Sources/TVCore/MusicModels.swift:56,81`,
    /// HEAD 1e1ac37): live, remix, cover, … — what the import
    /// choice view's pills show, so the reader can tell the live
    /// cut from the studio one before choosing. Yingxia's is a
    /// `Set` of tag structs carrying `.name`; Aloha's kinds are
    /// the same seven plus `alternate`, already in display order,
    /// and the localized names come from the plugin's
    /// `MusicTrackRow.versionTagLabels`.
    public var tags: [MusicVersionTagKind] {
        MusicVersionTag.displayKinds(in: title)
    }

    /// Effective source (`.youtube` unless the track says otherwise).
    public var effectiveSource: PlaylistSource { source ?? .youtube }

    /// The song ID for a platform: the catalog ID when present, else
    /// `videoId` when it already is that platform's ID.
    public func songID(for platform: MusicPlatform) -> String? {
        if let id = catalogIDs?[platform] { return id }
        if source?.rawValue == platform.rawValue { return videoId }
        return nil
    }

    /// Every song ID the track carries, by platform: the catalog IDs
    /// plus the primary platform ID from `videoId`. This is what the
    /// source resolver walks its route order against.
    public var allSongIDs: [MusicPlatform: String] {
        var ids = catalogIDs ?? [:]
        if let source, let platform = MusicPlatform(rawValue: source.rawValue) {
            ids[platform] = ids[platform] ?? videoId
        }
        return ids
    }

    public var coverURL: URL? {
        guard let coverURLString else { return nil }
        return URL(string: coverURLString)
    }

    public init(
        videoId: String,
        title: String,
        artist: String? = nil,
        durationSeconds: Double? = nil,
        coverURLString: String? = nil,
        source: PlaylistSource? = nil,
        catalogIDs: [MusicPlatform: String]? = nil,
        album: String? = nil,
        albumIDs: [MusicPlatform: String]? = nil,
        year: Int? = nil,
        genre: MusicGenre? = nil,
        language: MusicLanguage? = nil
    ) {
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.durationSeconds = durationSeconds
        self.coverURLString = coverURLString
        self.source = source
        self.catalogIDs = catalogIDs
        self.album = album
        self.albumIDs = albumIDs
        self.year = year
        self.genre = genre
        self.language = language
    }
}

// MARK: - Playlist

/// A public YouTube playlist saved into "My Playlists".
/// `id` is the YouTube playlist id (the `list=` value).
public struct SavedPlaylist: Identifiable, Hashable, Codable, Sendable {
    public var id: String { playlistId }

    public let playlistId: String
    public let title: String
    /// A user-chosen name for the list (rename). Nil means "use
    /// the upstream title". Stored separately from `title` so a
    /// manual refresh / auto-sync — which replaces `title` with
    /// the fresh upstream name — never silently undoes a rename.
    /// Old saves predate the field and decode it as nil.
    public let customTitle: String?
    /// The exact text the user pasted (URL or bare id). Kept so the list
    /// can be re-fetched later.
    public let sourceInput: String
    /// Track count YouTube declares for the list (sidebar stats). May be
    /// larger than `tracks.count` when some entries are unplayable
    /// (deleted / private / region-blocked) and therefore never listed.
    public let declaredTotalCount: Int?
    /// Tracks in playlist order. `false` when fetching stopped early
    /// (page cap reached or a page failed) — the UI says so.
    public let isComplete: Bool
    public let tracks: [PlaylistTrack]
    public let savedDate: Date
    /// Last time this saved list was re-fetched from upstream
    /// (auto-sync or manual refresh). Old saves predate the field and
    /// decode it as nil — they fall back to `savedDate` (see
    /// `effectiveLastSync`), so no migration is needed.
    public let lastSyncAt: Date?
    /// Where the list comes from (`.spotify` for Spotify playlists,
    /// which sync and play through their own path). Nil decodes as
    /// `.youtube`, like `PlaylistTrack.source`.
    public let source: PlaylistSource?

    /// Effective source (`.youtube` unless the list says otherwise).
    public var effectiveSource: PlaylistSource { source ?? .youtube }

    public init(
        playlistId: String,
        title: String,
        customTitle: String? = nil,
        sourceInput: String,
        declaredTotalCount: Int? = nil,
        isComplete: Bool,
        tracks: [PlaylistTrack],
        savedDate: Date = Date(),
        lastSyncAt: Date? = nil,
        source: PlaylistSource? = nil
    ) {
        self.playlistId = playlistId
        self.title = title
        self.customTitle = customTitle
        self.sourceInput = sourceInput
        self.declaredTotalCount = declaredTotalCount
        self.isComplete = isComplete
        self.tracks = tracks
        self.savedDate = savedDate
        self.lastSyncAt = lastSyncAt
        self.source = source
    }

    /// The name the UI shows: the rename when there is one, else
    /// the upstream title.
    public var displayTitle: String { customTitle ?? title }

    /// A copy of this list with a new user-chosen name. The
    /// upstream title is untouched, so a later refresh keeps the
    /// rename (see `customTitle`).
    public func renamed(to newTitle: String) -> SavedPlaylist {
        SavedPlaylist(
            playlistId: playlistId,
            title: title,
            customTitle: newTitle,
            sourceInput: sourceInput,
            declaredTotalCount: declaredTotalCount,
            isComplete: isComplete,
            tracks: tracks,
            savedDate: savedDate,
            lastSyncAt: lastSyncAt,
            source: source
        )
    }

    /// The last sync, or the save date for lists never synced.
    public var effectiveLastSync: Date { lastSyncAt ?? savedDate }

    /// Auto-sync throttle: background re-fetch at most once per
    /// 30 minutes per playlist. Manual refresh always forces a
    /// re-fetch regardless of this.
    public static let autoSyncInterval: TimeInterval = 30 * 60

    /// True when a background auto-sync is due (last sync older than
    /// the interval). The interval comes from settings (15 / 30 /
    /// 60 minutes; the default is the old 30-minute throttle).
    /// Pure, so tests can cover it without a clock.
    public func shouldAutoSync(now: Date = Date(), interval: TimeInterval = Self.autoSyncInterval) -> Bool {
        now.timeIntervalSince(effectiveLastSync) >= interval
    }

    /// Merge a fresh upstream fetch into this saved list: the fresh
    /// track list replaces the old one in upstream order (new tracks
    /// appear, removed tracks drop, metadata updates), the original
    /// save date is kept, and the sync time is stamped. The rename
    /// survives: `title` takes the fresh upstream name, but
    /// `customTitle` carries over, so `displayTitle` is unchanged.
    /// Pure, so tests can cover it without the store.
    public func merged(with fresh: SavedPlaylist, now: Date = Date()) -> SavedPlaylist {
        SavedPlaylist(
            playlistId: playlistId,
            title: fresh.title,
            customTitle: customTitle,
            sourceInput: sourceInput,
            declaredTotalCount: fresh.declaredTotalCount,
            isComplete: fresh.isComplete,
            tracks: fresh.tracks,
            savedDate: savedDate,
            lastSyncAt: now,
            source: source ?? fresh.source
        )
    }
}

// MARK: - Playlist collage cover (1.0.112)
//
// Jack 2026-12-11: a playlist imported from YouTube / Spotify
// gets a cover composed from its first four songs' covers (a
// 2x2 collage), so the list reads at a glance instead of
// wearing only its first song's picture. The pure half lives
// here — which covers, in which order, laid out how — so tests
// cover it on Linux; composing the JPEG and keeping it beside
// the playlists is `MusicPlaylistArtwork` (plugin target,
// UIKit), storing through the same `<id>.jpg` every surface
// already draws.

public enum PlaylistCollage {
    /// One tile of the collage, in unit-square coordinates
    /// (0...1 on both axes, origin top-left). Plain doubles:
    /// Core builds on Linux, where CoreGraphics does not exist.
    public struct Tile: Equatable, Sendable {
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    /// Whether this list gets a collage cover: imported from
    /// YouTube or Spotify (Aloha's own import — those lists keep
    /// their upstream id), never a local list (`local-…`, made
    /// here or by the Yingxia-style import) and never a sourced
    /// list, whose cover is the source's own picture.
    public static func isCandidate(_ playlist: SavedPlaylist) -> Bool {
        guard !playlist.playlistId.hasPrefix("local-") else { return false }
        return playlist.effectiveSource == .youtube || playlist.effectiveSource == .spotify
    }

    /// The covers the collage is made of: the first four
    /// distinct cover URLs in track order. Distinct, because
    /// four songs off one album would otherwise tile the same
    /// picture four times; scanning past repeats still starts
    /// at the first song. Tracks without a cover are skipped.
    public static func coverURLs(tracks: [PlaylistTrack]) -> [URL] {
        var seen: Set<String> = []
        var urls: [URL] = []
        for track in tracks {
            guard let url = track.coverURL, seen.insert(url.absoluteString).inserted else { continue }
            urls.append(url)
            if urls.count == 4 { break }
        }
        return urls
    }

    /// What a stored collage was made from, so a refresh that
    /// changes the first songs re-makes it and one that does
    /// not leaves it alone.
    public static func fingerprint(urls: [URL]) -> String {
        urls.map(\.absoluteString).joined(separator: "\n")
    }

    /// The tiles for `count` covers on the unit square: four
    /// make the 2x2; three put the first tall on the left with
    /// the other two stacked right; two sit side by side; one
    /// fills the square. No covers, no tiles.
    public static func layout(count: Int) -> [Tile] {
        switch count {
        case 1:
            return [Tile(x: 0, y: 0, width: 1, height: 1)]
        case 2:
            return [
                Tile(x: 0, y: 0, width: 0.5, height: 1),
                Tile(x: 0.5, y: 0, width: 0.5, height: 1),
            ]
        case 3:
            return [
                Tile(x: 0, y: 0, width: 0.5, height: 1),
                Tile(x: 0.5, y: 0, width: 0.5, height: 0.5),
                Tile(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
            ]
        case 4...:
            return [
                Tile(x: 0, y: 0, width: 0.5, height: 0.5),
                Tile(x: 0.5, y: 0, width: 0.5, height: 0.5),
                Tile(x: 0, y: 0.5, width: 0.5, height: 0.5),
                Tile(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
            ]
        default:
            return []
        }
    }
}

// MARK: - Duration

/// Parse a YouTube duration badge ("3:36", "1:02:03") into seconds.
/// Returns `nil` for "LIVE", "UPCOMING" and anything unparseable — those
/// tracks simply show no duration. Mirrors yt-dlp `parse_duration`.
public func parseDurationText(_ text: String?) -> Double? {
    guard let text else { return nil }
    let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !cleaned.isEmpty, cleaned != "live", cleaned != "upcoming" else { return nil }
    let parts = cleaned.split(separator: ":").compactMap { Double($0) }
    guard parts.count >= 2, parts.count <= 3, parts.count == cleaned.split(separator: ":").count else {
        return nil
    }
    var total = 0.0
    for part in parts { total = total * 60 + part }
    return total
}

// MARK: - Now Playing metadata

/// Keys of the dictionary handed to MPNowPlayingInfoCenter.
///
/// Kept here as plain strings (not a MediaPlayer import) so the
/// builder below stays unit-testable on Linux, where MediaPlayer does
/// not exist. The values are the documented NSString values of
/// MediaPlayer's MPMediaItemPropertyTitle / MPMediaItemPropertyArtist /
/// MPMediaItemPropertyAlbumTitle / MPMediaItemPropertyPlaybackDuration /
/// MPNowPlayingInfoPropertyElapsedPlaybackTime /
/// MPNowPlayingInfoPropertyPlaybackRate. The plugin passes the built
/// dictionary straight to MPNowPlayingInfoCenter, which reads the same
/// keys; artwork (MPMediaItemArtwork, needs UIKit) is attached by the
/// plugin layer, not here.
public enum NowPlayingInfoKey {
    public static let title = "title"
    public static let artist = "artist"
    public static let albumTitle = "albumTitle"
    public static let playbackDuration = "playbackDuration"
    public static let elapsedPlaybackTime = "elapsedPlaybackTime"
    public static let playbackRate = "playbackRate"
    public static let artwork = "artwork"
}

/// Build the now-playing dictionary for a track (lock screen /
/// Control Center / Dynamic Island).
///
/// - Parameters:
///   - track: the track now playing.
///   - albumTitle: the playlist title, shown as the "album".
///   - elapsedSeconds: current playback position in seconds.
///   - playbackRate: 1.0 while playing, 0.0 while paused.
/// - Returns: a dictionary keyed by `NowPlayingInfoKey`. Keys whose
///   value is unknown are omitted (no artist, no album, no duration
///   for live / upcoming videos), so the system simply shows less
///   instead of a placeholder.
public func nowPlayingInfo(
    for track: PlaylistTrack,
    albumTitle: String?,
    elapsedSeconds: Double,
    playbackRate: Double
) -> [String: Any] {
    var info: [String: Any] = [:]
    info[NowPlayingInfoKey.title] = track.title
    if let artist = track.artist, !artist.isEmpty {
        info[NowPlayingInfoKey.artist] = artist
    }
    if let albumTitle, !albumTitle.isEmpty {
        info[NowPlayingInfoKey.albumTitle] = albumTitle
    }
    if let duration = track.durationSeconds,
       duration.isFinite, duration > 0 {
        info[NowPlayingInfoKey.playbackDuration] = duration
    }
    // Note the explicit 0.0: a bare `0` in the ternary below would be
    // inferred as Int, and the stored value would fail an `as? Double`
    // read (and confuse MPNowPlayingInfoCenter, which expects a number
    // it can read as a double).
    let elapsed = elapsedSeconds.isFinite ? max(0, elapsedSeconds) : 0.0
    info[NowPlayingInfoKey.elapsedPlaybackTime] = elapsed
    info[NowPlayingInfoKey.playbackRate] = playbackRate
    return info
}

// MARK: - Errors


/// Errors surfaced to the UI. Every case maps to a localized string in the
/// plugin (see `playlist.error.*` keys); nothing is silently swallowed and
/// no login is ever attempted: a list that needs login is reported, not
/// worked around.
public enum PlaylistError: Error, LocalizedError, Equatable, Sendable {
    case invalidInput(String)
    case networkFailure(String)
    case httpStatus(Int)
    case parsingFailed(String)
    /// The playlist cannot be read without login (private / unlisted /
    /// deleted / region-blocked). The plugin does not log in to YouTube.
    case notAccessible(String)
    case noTracks
    /// The video has no AVPlayer-playable audio format right now
    /// (only signature-ciphered or SABR-only formats were returned).
    case noAudioFormat
    case playability(String)
    /// YouTube answered with its bot-check ("Sign in to confirm you're
    /// not a bot") or with an HTTP 403 and no body at all (CI Build
    /// #11), usually because the resolving IP is a datacenter IP
    /// (e.g. a CI runner). This is NOT a code failure and NOT a login
    /// prompt: the plugin never logs in to YouTube. The CI live check
    /// treats this as BOT_CHECK, retries once with fresh visitorData,
    /// and if it persists fails with this message so the cause is
    /// obvious instead of looking like a generic failure.
    case botCheck

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let input): return "Invalid playlist link or ID: \(input)"
        case .networkFailure(let detail): return "Network failure: \(detail)"
        case .httpStatus(let code): return "HTTP status \(code)"
        case .parsingFailed(let detail): return "Parsing failed: \(detail)"
        case .notAccessible(let detail): return "Playlist not accessible: \(detail)"
        case .noTracks: return "No playable tracks found in this playlist"
        case .noAudioFormat: return "No playable audio format for this video"
        case .playability(let reason): return "Video not playable: \(reason)"
        case .botCheck: return "BOT_CHECK: YouTube blocked this IP with its bot-check ('Sign in to confirm you're not a bot' page, or HTTP 403 with no body) — datacenter IP, not a code failure, try again later"
        }
    }

    /// 401/403/404/410: the link expired — Yingxia `TransferError.expired`
    /// (`Sources/TVCore/DownloadTransfer.swift:63`): "links from most
    /// sources expire, so the episode is resolved again." The status
    /// list lives in one place, `DownloadRangeDecision.expiredStatuses`.
    public var isExpiredLink: Bool {
        if case .httpStatus(let code) = self { return DownloadRangeDecision.expiredStatuses.contains(code) }
        return false
    }

    /// Localization key used by the plugin UI (see Localizable.strings).
    public var localizationKey: String {
        switch self {
        case .invalidInput: return "playlist.error.invalidInput"
        case .networkFailure, .httpStatus: return "playlist.error.network"
        case .parsingFailed: return "playlist.error.parseFailed"
        case .notAccessible: return "playlist.error.notAccessible"
        case .noTracks: return "playlist.error.noTracks"
        case .noAudioFormat, .playability: return "playlist.error.unplayable"
        // A bot-check is a network/environment condition (the IP is
        // being challenged), so the UI shows the existing network error
        // — same as any other network failure, no new strings needed.
        case .botCheck: return "playlist.error.network"
        }
    }
}
