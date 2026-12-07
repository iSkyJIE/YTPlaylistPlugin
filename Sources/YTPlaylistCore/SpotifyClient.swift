import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Spotify playlist reader (public lists, no login)
//
// Spotify's own audio needs login + Premium, so Spotify tracks play
// by matching to YouTube (the user chose this route). Reading a
// public Spotify playlist needs no login either, and it is read
// embed-first:
//
//   1. GET the embed page (`open.spotify.com/embed/playlist/<id>`).
//      Its Next.js __NEXT_DATA__ JSON already carries the playlist
//      name and the track list (uri, title, subtitle/artists,
//      duration in ms) — no API call needed for the common case,
//      and no API key, embedded credentials or OAuth anywhere.
//      The same JSON carries the anonymous embed bearer token
//      (props.pageProps.state.settings.session.accessToken) for the
//      pagination step below.
//   2. The embed list is capped at about 100 tracks (downloadify).
//      When it hits the cap, the remainder is paged from the Web
//      API (`/v1/playlists/<id>/tracks`, Bearer token, offset
//      pagination, 429 waits out Retry-After and retries once).
//      Those tracks also carry album covers, which the embed list
//      does not.
//   3. Each track maps to a PlaylistTrack (source .spotify): the
//      Spotify track id is stored as videoId — it is NOT a YouTube
//      videoId, and the player resolves it to one via InnerTube
//      search at play time (see `InnerTubeClient.searchVideo`).
//
// Why embed-first: the Web API rate-limits anonymous tokens hard
// from datacenter IPs — verified live from this VM 2026-12-07, the
// tracks endpoint answers HTTP 429 with Retry-After ≈ 7 hours, so
// the API cannot be the primary read path. The embed page and the
// search both work from the same IP.
//
// Public playlists only. Private / liked lists need OAuth and are
// out of scope: an access failure (non-2xx embed page, or
// 401/403/404 from the API) surfaces as `.invalidInput`, the
// existing invalid-input error.
//
// Sources: LStanbrook/downloadify (embed page, first ~100 tracks),
// SoujiOkita98/playlist-roast-skill SKILL.md (token method),
// spotifyscraper (same anonymous-token approach). Verified live
// from this VM 2026-12-07 (see VERIFICATION.md §10e): token
// extraction, embed track list, and the first track's YouTube
// search match.

public final class SpotifyClient: Sendable {
    public let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    private static let embedPageBase = "https://open.spotify.com/embed/playlist/"
    private static let apiBase = "https://api.spotify.com/v1/playlists/"
    private static let browserUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    private static let pageLimit = 100
    /// Hard stop on API pagination, same spirit as the YouTube fetch
    /// (100 pages x 100 tracks). Beyond it the list is incomplete.
    private static let maxPages = 100
    /// The embed page's track list is capped at about 100 tracks
    /// (downloadify). Below the cap the embed list is the whole
    /// list; at the cap the remainder comes from the API.
    private static let embedTrackCap = 100

    // MARK: - Playlist fetch

    /// Fetch a whole public Spotify playlist: name and every track,
    /// in playlist order. Embed-first (see the file header); the Web
    /// API only pages the remainder past the embed cap. Throws
    /// `.invalidInput` when the list needs login (private / liked /
    /// deleted) and `.noTracks` when it is empty.
    public func fetchPlaylist(playlistId: String, sourceInput: String) async throws -> SavedPlaylist {
        let html = try await embedPageHTML(playlistId: playlistId)
        guard let embed = Self.parseEmbedPage(html) else {
            throw PlaylistError.invalidInput(playlistId)
        }
        var tracks = embed.tracks
        var total: Int? = tracks.count
        var isComplete = tracks.count < Self.embedTrackCap
        // Embed list hit the cap: page the remainder from the API.
        // An API failure here keeps the embed tracks and marks the
        // list incomplete (the user still gets the first ~100, and
        // auto-sync retries later) — it never fails the whole add.
        if !isComplete, let token = embed.token {
            do {
                let remainder = try await fetchRemainder(
                    playlistId: playlistId, token: token, offset: tracks.count)
                tracks += remainder.tracks
                total = remainder.total
                isComplete = remainder.isComplete
            } catch {
                total = nil
                isComplete = false
            }
        } else if !isComplete {
            // Cap hit but no token to page with: incomplete.
            total = nil
        }

        guard !tracks.isEmpty else { throw PlaylistError.noTracks }
        return SavedPlaylist(
            playlistId: playlistId,
            title: embed.name,
            sourceInput: sourceInput,
            declaredTotalCount: total,
            isComplete: isComplete,
            tracks: tracks,
            source: .spotify
        )
    }

    /// Page the tracks past the embed cap from the Web API.
    /// Returns the appended tracks, the API total, and whether the
    /// list was read to the end. Throws on API failure (the caller
    /// keeps the embed tracks instead).
    private func fetchRemainder(playlistId: String, token: String, offset: Int) async throws -> (tracks: [PlaylistTrack], total: Int?, isComplete: Bool) {
        var tracks: [PlaylistTrack] = []
        var seen = Set<String>()
        var total: Int?
        var pages = 0
        var isComplete = true
        var currentOffset = offset
        while pages < Self.maxPages {
            pages += 1
            let page = try await tracksPage(playlistId: playlistId, token: token, offset: currentOffset)
            total = page.total
            Self.appendTracks(from: page.items, into: &tracks, seen: &seen)
            currentOffset += page.items.count
            if page.items.count < Self.pageLimit || currentOffset >= (total ?? Int.max) {
                break
            }
            if pages == Self.maxPages { isComplete = false }
        }
        return (tracks, total, isComplete)
    }

    // MARK: - Embed page parsing (pure, covered by tests)

    /// What the embed page carries: the playlist name, its track
    /// list, and the anonymous token for API pagination (nil when
    /// the page has none — the embed tracks still stand).
    struct EmbedPlaylist {
        let name: String
        let tracks: [PlaylistTrack]
        let token: String?
    }

    /// Parse an embed page's __NEXT_DATA__ JSON: playlist name +
    /// track list + anonymous token. Returns `nil` when the page
    /// has no playlist entity (private / deleted list, or Spotify
    /// changed the page).
    static func parseEmbedPage(_ html: String) -> EmbedPlaylist? {
        guard let start = html.range(of: "<script id=\"__NEXT_DATA__\" type=\"application/json\">"),
              let end = html[start.upperBound...].range(of: "</script>"),
              let data = String(html[start.upperBound..<end.lowerBound]).data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entity = ((root["props"] as? [String: Any])?["pageProps"] as? [String: Any])?["state"] as? [String: Any],
              let dataDict = entity["data"] as? [String: Any],
              let playlist = dataDict["entity"] as? [String: Any],
              let name = playlist["name"] as? String, !name.isEmpty,
              let items = playlist["trackList"] as? [[String: Any]] else {
            return nil
        }
        var tracks: [PlaylistTrack] = []
        var seen = Set<String>()
        appendEmbedTracks(from: items, into: &tracks, seen: &seen)
        let token = extractAccessToken(from: html)
        return EmbedPlaylist(name: name, tracks: tracks, token: token)
    }

    /// Map embed track-list items to Spotify tracks. Each item
    /// carries uri (`spotify:track:<id>`), title, subtitle
    /// (artists, comma-separated) and duration in milliseconds; no
    /// per-track cover art (the embed list has none — the API
    /// remainder does). A playlist that contains the same track
    /// twice keeps the first occurrence only, so
    /// `PlaylistTrack.id` stays unique.
    static func appendEmbedTracks(
        from items: [[String: Any]],
        into tracks: inout [PlaylistTrack],
        seen: inout Set<String>
    ) {
        for item in items {
            guard let uri = item["uri"] as? String,
                  uri.hasPrefix("spotify:track:"),
                  !uri.dropFirst("spotify:track:".count).isEmpty,
                  let title = item["title"] as? String, !title.isEmpty else {
                continue
            }
            let trackID = String(uri.dropFirst("spotify:track:".count))
            guard !seen.contains(trackID) else { continue }
            seen.insert(trackID)
            let subtitle = item["subtitle"] as? String
            let artist = (subtitle?.isEmpty == false) ? subtitle : nil
            let duration = (item["duration"] as? NSNumber).map { $0.doubleValue / 1000.0 }
            tracks.append(PlaylistTrack(
                videoId: trackID,
                title: title,
                artist: artist,
                durationSeconds: duration,
                coverURLString: nil,
                source: .spotify
            ))
        }
    }

    // MARK: - Embed token (pure extraction, covered by tests)

    /// The anonymous embed bearer token out of an embed page's
    /// __NEXT_DATA__ JSON. Falls back to any `accessToken` value in
    /// the page, so a minor JSON reshuffle does not break the read.
    /// Returns `nil` when the page carries no token (private list,
    /// deleted list, or Spotify changed the page).
    static func extractAccessToken(from html: String) -> String? {
        if let start = html.range(of: "<script id=\"__NEXT_DATA__\" type=\"application/json\">"),
           let end = html[start.upperBound...].range(of: "</script>") {
            let jsonText = String(html[start.upperBound..<end.lowerBound])
            if let data = jsonText.data(using: .utf8),
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let session = ((root["props"] as? [String: Any])?["pageProps"] as? [String: Any])?["state"] as? [String: Any],
               let settings = session["settings"] as? [String: Any],
               let sessionDict = settings["session"] as? [String: Any],
               let token = sessionDict["accessToken"] as? String,
               !token.isEmpty {
                return token
            }
        }
        // Fallback: first "accessToken": "..." anywhere in the page.
        guard let regex = try? NSRegularExpression(pattern: "\"accessToken\"\\s*:\\s*\"([^\"]+)\"") else {
            return nil
        }
        let range = NSRange(html.startIndex..., in: html)
        guard let match = regex.firstMatch(in: html, range: range),
              let capture = Range(match.range(at: 1), in: html) else {
            return nil
        }
        let token = String(html[capture])
        return token.isEmpty ? nil : token
    }

    // MARK: - Track mapping (pure, covered by tests)

    /// Append one tracks-page worth of items as Spotify tracks.
    /// Null items (removed tracks) and items without an id or a name
    /// are skipped. A playlist that contains the same track twice
    /// keeps the first occurrence only, so `PlaylistTrack.id` stays
    /// unique (the track list renders by id).
    static func appendTracks(
        from items: [[String: Any]],
        into tracks: inout [PlaylistTrack],
        seen: inout Set<String>
    ) {
        for item in items {
            guard let track = item["track"] as? [String: Any],
                  let trackID = track["id"] as? String, !trackID.isEmpty,
                  !seen.contains(trackID),
                  let name = track["name"] as? String, !name.isEmpty else {
                continue
            }
            seen.insert(trackID)
            let artists = (track["artists"] as? [[String: Any]] ?? [])
                .compactMap { $0["name"] as? String }
                .filter { !$0.isEmpty }
            let artist = artists.isEmpty ? nil : artists.joined(separator: ", ")
            let duration = (track["duration_ms"] as? NSNumber).map { $0.doubleValue / 1000.0 }
            let cover = ((track["album"] as? [String: Any])?["images"] as? [[String: Any]])?.first?["url"] as? String
            tracks.append(PlaylistTrack(
                videoId: trackID,
                title: name,
                artist: artist,
                durationSeconds: duration,
                coverURLString: cover,
                source: .spotify
            ))
        }
    }

    // MARK: - Network

    /// One tracks page (limit 100, offset pagination).
    private struct TracksPage {
        let total: Int
        let items: [[String: Any]]
    }

    private func tracksPage(playlistId: String, token: String, offset: Int) async throws -> TracksPage {
        let fields = "total,next,items(track(name,artists(name),album(name),duration_ms,external_urls,uri))"
        var components = URLComponents(string: Self.apiBase + playlistId + "/tracks")!
        components.queryItems = [
            URLQueryItem(name: "limit", value: String(Self.pageLimit)),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "fields", value: fields),
        ]
        guard let url = components.url else {
            throw PlaylistError.parsingFailed("bad tracks URL")
        }
        let json = try await getJSON(url: url, token: token)
        guard let root = json as? [String: Any],
              let items = root["items"] as? [[String: Any]] else {
            throw PlaylistError.parsingFailed("tracks response is not an object")
        }
        return TracksPage(total: (root["total"] as? NSNumber)?.intValue ?? items.count, items: items)
    }

    /// The embed page HTML for a playlist id. Non-2xx means the
    /// list is not readable (private / deleted) and surfaces as
    /// `.invalidInput`.
    private func embedPageHTML(playlistId: String) async throws -> String {
        guard let url = URL(string: Self.embedPageBase + playlistId) else {
            throw PlaylistError.invalidInput(playlistId)
        }
        var request = URLRequest(url: url)
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.fetchData(for: request)
        } catch {
            throw PlaylistError.networkFailure(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw PlaylistError.invalidInput(playlistId)
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Authenticated Web API GET with JSON parsing. A 429 waits out
    /// Retry-After (capped at 120 s) and retries once; 401/403/404
    /// mean the list needs login and surface as `.invalidInput`.
    private func getJSON(url: URL, token: String) async throws -> Any {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        return try await getJSON(request: request, isRetry: false)
    }

    private func getJSON(request: URLRequest, isRetry: Bool) async throws -> Any {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.fetchData(for: request)
        } catch {
            throw PlaylistError.networkFailure(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw PlaylistError.networkFailure("No HTTP response")
        }
        switch http.statusCode {
        case 200..<300:
            do {
                return try JSONSerialization.jsonObject(with: data)
            } catch {
                throw PlaylistError.parsingFailed(error.localizedDescription)
            }
        case 401, 403, 404:
            throw PlaylistError.invalidInput("spotify playlist not accessible")
        case 429:
            if !isRetry {
                let wait = retryAfterSeconds(from: http) ?? 5
                try await Task.sleep(nanoseconds: UInt64(min(wait, 120)) * 1_000_000_000)
                return try await getJSON(request: request, isRetry: true)
            }
            throw PlaylistError.networkFailure("Spotify rate limited (429)")
        default:
            throw PlaylistError.httpStatus(http.statusCode)
        }
    }

    /// `Retry-After` header value in seconds, if it parses.
    private func retryAfterSeconds(from http: HTTPURLResponse) -> Int? {
        guard let value = http.value(forHTTPHeaderField: "Retry-After") else { return nil }
        return Int(value.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
