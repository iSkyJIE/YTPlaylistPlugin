import Foundation
import XCTest
@testable import AlohaCore

// Spotify parsing: embed token extraction, track mapping, input
// parsing, and the InnerTube search-result picker (pure, no network).
//
// All ids/URLs here are synthetic (example.invalid, TEST ids) —
// no real playlist or track is referenced.
final class SpotifyParsingTests: XCTestCase {

    // MARK: - Embed token extraction

    private var nextDataPage: String {
        """
        <html><head><script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"state":{"settings":{"session":{"accessToken":"TESTTOKEN123"}}}}}}</script></head></html>
        """
    }

    func testExtractAccessTokenFromNextData() {
        XCTAssertEqual(SpotifyClient.extractAccessToken(from: nextDataPage), "TESTTOKEN123")
    }

    func testExtractAccessTokenFallbackRegex() {
        let page = "<html>{\"something\":1,\"accessToken\":\"FALLBACKTOKEN\"}</html>"
        XCTAssertEqual(SpotifyClient.extractAccessToken(from: page), "FALLBACKTOKEN")
    }

    func testExtractAccessTokenMissingReturnsNil() {
        XCTAssertNil(SpotifyClient.extractAccessToken(from: "<html><body>no token here</body></html>"))
        XCTAssertNil(SpotifyClient.extractAccessToken(from: ""))
    }

    // MARK: - Embed page parsing

    private var embedPageHTML: String {
        """
        <html><head><script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"state":{"settings":{"session":{"accessToken":"TESTTOKEN123"}},"data":{"entity":{"name":"Test Playlist","trackList":[{"uri":"spotify:track:TESTTRACKID0000000001","title":"Test Song","subtitle":"Artist A, Artist B","duration":183000},{"uri":"spotify:track:TESTTRACKID0000000002","title":"Second Song","subtitle":"Solo Artist","duration":120000},{"uri":"spotify:track:TESTTRACKID0000000001","title":"Test Song (again)","subtitle":"Artist A","duration":183000}]}}}}}}</script></head></html>
        """
    }

    func testParseEmbedPage() {
        let parsed = SpotifyClient.parseEmbedPage(embedPageHTML)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.name, "Test Playlist")
        XCTAssertEqual(parsed?.token, "TESTTOKEN123")
        XCTAssertEqual(parsed?.tracks.count, 2)  // duplicate track id kept once
        XCTAssertEqual(parsed?.tracks[0].videoId, "TESTTRACKID0000000001")
        XCTAssertEqual(parsed?.tracks[0].title, "Test Song")
        XCTAssertEqual(parsed?.tracks[0].artist, "Artist A, Artist B")
        XCTAssertEqual(parsed?.tracks[0].durationSeconds ?? 0, 183, accuracy: 0.001)
        XCTAssertEqual(parsed?.tracks[0].effectiveSource, .spotify)
        XCTAssertNil(parsed?.tracks[0].coverURLString)  // embed list has no covers
        XCTAssertEqual(parsed?.tracks[1].videoId, "TESTTRACKID0000000002")
    }

    func testParseEmbedPageMissingEntityReturnsNil() {
        XCTAssertNil(SpotifyClient.parseEmbedPage("<html><body>no data</body></html>"))
        XCTAssertNil(SpotifyClient.parseEmbedPage(""))
    }

    func testAppendEmbedTracksSkipsBadItems() {
        let items: [[String: Any]] = [
            ["uri": "spotify:track:TESTTRACKID0000000001", "title": "Good", "subtitle": "A", "duration": 60000],
            ["uri": "spotify:episode:TESTEPISODE00000001", "title": "Podcast", "subtitle": "B", "duration": 60000],  // not a track
            ["uri": "spotify:track:TESTTRACKID0000000002", "title": "", "subtitle": "C", "duration": 60000],  // no title
            ["title": "No URI", "subtitle": "D", "duration": 60000],  // no uri
        ]
        var tracks: [PlaylistTrack] = []
        var seen = Set<String>()
        SpotifyClient.appendEmbedTracks(from: items, into: &tracks, seen: &seen)
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].videoId, "TESTTRACKID0000000001")
    }

    // MARK: - Track mapping

    func testAppendTracksMapsFieldsAndDedupes() {
        let items: [[String: Any]] = [
            ["track": [
                "id": "TESTTRACKID0000000001",
                "name": "Test Song",
                "artists": [["name": "Artist A"], ["name": "Artist B"]],
                "duration_ms": 183000,
                "album": ["name": "Test Album", "images": [["url": "https://example.invalid/cover.jpg"]]],
            ]],
            ["track": NSNull()],  // removed track: skipped
            ["track": ["id": "TESTTRACKID0000000001", "name": "Test Song (again)"]],  // duplicate: skipped
            ["track": ["id": "TESTTRACKID0000000002", "name": "No Artist Song", "artists": [], "duration_ms": 120000, "album": ["images": []]]],
        ]
        var tracks: [PlaylistTrack] = []
        var seen = Set<String>()
        SpotifyClient.appendTracks(from: items, into: &tracks, seen: &seen)
        XCTAssertEqual(tracks.count, 2)
        XCTAssertEqual(tracks[0].videoId, "TESTTRACKID0000000001")
        XCTAssertEqual(tracks[0].title, "Test Song")
        XCTAssertEqual(tracks[0].artist, "Artist A, Artist B")
        XCTAssertEqual(tracks[0].durationSeconds ?? 0, 183, accuracy: 0.001)
        XCTAssertEqual(tracks[0].coverURLString, "https://example.invalid/cover.jpg")
        XCTAssertEqual(tracks[0].effectiveSource, .spotify)
        XCTAssertEqual(tracks[1].videoId, "TESTTRACKID0000000002")
        XCTAssertNil(tracks[1].artist)
        XCTAssertNil(tracks[1].coverURLString)
    }

    // MARK: - Input parsing

    private let spotifyID = "Ab3dEf6hIjKlMnOpQrStUv"  // synthetic 22-char base62 id

    func testParseSpotifyForms() {
        XCTAssertEqual(
            PlaylistURLParser.parse(input: "https://open.spotify.com/playlist/\(spotifyID)?si=xyz")?.source, .spotify)
        XCTAssertEqual(
            PlaylistURLParser.parse(input: "https://open.spotify.com/playlist/\(spotifyID)?si=xyz")?.id, spotifyID)
        XCTAssertEqual(
            PlaylistURLParser.parse(input: "spotify:playlist:\(spotifyID)")?.source, .spotify)
        XCTAssertEqual(
            PlaylistURLParser.parse(input: spotifyID)?.source, .spotify)
        XCTAssertEqual(PlaylistURLParser.parse(input: spotifyID)?.id, spotifyID)
    }

    func testParseYouTubeFormsStillWork() {
        XCTAssertEqual(
            PlaylistURLParser.parse(input: "https://www.youtube.com/playlist?list=PLTEST1234567890")?.source, .youtube)
        XCTAssertEqual(
            PlaylistURLParser.parse(input: "https://www.youtube.com/playlist?list=PLTEST1234567890")?.id, "PLTEST1234567890")
        XCTAssertEqual(
            PlaylistURLParser.parse(input: "PLTEST1234567890")?.source, .youtube)
    }

    func testParseRejectsGarbage() {
        XCTAssertNil(PlaylistURLParser.parse(input: "not a playlist"))
        XCTAssertNil(PlaylistURLParser.parse(input: "dQw4w9WgXcQ"))  // bare 11-char video id
        XCTAssertNil(PlaylistURLParser.parse(input: "spotify:playlist:tooshort"))
        XCTAssertNil(PlaylistURLParser.parse(input: "https://open.spotify.com/playlist/notanid"))
        XCTAssertNil(PlaylistURLParser.parse(input: ""))
    }

    // MARK: - Search-result picker

    // Real live WEB shape (verified 2026-12-11): the section list
    // nests under twoColumnSearchResultsRenderer.primaryContents.
    private var searchJSON: [String: Any] {
        [
            "contents": [
                "twoColumnSearchResultsRenderer": [
                    "primaryContents": [
                        "sectionListRenderer": [
                            "contents": [
                                [
                                    "itemSectionRenderer": [
                                        "contents": [
                                            ["channelRenderer": ["channelId": "UC123"]],
                                            ["playlistRenderer": ["playlistId": "PL123"]],
                                            ["videoRenderer": ["videoId": "TESTVIDEOID01", "title": ["runs": [["text": "Test Song"]]]]],
                                            ["videoRenderer": ["videoId": "TESTVIDEOID02"]],
                                        ]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]
    }

    func testFirstVideoIdSkipsNonVideoRenderers() {
        XCTAssertEqual(InnerTubeClient.firstVideoId(in: searchJSON), "TESTVIDEOID01")
    }

    func testFirstVideoIdEmptyReturnsNil() {
        XCTAssertNil(InnerTubeClient.firstVideoId(in: [:]))
        XCTAssertNil(InnerTubeClient.firstVideoId(in: ["contents": ["sectionListRenderer": ["contents": []]]]))
        XCTAssertNil(InnerTubeClient.firstVideoId(in: "not an object"))
    }

    func testVideoCandidatesParseTitleAndDuration() {
        let candidates = InnerTubeClient.videoCandidates(in: searchJSON)
        // Only the titled renderer parses; the untitled one is skipped.
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates[0].videoId, "TESTVIDEOID01")
        XCTAssertEqual(candidates[0].title, "Test Song")
        XCTAssertNil(candidates[0].durationSeconds)
    }

    func testVideoCandidatesParseDuration() {
        let json: [String: Any] = [
            "contents": [
                "twoColumnSearchResultsRenderer": [
                    "primaryContents": [
                        "sectionListRenderer": [
                            "contents": [
                                [
                                    "itemSectionRenderer": [
                                        "contents": [
                                            ["videoRenderer": ["videoId": "VIDEODUR0001", "title": ["simpleText": "Song"], "lengthText": ["simpleText": "3:45"], "longBylineText": ["runs": [["text": "Artist"]]]]],
                                        ]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]
        let candidates = InnerTubeClient.videoCandidates(in: json)
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates[0].durationSeconds, 225)
        XCTAssertEqual(candidates[0].artist, "Artist")
    }
}

// YouTube search-page results (1.0.138): playable filtering,
// music-shelf traversal, cover, dedup and cap. Fixture shape is
// the real live WEB search response (verified 2026-12-11:
// contents.twoColumnSearchResultsRenderer.primaryContents
// .sectionListRenderer; synthetic ids). The flat
// contents.sectionListRenderer fixture used before never occurs
// live and hid the zero-results bug (1.0.139).
final class YouTubeSearchParsingTests: XCTestCase {

    private func video(_ id: String, _ title: String, length: String? = "3:45",
                       extra: [String: Any] = [:]) -> [String: Any] {
        var renderer: [String: Any] = [
            "videoId": id,
            "title": ["runs": [["text": title]]],
            "longBylineText": ["runs": [["text": "Channel \(id)"]]],
            "thumbnail": ["thumbnails": [
                ["url": "https://example.invalid/\(id)-small.jpg", "width": 168],
                ["url": "https://example.invalid/\(id)-large.jpg", "width": 336],
            ]],
        ]
        if let length { renderer["lengthText"] = ["simpleText": length] }
        for (key, value) in extra { renderer[key] = value }
        return ["videoRenderer": renderer]
    }

    private func response(_ items: [[String: Any]]) -> [String: Any] {
        ["contents": ["twoColumnSearchResultsRenderer": ["primaryContents": [
            "sectionListRenderer": ["contents": [
                ["itemSectionRenderer": ["contents": items]],
                ["continuationItemRenderer": [:]],
            ]],
        ]]]]
    }

    func testLegacyFlatShapeStillParses() {
        let flat: [String: Any] = ["contents": ["sectionListRenderer": ["contents": [
            ["itemSectionRenderer": ["contents": [video("VID00000009", "Legacy Song")]]],
        ]]]]
        XCTAssertEqual(InnerTubeClient.searchResults(in: flat).map(\.videoId), ["VID00000009"])
        XCTAssertEqual(InnerTubeClient.videoCandidates(in: flat).map(\.videoId), ["VID00000009"])
    }

    func testPlayableResultsParseCoverArtistDuration() {
        let results = InnerTubeClient.searchResults(in: response([video("VID00000001", "Song One")]))
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].videoId, "VID00000001")
        XCTAssertEqual(results[0].title, "Song One")
        XCTAssertEqual(results[0].artist, "Channel VID00000001")
        XCTAssertEqual(results[0].durationSeconds, 225)
        XCTAssertEqual(results[0].coverURLString, "https://example.invalid/VID00000001-large.jpg")
        XCTAssertEqual(results[0].effectiveSource, .youtube)
    }

    func testLiveUpcomingShortsAndNonVideosDropped() {
        let items: [[String: Any]] = [
            video("VID00000002", "Live Now", length: nil,
                  extra: ["badges": [["metadataBadgeRenderer": ["style": "BADGE_STYLE_TYPE_LIVE_NOW"]]]]),
            video("VID00000003", "Premiere", length: nil,
                  extra: ["upcomingEventData": ["startTime": "1893456000"]]),
            video("VID00000004", "A Short", length: "0:42",
                  extra: ["thumbnailOverlays": [["thumbnailOverlayTimeStatusRenderer": ["style": "SHORTS"]]]]),
            ["channelRenderer": ["channelId": "UC123"]],
            ["playlistRenderer": ["playlistId": "PL123"]],
            ["reelShelfRenderer": ["items": []]],
            video("VID00000005", "Real Song"),
        ]
        let results = InnerTubeClient.searchResults(in: response(items))
        XCTAssertEqual(results.map(\.videoId), ["VID00000005"])
    }

    func testMusicShelfVideosIncludedInOrder() {
        let shelf: [String: Any] = ["shelfRenderer": [
            "title": ["simpleText": "Songs"],
            "content": ["verticalListRenderer": ["items": [
                video("VID00000006", "Shelf Song"),
                video("VID00000007", "Shelf Live", length: nil),
            ]]],
        ]]
        let results = InnerTubeClient.searchResults(
            in: response([video("VID00000008", "Main Video"), shelf]))
        XCTAssertEqual(results.map(\.videoId), ["VID00000008", "VID00000006"])
    }

    func testDedupAndCap() {
        var items = (0..<25).map { video(String(format: "VID%08d", $0), "Song \($0)") }
        items.insert(video("VID00000000", "Duplicate"), at: 3)
        let results = InnerTubeClient.searchResults(in: response(items))
        XCTAssertEqual(results.count, 20)
        XCTAssertEqual(Set(results.map(\.videoId)).count, 20)
        XCTAssertEqual(InnerTubeClient.searchResults(in: response(items), limit: 5).count, 5)
        XCTAssertTrue(InnerTubeClient.searchResults(in: [:]).isEmpty)
        XCTAssertTrue(InnerTubeClient.searchResults(in: "nope").isEmpty)
    }
}
