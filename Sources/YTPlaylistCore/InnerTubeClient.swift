import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - InnerTube client
//
// Direct YouTube access with no login, no cookies and no API key, in two
// halves that use different clients on purpose (verified live 2026-12-06,
// see docs/INNERTUBE-MAPPING.md):
//
//   * Listing a playlist:  POST youtubei/v1/browse, WEB client, keyless,
//     browseId "VL" + playlistId, 100 items per page, follow the trailing
//     continuation token. This half works with the plain WEB client.
//   * Playing one video:    POST youtubei/v1/player, VISIONOS 1.02 client
//     PLUS a visitorData fetched fresh from the youtube.com homepage.
//     Without visitorData the player call returns LOGIN_REQUIRED on every
//     video; with it, it returns direct audio URLs. The WEB client
//     instead returns UNPLAYABLE (PO-token-gated) and iOS/Android return
//     SABR-only responses with no direct URL at all, so neither is a
//     fallback here.
//
// Audio is HLS-first: the player response carries an HLS master
// playlist URL, and its default audio media playlist is what
// AVPlayer plays (it reports the correct duration). The progressive
// itag-140 file (audio/mp4, AAC ~130 kbps; itag 139 as its fallback)
// is only the fallback — those files often have an empty `stts`
// atom, so AVPlayer reports about twice the real duration and plays
// silence in the second half (FreeTube iOS, CLAUDE.md §7). When the
// fallback wins, the player layer clamps the timeline to the known
// true duration (see PlaybackTimeline). itag 251 (Opus/WebM) is
// never picked: AVPlayer cannot play it. Formats that only carry a
// signatureCipher are skipped, never deciphered.
//
// Video is a separate adaptive format (itag 134/135/136, video
// only); there is no muxed progressive format in these responses,
// so video + audio are combined in an AVMutableComposition at
// expand time.
//
// The response shape changed in late 2026: playlist items now arrive as
// `lockupViewModel` (contentType LOCKUP_CONTENT_TYPE_VIDEO), not
// `playlistVideoRenderer`. The parser handles the current shape first and
// keeps the legacy renderer shape as a fallback for older responses.
// The traversal mirrors yt-dlp 2026.12.06
// (`yt_dlp/extractor/youtube/_tab.py`, `_extract_lockup_view_model` and
// the continuation handling) — same JSON paths, re-implemented in Swift.
//
// Pagination trap, verified live: the token in
// `sectionListRenderer.contents[1]` belongs to a DIFFERENT section
// (a "related playlists" shelf). The playlist continuation is the
// trailing `continuationItemViewModel` inside the SAME item list as the
// videos. Following the wrong token returns other playlists, not more
// tracks.

public final class InnerTubeClient: Sendable {
    public let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: Endpoints & clients (constants to bump from yt-dlp upstream)

    private static let browseEndpoint = URL(string: "https://www.youtube.com/youtubei/v1/browse")!
    private static let playerEndpoint = URL(string: "https://www.youtube.com/youtubei/v1/player")!
    private static let searchEndpoint = URL(string: "https://www.youtube.com/youtubei/v1/search")!
    private static let homepageURL = URL(string: "https://www.youtube.com/")!

    /// WEB client version for /browse. Bump from
    /// yt-dlp `yt_dlp/extractor/youtube/_base.py` when YouTube rejects it.
    private static let webClientVersion = "2.20260708.00.00"
    /// VISIONOS client for /player — the only client that still returns
    /// direct audio URLs without a PO token (verified 2026-12-06).
    private static let visionOSClientVersion = "1.02"
    private static let visionOSUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    /// Hard stop on pagination: 100 pages x 100 tracks. A list longer
    /// than this is reported as incomplete rather than fetched forever.
    private static let maxBrowsePages = 100

    private let visitorDataCache = VisitorDataCache()

    // MARK: - Playlist listing

    /// Fetch a whole public playlist: title, declared count and every
    /// playable track, in playlist order. Throws `.notAccessible` when
    /// the list needs login (private / unlisted / deleted).
    public func fetchPlaylist(playlistId: String, sourceInput: String) async throws -> SavedPlaylist {
        let first = try await postJSON(url: Self.browseEndpoint, body: [
            "context": ["client": [
                "clientName": "WEB",
                "clientVersion": Self.webClientVersion,
            ]],
            "browseId": "VL" + playlistId,
        ])
        guard let root = first as? [String: Any] else {
            throw PlaylistError.parsingFailed("browse response is not an object")
        }
        if let error = Self.browseErrorMessage(in: root) {
            throw PlaylistError.notAccessible(error)
        }

        let title = Self.playlistTitle(in: root) ?? playlistId
        let declaredTotal = Self.declaredTotalCount(in: root)
        var tracks: [PlaylistTrack] = []
        var seenVideoIds = Set<String>()
        var isComplete = true

        let pageItems = Self.firstPageItems(in: root)
        var continuation = Self.continuationToken(in: pageItems)
        Self.appendTracks(from: pageItems, into: &tracks, seen: &seenVideoIds)

        var pages = 1
        while let token = continuation, pages < Self.maxBrowsePages {
            pages += 1
            let page = try await postJSON(url: Self.browseEndpoint, body: [
                "context": ["client": [
                    "clientName": "WEB",
                    "clientVersion": Self.webClientVersion,
                ]],
                "continuation": token,
            ])
            guard let pageRoot = page as? [String: Any] else {
                throw PlaylistError.parsingFailed("continuation response is not an object")
            }
            let items = Self.continuationItems(in: pageRoot)
            continuation = Self.continuationToken(in: items)
            Self.appendTracks(from: items, into: &tracks, seen: &seenVideoIds)
        }
        if continuation != nil { isComplete = false }

        if tracks.isEmpty {
            throw PlaylistError.noTracks
        }
        return SavedPlaylist(
            playlistId: playlistId,
            title: title,
            sourceInput: sourceInput,
            declaredTotalCount: declaredTotal,
            isComplete: isComplete,
            tracks: tracks
        )
    }

    // MARK: - Media resolution (play time only)

    /// Resolve everything one track needs, fresh at play time: the
    /// audio source (HLS first, progressive itag 140/139 fallback),
    /// the progressive audio URL (for the video composition — an HLS
    /// playlist cannot go into a composition), the video URL, and
    /// the true length. Never store the returned URLs: they expire
    /// in ~6 hours and are bound to the resolving IP.
    public func resolveMedia(videoId: String, preferHighQuality: Bool = true) async throws -> ResolvedMedia {
        // VisitorData is required for the visionOS player call (without
        // it every video comes back LOGIN_REQUIRED), so fetch it before
        // the first attempt instead of wasting one attempt to learn that.
        var visitorData = await visitorDataCache.cached()
        if visitorData == nil {
            visitorData = try await visitorDataCache.refresh(session: session)
        }
        if let media = try await resolveMediaAttempt(videoId: videoId, visitorData: visitorData, isRetry: false, preferHighQuality: preferHighQuality) {
            return media
        }
        // Stale visitorData: exactly one refresh and one retry.
        let fresh = try await visitorDataCache.refresh(session: session)
        if let media = try await resolveMediaAttempt(videoId: videoId, visitorData: fresh, isRetry: true, preferHighQuality: preferHighQuality) {
            return media
        }
        throw PlaylistError.noAudioFormat
    }

    /// Resolve a fresh audio URL for one video (HLS playlist or
    /// progressive itag 140/139). Thin wrapper over `resolveMedia`
    /// for callers that only need the audio URL.
    public func resolveAudioURL(videoId: String, preferHighQuality: Bool = true) async throws -> URL {
        try await resolveMedia(videoId: videoId, preferHighQuality: preferHighQuality).audio.url
    }

    /// One player attempt. Returns `nil` (instead of throwing) when
    /// the failure is a stale visitorData, so the caller can retry
    /// once with a fresh value. A LOGIN_REQUIRED on the retry is a
    /// real login gate and throws. Also returns `nil` when the
    /// response has no playable audio at all — the caller retries
    /// once, then throws `.noAudioFormat`.
    private func resolveMediaAttempt(videoId: String, visitorData: String?, isRetry: Bool, preferHighQuality: Bool = true) async throws -> ResolvedMedia? {
        guard let root = try await playerResponse(videoId: videoId, visitorData: visitorData, isRetry: isRetry) else {
            return nil
        }
        let streaming = (root["streamingData"] as? [String: Any]) ?? [:]
        let formats = (streaming["adaptiveFormats"] as? [[String: Any]] ?? [])
            + (streaming["formats"] as? [[String: Any]] ?? [])
        let progressive = Self.selectProgressiveAudioURL(from: formats)
        let trueDuration = Self.lengthSeconds(in: root)
        // The HLS master itself, kept for the video player: it
        // carries H.264 video variants plus AAC audio, so AVPlayer
        // plays it directly (verified live 2026-12-07). Captured
        // independently of the audio-rendition fetch below — the
        // master stays usable for video even when the audio
        // playlist fetch fails and audio falls back to progressive.
        let hlsMasterURL = (streaming["hlsManifestUrl"] as? String).flatMap(URL.init(string:))

        // HLS first: the master playlist's default audio rendition.
        // The master fetch failing (or no HLS URL in the response)
        // falls through to the progressive file — never a throw here.
        var audio: AudioSource?
        if let manifestURL = hlsMasterURL,
           let playlistURL = await hlsAudioURL(from: manifestURL, preferHighQuality: preferHighQuality) {
            audio = .hls(playlistURL)
        }
        if audio == nil, let prog = progressive {
            audio = .progressive(prog.url, itag: prog.itag)
        }
        guard let audio else { return nil }
        return ResolvedMedia(
            audio: audio,
            progressiveAudioURL: progressive?.url,
            hlsMasterURL: hlsMasterURL,
            trueDurationSeconds: trueDuration
        )
    }

    /// Fetch an HLS master playlist and pick its default audio media
    /// playlist. Returns `nil` on any failure (network, non-2xx, no
    /// audio rendition) — the caller falls back to the progressive
    /// file instead of failing the track.
    private func hlsAudioURL(from manifestURL: URL, preferHighQuality: Bool = true) async -> URL? {
        var request = URLRequest(url: manifestURL)
        request.setValue(Self.visionOSUserAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.fetchData(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return Self.parseHLSMaster(String(decoding: data, as: UTF8.self), baseURL: manifestURL, preferHighQuality: preferHighQuality)
        } catch {
            return nil
        }
    }

    /// One player call. Returns the response object, or `nil` when
    /// the failure is a stale visitorData (LOGIN_REQUIRED on the
    /// first attempt). A LOGIN_REQUIRED on the retry is a real
    /// login gate and throws.
    private func playerResponse(videoId: String, visitorData: String?, isRetry: Bool) async throws -> [String: Any]? {
        var client: [String: Any] = [
            "clientName": "VISIONOS",
            "clientVersion": Self.visionOSClientVersion,
            "deviceMake": "Apple",
            "deviceModel": "RealityDevice17,1",
            "userAgent": Self.visionOSUserAgent,
            "osName": "visionOS",
            "osVersion": "26.5.23O471",
            "hl": "en",
            "timeZone": "UTC",
            "utcOffsetMinutes": 0,
        ]
        if let visitorData { client["visitorData"] = visitorData }

        var headers: [String: String] = [
            "Content-Type": "application/json",
            "X-YouTube-Client-Name": "101",
            "X-YouTube-Client-Version": Self.visionOSClientVersion,
            "Origin": "https://www.youtube.com",
            "User-Agent": Self.visionOSUserAgent,
        ]
        if let visitorData { headers["X-Goog-Visitor-Id"] = visitorData }

        let response = try await postJSON(
            url: Self.playerEndpoint,
            body: [
                "context": ["client": client],
                "videoId": videoId,
                "playbackContext": ["contentPlaybackContext": [
                    "vis": 0, "splay": false, "autoCaptionsDefaultOn": false,
                    "autonavState": "STATE_NONE",
                    "html5Preference": "HTML5_PREF_WANTS", "lact": 0,
                ]],
                "racyCheckOk": false,
                "contentCheckOk": false,
            ],
            headers: headers
        )
        guard let root = response as? [String: Any] else {
            throw PlaylistError.parsingFailed("player response is not an object")
        }
        let status = (root["playabilityStatus"] as? [String: Any])?["status"] as? String
        if status == "LOGIN_REQUIRED" {
            // Stale or missing visitorData (bot check). On the first
            // attempt the caller retries once with a fresh value; on the
            // retry it is a real bot-check on this IP — classify it as
            // such instead of a generic playability failure so CI logs
            // (and the UI) show the true cause.
            if isRetry {
                throw PlaylistError.botCheck
            }
            return nil
        }
        guard status == "OK" else {
            let reason = (root["playabilityStatus"] as? [String: Any])?["reason"] as? String ?? status ?? "unknown"
            throw PlaylistError.playability(reason)
        }
        return root
    }

    // MARK: - Search (Spotify matching + search page)

    /// Match a track to YouTube: the first video result for
    /// "<title> <artist>". Used for Spotify tracks, which carry no
    /// YouTube videoId of their own. WEB client, keyless, with the
    /// same visitorData the player call uses. Returns `nil` when
    /// nothing matches. A bot-check retries once with fresh
    /// visitorData; a persistent bot-check throws `.botCheck` and
    /// the caller skips the track like any unresolvable one.
    public func searchVideo(query: String) async throws -> String? {
        let candidates = try await searchVideoCandidates(query: query)
        return candidates.first?.videoId
    }

    /// The video results of a search, as tracks (video id, title,
    /// channel, duration): the Spotify→YouTube match (1.0.42)
    /// verifies these against the Spotify track with
    /// `MusicMatching.sameRecording` instead of trusting the
    /// first result blind. Same request + bot-check retry as
    /// `searchVideo` — that method now just takes the first
    /// candidate.
    public func searchVideoCandidates(query: String) async throws -> [PlaylistTrack] {
        let response = try await searchResponse(query: query)
        return Self.videoCandidates(in: response)
    }

    /// Playable YouTube results for the search page (1.0.138, Jack):
    /// videos and songs in one list — the WEB search response does
    /// not label a result as a song vs a video (a music shelf, when
    /// present, holds plain `videoRenderer`s like the main list), so
    /// there is one YouTube section, not two. Live, upcoming and
    /// Shorts results are dropped (not playable as tracks), as are
    /// channels/playlists/shelves themselves. Capped at 20, the
    /// catalogs' page size. Same request + bot-check retry as
    /// `searchVideoCandidates`.
    public func searchTracks(query: String, limit: Int = 20) async throws -> [PlaylistTrack] {
        let response = try await searchResponse(query: query)
        return Self.searchResults(in: response, limit: limit)
    }

    private func searchResponse(query: String) async throws -> Any {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }
        var visitorData = await visitorDataCache.cached()
        if visitorData == nil {
            visitorData = try await visitorDataCache.refresh(session: session)
        }
        do {
            return try await searchAttempt(query: trimmed, visitorData: visitorData)
        } catch let error as PlaylistError where error == .botCheck {
            let fresh = try await visitorDataCache.refresh(session: session)
            return try await searchAttempt(query: trimmed, visitorData: fresh)
        }
    }

    private func searchAttempt(query: String, visitorData: String?) async throws -> Any {
        var client: [String: Any] = [
            "clientName": "WEB",
            "clientVersion": Self.webClientVersion,
            "hl": "en",
            "gl": "US",
        ]
        if let visitorData { client["visitorData"] = visitorData }
        var headers: [String: String] = ["Content-Type": "application/json"]
        if let visitorData { headers["X-Goog-Visitor-Id"] = visitorData }
        return try await postJSON(
            url: Self.searchEndpoint,
            body: ["context": ["client": client], "query": query],
            headers: headers
        )
    }

    /// The `sectionListRenderer.contents` of a search response.
    /// Live WEB responses (verified 2026-12-11, three queries)
    /// nest it under
    /// `contents.twoColumnSearchResultsRenderer.primaryContents`;
    /// the flatter `contents.sectionListRenderer` shape the code
    /// originally read does not occur there, so every search
    /// parsed to zero results (Jack: no YouTube section on
    /// device, 1.0.138). Both shapes are accepted.
    static func searchSections(in root: [String: Any]) -> [[String: Any]] {
        let contents = root["contents"] as? [String: Any]
        let primary = ((contents?["twoColumnSearchResultsRenderer"] as? [String: Any])?["primaryContents"] as? [String: Any])
        let sectionList = (primary?["sectionListRenderer"] as? [String: Any])
            ?? (contents?["sectionListRenderer"] as? [String: Any])
        return (sectionList?["contents"] as? [[String: Any]]) ?? []
    }

    /// Every `videoRenderer` in a search response, in order
    /// (first 10): title + channel + duration, as tracks.
    /// Pure, so tests can cover it without network.
    static func videoCandidates(in root: Any) -> [PlaylistTrack] {
        guard let root = root as? [String: Any] else { return [] }
        var out: [PlaylistTrack] = []
        let sections = searchSections(in: root)
        for section in sections {
            if let items = (section["itemSectionRenderer"] as? [String: Any])?["contents"] as? [[String: Any]] {
                for item in items {
                    if let renderer = item["videoRenderer"] as? [String: Any],
                       let track = Self.parseSearchRenderer(renderer) {
                        out.append(track)
                        if out.count >= 10 { return out }
                    }
                }
            }
        }
        return out
    }

    /// Playable search results in response order (1.0.138): the
    /// main list's `videoRenderer`s plus any music shelf's (a
    /// `shelfRenderer` wrapping a vertical list of the same
    /// renderers — YouTube does not mark which are songs), and the
    /// newer `lockupViewModel` shape when it appears. Live /
    /// upcoming / Shorts are dropped, duplicates once, capped at
    /// `limit`. Pure, so tests can cover it without network.
    static func searchResults(in root: Any, limit: Int = 20) -> [PlaylistTrack] {
        guard let root = root as? [String: Any], limit > 0 else { return [] }
        var out: [PlaylistTrack] = []
        var seen = Set<String>()
        func take(_ track: PlaylistTrack?) {
            guard let track, track.durationSeconds != nil,
                  seen.insert(track.videoId).inserted else { return }
            out.append(track)
        }
        let sections = searchSections(in: root)
        for section in sections {
            if let items = (section["itemSectionRenderer"] as? [String: Any])?["contents"] as? [[String: Any]] {
                for item in items {
                    if out.count >= limit { return out }
                    if let renderer = item["videoRenderer"] as? [String: Any] {
                        if Self.isPlayableSearchRenderer(renderer) {
                            take(Self.parseSearchRenderer(renderer))
                        }
                    } else if let shelf = item["shelfRenderer"] as? [String: Any] {
                        for renderer in Self.shelfVideoRenderers(shelf) {
                            if out.count >= limit { return out }
                            if Self.isPlayableSearchRenderer(renderer) {
                                take(Self.parseSearchRenderer(renderer))
                            }
                        }
                    } else if item["lockupViewModel"] != nil {
                        take(Self.parseTrack(from: item))
                    }
                }
            }
        }
        return out
    }

    /// The `videoRenderer`s inside a search shelf (music shelf):
    /// `content.verticalListRenderer.items`, or the expanded
    /// shelf's contents in the older shape.
    private static func shelfVideoRenderers(_ shelf: [String: Any]) -> [[String: Any]] {
        let content = shelf["content"] as? [String: Any]
        let items = ((content?["verticalListRenderer"] as? [String: Any])?["items"] as? [[String: Any]])
            ?? ((content?["expandedShelfContentsRenderer"] as? [String: Any])?["items"] as? [[String: Any]])
            ?? []
        return items.compactMap { $0["videoRenderer"] as? [String: Any] }
    }

    /// Whether a search `videoRenderer` is a playable track: it
    /// has a length, is not live/upcoming (no length, a LIVE badge,
    /// an upcoming-event block, or a LIVE/UPCOMING time-status
    /// overlay) and is not a Short (SHORTS time-status overlay;
    /// plain Shorts also arrive as reel/lockup items, which the
    /// caller never takes).
    static func isPlayableSearchRenderer(_ renderer: [String: Any]) -> Bool {
        if renderer["upcomingEventData"] != nil { return false }
        guard parseDurationText((renderer["lengthText"] as? [String: Any])?["simpleText"] as? String) != nil else {
            return false
        }
        if let badges = renderer["badges"] as? [[String: Any]] {
            for badge in badges {
                let style = (badge["metadataBadgeRenderer"] as? [String: Any])?["style"] as? String ?? ""
                if style.contains("LIVE") { return false }
            }
        }
        if let overlays = renderer["thumbnailOverlays"] as? [[String: Any]] {
            for overlay in overlays {
                let style = (overlay["thumbnailOverlayTimeStatusRenderer"] as? [String: Any])?["style"] as? String ?? ""
                if style == "LIVE" || style == "UPCOMING" || style == "SHORTS" { return false }
            }
        }
        return true
    }

    /// One search `videoRenderer` as a track: title, channel
    /// (`longBylineText`, else `shortBylineText`), duration
    /// (`lengthText`, nil for live/upcoming), cover (largest
    /// thumbnail source).
    static func parseSearchRenderer(_ renderer: [String: Any]) -> PlaylistTrack? {
        guard let videoId = renderer["videoId"] as? String, !videoId.isEmpty else { return nil }
        guard let title = runsText((renderer["title"] as? [String: Any])), !title.isEmpty else { return nil }
        let artist = runsText((renderer["longBylineText"] as? [String: Any]))
            ?? runsText((renderer["shortBylineText"] as? [String: Any]))
        let duration = parseDurationText((renderer["lengthText"] as? [String: Any])?["simpleText"] as? String)
        let thumbnails = (renderer["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
        let cover = thumbnails?.compactMap { $0["url"] as? String }.last
        return PlaylistTrack(videoId: videoId, title: title, artist: artist, durationSeconds: duration, coverURLString: cover)
    }

    /// The first video result of a search response: the structured
    /// path (searchSections -> itemSectionRenderer -> contents ->
    /// videoRenderer), with a document-order scan as
    /// fallback for reshaped responses. Skips channels, playlists,
    /// shelves and did-you-mean renderers — only `videoRenderer`
    /// counts. Pure, so tests can cover it without network.
    static func firstVideoId(in root: Any) -> String? {
        guard let root = root as? [String: Any] else { return nil }
        let sections = searchSections(in: root)
        for section in sections {
            if let items = (section["itemSectionRenderer"] as? [String: Any])?["contents"] as? [[String: Any]] {
                for item in items {
                    if let videoId = (item["videoRenderer"] as? [String: Any])?["videoId"] as? String,
                       !videoId.isEmpty {
                        return videoId
                    }
                }
            }
        }
        // Fallback: first videoRenderer anywhere in the response.
        return firstVideoIdDeep(in: root)
    }

    private static func firstVideoIdDeep(in value: Any) -> String? {
        if let dict = value as? [String: Any] {
            if let renderer = dict["videoRenderer"] as? [String: Any],
               let videoId = renderer["videoId"] as? String, !videoId.isEmpty {
                return videoId
            }
            for (_, child) in dict {
                if let found = firstVideoIdDeep(in: child) { return found }
            }
            return nil
        }
        if let array = value as? [Any] {
            for child in array {
                if let found = firstVideoIdDeep(in: child) { return found }
            }
        }
        return nil
    }

    // MARK: - Bot-check detection

    /// True when a raw response body is YouTube's bot-check page
    /// ("Sign in to confirm you're not a bot") rather than the JSON the
    /// endpoint normally returns. Pure function so tests can cover it
    /// without network. A normal InnerTube JSON body never contains
    /// this phrase, so there are no false positives on real responses.
    static func isBotCheckResponse(data: Data) -> Bool {
        String(decoding: data, as: UTF8.self)
            .contains("Sign in to confirm you're not a bot")
    }

    /// Classify an HTTP response from YouTube as a bot-check or not.
    /// Pure function so tests can cover it without network.
    /// - HTTP 403: YouTube's bot-check on datacenter IPs — the
    ///   player/browse endpoints answer 403 with no JSON body at all
    ///   (CI Build #11), so there is no playability body to inspect;
    ///   the status alone is the signal.
    /// - 2xx body containing the bot-check phrase — BOT_CHECK.
    /// - Anything else: nil; the caller applies its normal handling
    ///   (a non-2xx becomes `.httpStatus`, a 2xx gets JSON-parsed).
    static func botCheckError(statusCode: Int, data: Data) -> PlaylistError? {
        if statusCode == 403 { return .botCheck }
        if (200..<300).contains(statusCode) && isBotCheckResponse(data: data) { return .botCheck }
        return nil
    }

    // MARK: - visitorData

    /// Per-session random value (~452 chars) from the youtube.com
    /// homepage. No login, no cookies. Cached in memory only; fetched
    /// fresh when a player call comes back LOGIN_REQUIRED.
    private func fetchVisitorData() async throws -> String {
        var request = URLRequest(url: Self.homepageURL)
        request.setValue(Self.visionOSUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.fetchData(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw PlaylistError.networkFailure("homepage fetch failed")
        }
        let html = String(decoding: data, as: UTF8.self)
        guard let value = Self.extractVisitorData(from: html) else {
            throw PlaylistError.networkFailure("visitorData not found on homepage")
        }
        return value
    }

    /// `"visitorData":"..."` out of the homepage HTML. Pure function so
    /// tests can cover it without network.
    static func extractVisitorData(from html: String) -> String? {
        guard let range = html.range(of: "\"visitorData\"") else { return nil }
        let rest = html[range.upperBound...]
        guard let colon = rest.firstIndex(of: ":") else { return nil }
        let afterColon = rest[rest.index(after: colon)...].drop(while: { $0 == " " || $0 == "\"" })
        let end = afterColon.firstIndex(of: "\"") ?? afterColon.endIndex
        let value = String(afterColon[..<end])
        return value.isEmpty ? nil : value
    }

    // MARK: - POST helper

    private func postJSON(url: URL, body: [String: Any], headers: [String: String] = [:]) async throws -> Any {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } catch {
            throw PlaylistError.parsingFailed("cannot encode request: \(error.localizedDescription)")
        }
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.fetchData(for: request)
        } catch {
            throw PlaylistError.networkFailure(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw PlaylistError.networkFailure("No HTTP response")
        }
        // Bot-checks surface two ways: an HTTP 200 interstitial whose
        // HTML body carries the bot-check phrase, and (CI Build #11)
        // an HTTP 403 with no JSON body at all. Catch both here —
        // before the status guard / JSON parsing turn them into a
        // misleading "HTTP 403" or "parsing failed" — so the caller
        // (and CI) sees BOT_CHECK, the true cause, and retries once.
        if let botError = Self.botCheckError(statusCode: http.statusCode, data: data) {
            throw botError
        }
        guard (200..<300).contains(http.statusCode) else {
            throw PlaylistError.httpStatus(http.statusCode)
        }
        do {
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            throw PlaylistError.parsingFailed(error.localizedDescription)
        }
    }

    // MARK: - Browse parsing (pure functions, covered by tests)

    /// First-page item list: tabs[0] -> sectionListRenderer.contents[0]
    /// -> itemSectionRenderer.contents.
    static func firstPageItems(in root: [String: Any]) -> [[String: Any]] {
        let contents = (((root["contents"] as? [String: Any])?["twoColumnBrowseResultsRenderer"] as? [String: Any])?["tabs"] as? [[String: Any]])?
            .first?["tabRenderer"] as? [String: Any]
        let sections = ((contents?["content"] as? [String: Any])?["sectionListRenderer"] as? [String: Any])?["contents"] as? [[String: Any]]
        let first = sections?.first?["itemSectionRenderer"] as? [String: Any]
        return (first?["contents"] as? [[String: Any]]) ?? []
    }

    /// Continuation items on later pages:
    /// onResponseReceivedActions[].appendContinuationItemsAction
    /// .continuationItems — each entry is either a lockup directly or an
    /// itemSectionRenderer wrapping them (older shape).
    static func continuationItems(in root: [String: Any]) -> [[String: Any]] {
        let actions = root["onResponseReceivedActions"] as? [[String: Any]] ?? []
        for action in actions {
            if let items = (action["appendContinuationItemsAction"] as? [String: Any])?["continuationItems"] as? [[String: Any]] {
                // Older shape: a single itemSectionRenderer wraps the list.
                if items.count == 1, let wrapped = items[0]["itemSectionRenderer"] as? [String: Any],
                   let inner = wrapped["contents"] as? [[String: Any]] {
                    return inner
                }
                return items
            }
        }
        return []
    }

    /// Trailing continuation token of an item list, or `nil` when the
    /// list is complete. Only the token inside the SAME list as the
    /// videos is followed (see the pagination trap in the file header).
    static func continuationToken(in items: [[String: Any]]) -> String? {
        guard let last = items.last,
              let viewModel = last["continuationItemViewModel"] as? [String: Any],
              let command = (viewModel["continuationCommand"] as? [String: Any])?["innertubeCommand"] as? [String: Any],
              let continuation = command["continuationCommand"] as? [String: Any],
              let token = continuation["token"] as? String, !token.isEmpty else {
            return nil
        }
        return token
    }

    /// Playlist title: header.pageHeaderRenderer.pageTitle, falling back
    /// to the sidebar title runs.
    static func playlistTitle(in root: [String: Any]) -> String? {
        if let title = (root["header"] as? [String: Any])?["pageHeaderRenderer"] as? [String: Any],
           let pageTitle = title["pageTitle"] as? String, !pageTitle.isEmpty {
            return pageTitle
        }
        let items = ((root["sidebar"] as? [String: Any])?["playlistSidebarRenderer"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
        for item in items {
            if let info = item["playlistSidebarPrimaryInfoRenderer"] as? [String: Any],
               let title = runsText((info["title"] as? [String: Any])) {
                return title
            }
        }
        return nil
    }

    /// Declared track count from the sidebar stats ("1,051 videos").
    static func declaredTotalCount(in root: [String: Any]) -> Int? {
        let items = ((root["sidebar"] as? [String: Any])?["playlistSidebarRenderer"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
        for item in items {
            guard let info = item["playlistSidebarPrimaryInfoRenderer"] as? [String: Any],
                  let stats = info["stats"] as? [[String: Any]],
                  let first = stats.first,
                  let text = runsText(first) ?? (first["simpleText"] as? String) else { continue }
            let digits = text.filter { $0.isNumber }
            if let count = Int(digits) { return count }
        }
        return nil
    }

    /// Error text when the browse call fails for the list (private /
    /// unlisted / deleted). `nil` means no error was reported.
    static func browseErrorMessage(in root: [String: Any]) -> String? {
        // Top-level error object, or an alert banner.
        if let error = root["error"] as? [String: Any],
           let message = error["message"] as? String {
            return message
        }
        if let alerts = root["alerts"] as? [[String: Any]],
           let first = alerts.first,
           let renderer = first["alertRenderer"] as? [String: Any],
           let text = runsText((renderer["text"] as? [String: Any])) {
            return text
        }
        // A playlist page with no contents at all is not a public list.
        let items = firstPageItems(in: root)
        if items.isEmpty, playlistTitle(in: root) == nil {
            return "This playlist is unavailable (private, unlisted or deleted)"
        }
        return nil
    }

    /// Append the video tracks found in one item list, skipping
    /// non-video lockups (other playlists / podcasts / shows) and
    /// duplicates, preserving playlist order.
    static func appendTracks(from items: [[String: Any]], into tracks: inout [PlaylistTrack], seen: inout Set<String>) {
        for item in items {
            guard let track = parseTrack(from: item) else { continue }
            guard !seen.contains(track.videoId) else { continue }
            seen.insert(track.videoId)
            tracks.append(track)
        }
    }

    /// One item -> one track. Current `lockupViewModel` shape first,
    /// legacy `playlistVideoRenderer` shape as fallback.
    static func parseTrack(from item: [String: Any]) -> PlaylistTrack? {
        if let lockup = item["lockupViewModel"] as? [String: Any] {
            return parseLockup(lockup)
        }
        if let renderer = item["playlistVideoRenderer"] as? [String: Any] {
            return parseLegacyRenderer(renderer)
        }
        return nil
    }

    /// Current shape (verified 2026-12-06). yt-dlp equivalent:
    /// `_extract_lockup_view_model` for LOCKUP_CONTENT_TYPE_VIDEO.
    static func parseLockup(_ lockup: [String: Any]) -> PlaylistTrack? {
        guard (lockup["contentType"] as? String) == "LOCKUP_CONTENT_TYPE_VIDEO",
              let videoId = lockup["contentId"] as? String, !videoId.isEmpty else {
            return nil
        }
        let metadata = ((lockup["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any]) ?? [:]
        let title = (metadata["title"] as? [String: Any])?["content"] as? String
        guard let title, !title.isEmpty else { return nil }

        // Artist: the metadata row part that links to a channel
        // (commandRuns -> browseEndpoint). Falls back to the first row's
        // first part text when no part links anywhere.
        var artist: String?
        let contentMetadata = (metadata["metadata"] as? [String: Any])?["contentMetadataViewModel"] as? [String: Any]
        if let rows = contentMetadata?["metadataRows"] as? [[String: Any]] {
            outer: for row in rows {
                guard let parts = row["metadataParts"] as? [[String: Any]] else { continue }
                for part in parts where hasChannelLink(part) {
                    if let text = (part["text"] as? [String: Any])?["content"] as? String, !text.isEmpty {
                        artist = text
                        break outer
                    }
                }
            }
            if artist == nil,
               let firstRow = rows.first,
               let parts = firstRow["metadataParts"] as? [[String: Any]],
               let firstPart = parts.first,
               let text = (firstPart["text"] as? [String: Any])?["content"] as? String, !text.isEmpty {
                artist = text
            }
        }

        // Cover: largest thumbnail source.
        var cover: String?
        if let image = ((lockup["contentImage"] as? [String: Any])?["thumbnailViewModel"] as? [String: Any])?["image"] as? [String: Any],
           let sources = image["sources"] as? [[String: Any]] {
            cover = sources.compactMap { $0["url"] as? String }.last
        }

        // Duration: thumbnail overlay badge text ("3:36", "8:00:00").
        var duration: Double?
        if let overlays = ((lockup["contentImage"] as? [String: Any])?["thumbnailViewModel"] as? [String: Any])?["overlays"] as? [[String: Any]] {
            for overlay in overlays {
                for badge in badgeTexts(in: overlay) {
                    if let parsed = parseDurationText(badge) {
                        duration = parsed
                        break
                    }
                }
                if duration != nil { break }
            }
        }

        return PlaylistTrack(videoId: videoId, title: title, artist: artist, durationSeconds: duration, coverURLString: cover)
    }

    /// Legacy shape (older browse responses): playlistVideoRenderer.
    static func parseLegacyRenderer(_ renderer: [String: Any]) -> PlaylistTrack? {
        guard let videoId = renderer["videoId"] as? String, !videoId.isEmpty else { return nil }
        guard let title = runsText((renderer["title"] as? [String: Any])), !title.isEmpty else { return nil }
        let artist = runsText((renderer["shortBylineText"] as? [String: Any]))
        let duration = parseDurationText((renderer["lengthText"] as? [String: Any])?["simpleText"] as? String)
        var cover: String?
        if let thumbnails = (renderer["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]] {
            cover = thumbnails.compactMap { $0["url"] as? String }.last
        }
        return PlaylistTrack(videoId: videoId, title: title, artist: artist, durationSeconds: duration, coverURLString: cover)
    }

    // MARK: - JSON helpers

    /// Concatenated `runs[].text` of a Text object, or `simpleText`.
    static func runsText(_ textObject: [String: Any]?) -> String? {
        guard let textObject else { return nil }
        if let simple = textObject["simpleText"] as? String, !simple.isEmpty { return simple }
        if let runs = textObject["runs"] as? [[String: Any]] {
            let joined = runs.compactMap { $0["text"] as? String }.joined()
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    private static func hasChannelLink(_ part: [String: Any]) -> Bool {
        guard let text = part["text"] as? [String: Any],
              let runs = text["commandRuns"] as? [[String: Any]],
              let first = runs.first,
              let tap = first["onTap"] as? [String: Any],
              let command = tap["innertubeCommand"] as? [String: Any] else { return false }
        return command["browseEndpoint"] != nil
    }

    /// Badge texts from one thumbnail overlay, both overlay shapes
    /// (thumbnailBottomOverlayViewModel.badges and
    /// thumbnailOverlayBadgeViewModel.thumbnailBadges).
    static func badgeTexts(in overlay: [String: Any]) -> [String] {
        var texts: [String] = []
        if let badges = (overlay["thumbnailBottomOverlayViewModel"] as? [String: Any])?["badges"] as? [[String: Any]] {
            for badge in badges {
                if let text = (badge["thumbnailBadgeViewModel"] as? [String: Any])?["text"] as? String {
                    texts.append(text)
                }
            }
        }
        if let badges = (overlay["thumbnailOverlayBadgeViewModel"] as? [String: Any])?["thumbnailBadges"] as? [[String: Any]] {
            for badge in badges {
                if let text = (badge["thumbnailBadgeViewModel"] as? [String: Any])?["text"] as? String {
                    texts.append(text)
                }
            }
        }
        return texts
    }
}

// MARK: - visitorData cache (in-memory only)

private actor VisitorDataCache {
    private var cachedValue: String?

    func cached() -> String? { cachedValue }

    /// Fetch a fresh visitorData from the homepage and cache it.
    func refresh(session: URLSession) async throws -> String {
        var request = URLRequest(url: URL(string: "https://www.youtube.com/")!)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.fetchData(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw PlaylistError.networkFailure("homepage fetch failed")
        }
        // Same 403 bot-check shape as the InnerTube calls (CI Build
        // #11): a 403 here is YouTube challenging this IP, not a
        // broken homepage URL — classify it so the caller retries
        // instead of failing with a misleading network error.
        if let botError = InnerTubeClient.botCheckError(statusCode: http.statusCode, data: data) {
            throw botError
        }
        guard (200..<300).contains(http.statusCode) else {
            throw PlaylistError.networkFailure("homepage fetch failed")
        }
        let html = String(decoding: data, as: UTF8.self)
        guard let value = InnerTubeClient.extractVisitorData(from: html) else {
            throw PlaylistError.networkFailure("visitorData not found on homepage")
        }
        cachedValue = value
        return value
    }
}
