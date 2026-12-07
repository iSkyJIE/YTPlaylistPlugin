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
// No matching to other music sources exists in this plugin: tracks are
// YouTube videos, played as YouTube audio. There is no NetEase / Kuwo /
// QQ lookup, no title search, no `songid` translation.

// MARK: - Track

/// One video inside a YouTube playlist: the unit of playback.
/// `id` is the 11-character YouTube videoId.
public struct PlaylistTrack: Identifiable, Hashable, Codable, Sendable {
    public var id: String { videoId }

    public let videoId: String
    public let title: String
    /// Channel / uploader display name, when the listing provides one.
    public let artist: String?
    /// Duration in seconds, when the listing provides one (live /
    /// upcoming videos have none).
    public let durationSeconds: Double?
    /// Cover image URL (i.ytimg.com thumbnail). Display only.
    public let coverURLString: String?

    public var coverURL: URL? {
        guard let coverURLString else { return nil }
        return URL(string: coverURLString)
    }

    public init(
        videoId: String,
        title: String,
        artist: String? = nil,
        durationSeconds: Double? = nil,
        coverURLString: String? = nil
    ) {
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.durationSeconds = durationSeconds
        self.coverURLString = coverURLString
    }
}

// MARK: - Playlist

/// A public YouTube playlist saved into "My Playlists".
/// `id` is the YouTube playlist id (the `list=` value).
public struct SavedPlaylist: Identifiable, Hashable, Codable, Sendable {
    public var id: String { playlistId }

    public let playlistId: String
    public let title: String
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

    public init(
        playlistId: String,
        title: String,
        sourceInput: String,
        declaredTotalCount: Int? = nil,
        isComplete: Bool,
        tracks: [PlaylistTrack],
        savedDate: Date = Date()
    ) {
        self.playlistId = playlistId
        self.title = title
        self.sourceInput = sourceInput
        self.declaredTotalCount = declaredTotalCount
        self.isComplete = isComplete
        self.tracks = tracks
        self.savedDate = savedDate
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
    /// not a bot"), usually because the resolving IP is a datacenter IP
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
        case .botCheck: return "BOT_CHECK: YouTube returned 'Sign in to confirm you're not a bot' from this IP (datacenter bot-check, not a code failure — try again later)"
        }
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
