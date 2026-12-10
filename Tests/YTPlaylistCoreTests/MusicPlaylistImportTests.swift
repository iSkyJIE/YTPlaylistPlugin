import XCTest

@testable import AlohaCore

// Import Playlist (Wave 2C): links, typed lists, reader parsers,
// matching and the import session. Pure logic only — no live network;
// every fixture is inline, and no real playlist ID appears here
// (synthetic IDs contain TEST).

final class MusicPlaylistImportTests: XCTestCase {

    private func link(_ string: String) -> MusicPlaylistLink? {
        guard let url = URL(string: string) else { return nil }
        return MusicPlaylistLinks.parse(url)
    }

    // MARK: - Links

    func testNetEaseHashPlaylistLink() {
        let found = link("https://music.163.com/#/playlist?id=123456")
        XCTAssertEqual(found?.service, .netease)
        XCTAssertEqual(found?.id, "123456")
        XCTAssertEqual(found?.isShort, false)
    }

    func testNetEaseShortLinkIsShort() {
        let found = link("https://163cn.tv/abc123")
        XCTAssertEqual(found?.service, .netease)
        XCTAssertEqual(found?.id, "")
        XCTAssertEqual(found?.isShort, true)
    }

    func testNetEaseNonPlaylistLinkIsNil() {
        XCTAssertNil(link("https://music.163.com/#/song?id=1"))
    }

    func testQQPlaylistLink() {
        let found = link("https://y.qq.com/n/ryqq/playlist/123456")
        XCTAssertEqual(found?.service, .qq)
        XCTAssertEqual(found?.id, "123456")
    }

    func testQQTaogeLinkReadsDisstid() {
        let found = link("https://y.qq.com/n/ryqq/taoge?disstid=789")
        XCTAssertEqual(found?.service, .qq)
        XCTAssertEqual(found?.id, "789")
    }

    func testKugouCollectionLink() {
        let found = link("https://www.kugou.com/yy/collection_12_34_56_78.html")
        XCTAssertEqual(found?.service, .kugou)
        XCTAssertEqual(found?.id, "collection_12_34_56_78")
    }

    func testKugouEncodedIDLink() {
        let found = link("https://www.kugou.com/song/gcid_AbC123.html")
        XCTAssertEqual(found?.service, .kugou)
        XCTAssertEqual(found?.id, "gcid_AbC123")
    }

    func testKugouSpecialLink() {
        let found = link("https://www.kugou.com/yy/special/single/12345.html")
        XCTAssertEqual(found?.service, .kugou)
        XCTAssertEqual(found?.id, "special_12345")
    }

    func testKuwoShortLinkIsShort() {
        let found = link("https://t.kuwo.cn/abc")
        XCTAssertEqual(found?.service, .kuwo)
        XCTAssertEqual(found?.isShort, true)
    }

    func testKuwoPlaylistLink() {
        let found = link("https://www.kuwo.cn/playlist/123456")
        XCTAssertEqual(found?.service, .kuwo)
        XCTAssertEqual(found?.id, "123456")
    }

    func testMiguShortLinkIsShort() {
        let found = link("https://c.migu.cn/abc")
        XCTAssertEqual(found?.service, .migu)
        XCTAssertEqual(found?.isShort, true)
    }

    func testMiguPlaylistLink() {
        let found = link("https://music.migu.cn/v3/music/playlist/123456")
        XCTAssertEqual(found?.service, .migu)
        XCTAssertEqual(found?.id, "123456")
    }

    func testQishuiShortLinkIsShort() {
        let found = link("https://qishui.douyin.com/s/abc")
        XCTAssertEqual(found?.service, .qishui)
        XCTAssertEqual(found?.isShort, true)
    }

    func testQishuiPlaylistLink() {
        let found = link("https://qishui.douyin.com/playlist?playlist_id=12345")
        XCTAssertEqual(found?.service, .qishui)
        XCTAssertEqual(found?.id, "12345")
    }

    func testAppleMusicLinkKeepsStorefront() {
        let found = link("https://music.apple.com/cn/playlist/my-mix/pl.abc123def")
        XCTAssertEqual(found?.service, .appleMusic)
        XCTAssertEqual(found?.id, "pl.abc123def")
        XCTAssertEqual(found?.storefront, "cn")
    }

    func testSpotifyLink() {
        let found = link("https://open.spotify.com/playlist/1234567890abcdefghij")
        XCTAssertEqual(found?.service, .spotify)
        XCTAssertEqual(found?.id, "1234567890abcdefghij")
    }

    func testSpotifyURISchemeIsRewritten() {
        let found = MusicPlaylistLinks.find(in: "spotify:playlist:1234567890abcdefghij")
        XCTAssertEqual(found?.service, .spotify)
        XCTAssertEqual(found?.id, "1234567890abcdefghij")
    }

    func testYouTubeMusicListLink() {
        let found = link("https://music.youtube.com/playlist?list=PLTEST1234567890")
        XCTAssertEqual(found?.service, .youtube)
        XCTAssertEqual(found?.id, "PLTEST1234567890")
    }

    func testYouTubePrivateListsAreExcluded() {
        XCTAssertNil(link("https://www.youtube.com/playlist?list=LL"))
        XCTAssertNil(link("https://www.youtube.com/playlist?list=WL"))
        XCTAssertNil(link("https://www.youtube.com/watch?v=abc"))
    }

    func testUnrecognizedLinkIsNil() {
        XCTAssertNil(link("https://example.com/playlist/123"))
    }

    func testFindInShareText() {
        let found = MusicPlaylistLinks.find(in: "分享歌单《我的歌单》 https://163cn.tv/abc123 (@网易云音乐)")
        XCTAssertEqual(found?.service, .netease)
        XCTAssertEqual(found?.isShort, true)
    }

    func testHasLink() {
        XCTAssertFalse(MusicPlaylistLinks.hasLink("no link here"))
        XCTAssertTrue(MusicPlaylistLinks.hasLink("see https://example.com"))
    }

    func testServiceNames() {
        XCTAssertEqual(MusicPlaylistService.youtube.name, "YouTube Music")
        XCTAssertEqual(MusicPlaylistService.text.name, "Song List")
        XCTAssertEqual(MusicPlaylistService.netease.catalog, .netease)
        XCTAssertNil(MusicPlaylistService.youtube.catalog)
    }
}

extension MusicPlaylistImportTests {

    // MARK: - Typed lists

    func testDashLineIsUnordered() {
        let songs = MusicPlaylistText.songs(from: "晴天 - 周杰伦")
        XCTAssertEqual(songs.count, 1)
        XCTAssertEqual(songs[0].title, "晴天")
        XCTAssertEqual(songs[0].artists, ["周杰伦"])
        XCTAssertTrue(songs[0].unordered)
    }

    func testLatinTitleKeepsItsOwnDash() {
        let songs = MusicPlaylistText.songs(from: "Anti-Hero - Taylor Swift")
        XCTAssertEqual(songs[0].title, "Anti-Hero")
        XCTAssertEqual(songs[0].artists, ["Taylor Swift"])
    }

    func testTightDashInChineseLine() {
        let songs = MusicPlaylistText.songs(from: "晴天-周杰伦")
        XCTAssertEqual(songs[0].title, "晴天")
        XCTAssertEqual(songs[0].artists, ["周杰伦"])
    }

    func testNumberingAndTrailingLength() {
        let songs = MusicPlaylistText.songs(from: "1. 晴天 - 周杰伦 3:52")
        XCTAssertEqual(songs[0].title, "晴天")
        XCTAssertEqual(songs[0].artists, ["周杰伦"])
        XCTAssertEqual(songs[0].duration, 232)
    }

    func testTabColumns() {
        let songs = MusicPlaylistText.songs(from: "晴天\t周杰伦\tJay\t4:29")
        XCTAssertEqual(songs[0].title, "晴天")
        XCTAssertEqual(songs[0].artists, ["周杰伦"])
        XCTAssertEqual(songs[0].album, "Jay")
        XCTAssertEqual(songs[0].duration, 269)
    }

    func testTabHeaderRowIsSkipped() {
        XCTAssertTrue(MusicPlaylistText.songs(from: "标题\t歌手").isEmpty)
    }

    func testChineseTitleForm() {
        let songs = MusicPlaylistText.songs(from: "《晴天》周杰伦")
        XCTAssertEqual(songs[0].title, "晴天")
        XCTAssertEqual(songs[0].artists, ["周杰伦"])
    }

    func testByFallbackIsOrdered() {
        let songs = MusicPlaylistText.songs(from: "Shape of You by Ed Sheeran")
        XCTAssertEqual(songs[0].title, "Shape of You")
        XCTAssertEqual(songs[0].artists, ["Ed Sheeran"])
        XCTAssertFalse(songs[0].unordered)
    }

    func testBareTitleHasNoArtist() {
        let songs = MusicPlaylistText.songs(from: "晴天")
        XCTAssertEqual(songs[0].title, "晴天")
        XCTAssertEqual(songs[0].artists, [])
    }

    func testSemicolonLineSplits() {
        let songs = MusicPlaylistText.songs(from: "晴天 - 周杰伦; 稻香 - 周杰伦")
        XCTAssertEqual(songs.map(\.title), ["晴天", "稻香"])
        XCTAssertEqual(songs.map(\.id), [0, 1])
    }

    func testBlankAndLinkLinesAreSkipped() {
        let songs = MusicPlaylistText.songs(from: "\n晴天 - 周杰伦\nhttps://example.com\n\n稻香 - 周杰伦\n")
        XCTAssertEqual(songs.map(\.title), ["晴天", "稻香"])
    }

    func testSongsLimit() {
        let songs = MusicPlaylistText.songs(from: "A - B\nC - D\nE - F", limit: 2)
        XCTAssertEqual(songs.count, 2)
    }

    func testSplitArtists() {
        XCTAssertEqual(MusicPlaylistText.split("A & B"), ["A", "B"])
        XCTAssertEqual(MusicPlaylistText.split("A、B、C"), ["A", "B", "C"])
        XCTAssertEqual(MusicPlaylistText.split("A feat. B"), ["A", "B"])
        XCTAssertEqual(MusicPlaylistText.split("A ft. B"), ["A", "B"])
        XCTAssertEqual(MusicPlaylistText.split("A / B"), ["A", "B"])
        XCTAssertEqual(MusicPlaylistText.split("A x B"), ["A", "B"])
        XCTAssertEqual(MusicPlaylistText.split("周杰伦"), ["周杰伦"])
    }

    // MARK: - Lengths and embedded JSON

    func testSeconds() {
        XCTAssertEqual(MusicPlaylistReader.seconds("3:52"), 232)
        XCTAssertEqual(MusicPlaylistReader.seconds("1:02:03"), 3723)
        XCTAssertEqual(MusicPlaylistReader.seconds("00:04:30"), 270)
        XCTAssertNil(MusicPlaylistReader.seconds("abc"))
        XCTAssertNil(MusicPlaylistReader.seconds(""))
        XCTAssertNil(MusicPlaylistReader.seconds("0:00"))
        XCTAssertNil(MusicPlaylistReader.seconds(nil))
    }

    func testEmbeddedJSONFindsBracesAfterMarker() {
        let page =
            "<script>window.data = {\"a\": {\"b\": 1}, \"s\": \"\u{7D} not a brace\"};</script>"
        let json = MusicPlaylistReader.embeddedJSON(in: page, after: "window.data =")
        XCTAssertEqual(json?["a"] as? [String: Any] as? NSDictionary, ["b": 1] as NSDictionary)
        XCTAssertEqual(json?["s"] as? String, "\u{7D} not a brace")
    }

    func testEmbeddedJSONReturnsNilWithoutMarker() {
        XCTAssertNil(MusicPlaylistReader.embeddedJSON(in: "{\"a\": 1}", after: "nope"))
    }

    func testPlainTextStripsTagsAndEntities() {
        XCTAssertEqual(musicPlainText("<b>晴天</b>"), "晴天")
        XCTAssertEqual(musicPlainText("A &amp; B"), "A & B")
    }

    // MARK: - Models

    func testImportedPlaylistUnread() {
        let songs = [
            MusicImportSong(title: "A", artists: []), MusicImportSong(title: "B", artists: []),
        ]
        let playlist = MusicImportedPlaylist(service: .text, name: "", songs: songs, total: 5)
        XCTAssertEqual(playlist.unread, 3)
        XCTAssertEqual(MusicImportedPlaylist(service: .text, name: "", songs: songs).unread, 0)
    }

    func testImportSongFromCatalogTrackSplitsArtist() {
        let track = PlaylistTrack(
            videoId: "qq123", title: "晴天", artist: "周杰伦 & 方文山",
            durationSeconds: 269, source: PlaylistSource(rawValue: MusicPlatform.qq.rawValue),
            catalogIDs: [.qq: "qq123"])
        let song = MusicImportSong(track)
        XCTAssertEqual(song.title, "晴天")
        XCTAssertEqual(song.artists, ["周杰伦", "方文山"])
        XCTAssertEqual(song.duration, 269)
        XCTAssertEqual(song.track?.videoId, "qq123")
    }

    func testImportErrorsAreDistinct() {
        XCTAssertEqual(MusicPlaylistImportError.unrecognized, .unrecognized)
        XCTAssertNotEqual(MusicPlaylistImportError.notFound, .empty)
        XCTAssertNotEqual(MusicPlaylistImportError.failed("a"), .failed("b"))
    }
}

extension MusicPlaylistImportTests {

    // MARK: - Reader parsers (inline fixtures, no network)

    func testKugouSongsSplitArtistDashTitle() {
        let json: [String: Any] = [
            "data": [
                "info": [
                    [
                        "name": "周杰伦 - 晴天", "singerinfo": [["name": "周杰伦"]],
                        "albuminfo": ["name": "Jay"], "timelen": 269000,
                    ],
                    ["name": "稻香", "singerinfo": [["name": "周杰伦"]], "timelen": 223000],
                ]
            ]
        ]
        let songs = MusicPlaylistReader.kugouSongs(json)
        XCTAssertEqual(songs.count, 2)
        XCTAssertEqual(songs[0].title, "晴天")
        XCTAssertEqual(songs[0].artists, ["周杰伦"])
        XCTAssertEqual(songs[0].album, "Jay")
        XCTAssertEqual(songs[0].duration, 269)
        XCTAssertEqual(songs[1].title, "稻香")
        XCTAssertEqual(songs[1].duration, 223)
    }

    func testKugouImageAndID() {
        XCTAssertEqual(
            MusicPlaylistReader.kugouImage("http://imge.kugou.com/soft/collection/{size}/x.jpg")?
                .absoluteString,
            "https://imge.kugou.com/soft/collection/400/x.jpg")
        XCTAssertNil(MusicPlaylistReader.kugouImage(nil))
        XCTAssertEqual(
            MusicPlaylistReader.kugouID(inPage: "<a href=\"/collection_12_34_56_78.html\">"),
            "collection_12_34_56_78")
        XCTAssertNil(MusicPlaylistReader.kugouID(inPage: "nothing here"))
    }

    func testQishuiSongsSkipNonTracks() {
        let json: [String: Any] = [
            "media_resources": [
                [
                    "type": "track",
                    "entity": [
                        "track_wrapper": [
                            "track": [
                                "name": "晴天", "artists": [["name": "周杰伦"]],
                                "album": ["name": "Jay"], "duration": 269000,
                            ]
                        ]
                    ],
                ],
                ["type": "ad", "entity": [:]],
            ]
        ]
        let songs = MusicPlaylistReader.qishuiSongs(json)
        XCTAssertEqual(songs.count, 1)
        XCTAssertEqual(songs[0].title, "晴天")
        XCTAssertEqual(songs[0].artists, ["周杰伦"])
        XCTAssertEqual(songs[0].album, "Jay")
        XCTAssertEqual(songs[0].duration, 269)
    }

    func testQishuiImage() {
        let image: [String: Any] = [
            "uri": "tos-cn-i-xxx/abc.jpg",
            "urls": ["https://p3-music.byteimg.com/img/"],
            "template_prefix": "tplv-b829550vbb",
        ]
        XCTAssertEqual(
            MusicPlaylistReader.qishuiImage(image)?.absoluteString,
            "https://p3-music.byteimg.com/img/tos-cn-i-xxx/abc.jpg~tplv-b829550vbb-resize:600:600.jpg"
        )
        XCTAssertNil(MusicPlaylistReader.qishuiImage(nil))
    }

    func testAppleMusicPage() {
        let page = """
            <html><head><script id="serialized-server-data">{"data": [{"data": {"sections": [
            {"itemKind": "containerDetailHeaderLockup", "items": [{"title": "My Playlist", "artwork": {"dictionary": {"url": "https://example.com/{w}x{h}{c}.{f}"}}, "subtitleLinks": [{"title": "Owner"}], "trackCount": 2}]},
            {"itemKind": "trackLockup", "items": [
            {"title": "晴天", "artistName": "周杰伦", "duration": 269000, "tertiaryLinks": [{"title": "Jay"}]},
            {"title": "稻香", "artistName": "周杰伦", "duration": 223000}
            ]}
            ]}}]}</script></head></html>
            """
        let playlist = MusicPlaylistReader.appleMusicPage(page)
        XCTAssertEqual(playlist?.service, .appleMusic)
        XCTAssertEqual(playlist?.name, "My Playlist")
        XCTAssertEqual(playlist?.owner, "Owner")
        XCTAssertEqual(playlist?.total, 2)
        XCTAssertEqual(playlist?.cover?.absoluteString, "https://example.com/600x600bb.jpg")
        XCTAssertEqual(playlist?.songs.count, 2)
        XCTAssertEqual(playlist?.songs[0].title, "晴天")
        XCTAssertEqual(playlist?.songs[0].artists, ["周杰伦"])
        XCTAssertEqual(playlist?.songs[0].album, "Jay")
        XCTAssertEqual(playlist?.songs[0].duration, 269)
    }

    func testAppleMusicPageReturnsNilWithoutData() {
        XCTAssertNil(MusicPlaylistReader.appleMusicPage("<html>no data</html>"))
    }

    func testAppleArtistsAndArtwork() {
        XCTAssertEqual(MusicPlaylistReader.appleArtists("A & B, C"), ["A", "B", "C"])
        XCTAssertEqual(MusicPlaylistReader.appleArtists("周杰伦"), ["周杰伦"])
        XCTAssertEqual(
            MusicPlaylistReader.appleArtwork("https://example.com/{w}x{h}{c}.{f}")?.absoluteString,
            "https://example.com/600x600bb.jpg")
        XCTAssertNil(MusicPlaylistReader.appleArtwork(nil))
    }

    func testSpotifyEmbed() {
        let page = """
            <html><head><script id="__NEXT_DATA__" type="application/json">{"props": {"pageProps": {"state": {"data": {"entity": {
            "name": "My Mix", "subtitle": "Owner",
            "trackList": [{"title": "晴天", "subtitle": "周杰伦", "duration": 269000}],
            "coverArt": {"sources": [{"url": "https://example.com/cover.jpg"}]}
            }}}}}}</script></head></html>
            """
        let playlist = MusicPlaylistReader.spotifyEmbed(page)
        XCTAssertEqual(playlist?.service, .spotify)
        XCTAssertEqual(playlist?.name, "My Mix")
        XCTAssertEqual(playlist?.owner, "Owner")
        XCTAssertEqual(playlist?.cover?.absoluteString, "https://example.com/cover.jpg")
        XCTAssertEqual(playlist?.total, 1)
        XCTAssertEqual(playlist?.songs.count, 1)
        XCTAssertEqual(playlist?.songs[0].title, "晴天")
        XCTAssertEqual(playlist?.songs[0].artists, ["周杰伦"])
        XCTAssertEqual(playlist?.songs[0].duration, 269)
    }

    func testSpotifyEmbedReturnsNilWithoutData() {
        XCTAssertNil(MusicPlaylistReader.spotifyEmbed("<html>{\"status\":451}</html>"))
    }

    func testSpotifyEmbedTotalJudgedByRawList() {
        // (1.0.99, G8) Yingxia `spotifyEmbed` (`MusicPlaylistReadersGlobal.swift:100`, #5799): the
        // first-100 notice is judged by the raw list, not the songs kept — title-less tracks
        // (unavailable, local files) are dropped, but a full page of 100 still reads as
        // possibly cut off, so the total stays unknown.
        let items = (0..<100).map { i in
            i < 3 ? "{\"subtitle\": \"A\"}" : "{\"title\": \"Song \(i)\", \"subtitle\": \"A\", \"duration\": 180000}"
        }.joined(separator: ",")
        let page = """
            <html><head><script id="__NEXT_DATA__" type="application/json">{"props": {"pageProps": {"state": {"data": {"entity": {
            "name": "Big Mix", "subtitle": "Owner",
            "trackList": [\(items)],
            "coverArt": {"sources": []}
            }}}}}}</script></head></html>
            """
        let playlist = MusicPlaylistReader.spotifyEmbed(page)
        XCTAssertEqual(playlist?.songs.count, 97)
        XCTAssertNil(playlist?.total)
    }

    func testYouTubeSongsAndHeader() {
        let item: [String: Any] = [
            "musicResponsiveListItemRenderer": [
                "flexColumns": [
                    [
                        "musicResponsiveListItemFlexColumnRenderer": [
                            "text": ["runs": [["text": "晴天"]]]
                        ]
                    ],
                    [
                        "musicResponsiveListItemFlexColumnRenderer": [
                            "text": [
                                "runs": [
                                    ["text": "周杰伦", "navigationEndpoint": ["browseEndpoint": [:]]]
                                ]
                            ]
                        ]
                    ],
                ],
                "fixedColumns": [
                    [
                        "musicResponsiveListItemFixedColumnRenderer": [
                            "text": ["runs": [["text": "4:29"]]]
                        ]
                    ]
                ],
            ]
        ]
        let json: [String: Any] = [
            "header": [
                "musicResponsiveHeaderRenderer": [
                    "title": ["runs": [["text": "My Playlist"]]],
                    "secondSubtitle": ["runs": [["text": "12 songs"]]],
                    "thumbnail": [
                        "musicThumbnailRenderer": [
                            "thumbnail": [
                                "thumbnails": [
                                    ["url": "https://example.com/cover.jpg"]
                                ]
                            ]
                        ]
                    ],
                    "straplineTextOne": ["runs": [["text": "Owner"]]],
                ]
            ],
            "contents": ["musicPlaylistShelfRenderer": ["contents": [item]]],
        ]
        let playlist = MusicPlaylistReader.youTubePage(json)
        XCTAssertEqual(playlist?.service, .youtube)
        XCTAssertEqual(playlist?.name, "My Playlist")
        XCTAssertEqual(playlist?.owner, "Owner")
        XCTAssertEqual(playlist?.total, 12)
        XCTAssertEqual(playlist?.cover?.absoluteString, "https://example.com/cover.jpg")
        XCTAssertEqual(playlist?.songs.count, 1)
        XCTAssertEqual(playlist?.songs[0].title, "晴天")
        XCTAssertEqual(playlist?.songs[0].artists, ["周杰伦"])
        XCTAssertEqual(playlist?.songs[0].duration, 269)
    }

    func testCleanVideoTitle() {
        var cleaned = MusicPlaylistReader.cleanVideoTitle(
            "周杰伦 - 晴天 (Official Music Video)", channel: "周杰伦")
        XCTAssertEqual(cleaned.title, "晴天")
        XCTAssertEqual(cleaned.artist, "周杰伦")
        cleaned = MusicPlaylistReader.cleanVideoTitle("Song (Official Audio)", channel: "")
        XCTAssertEqual(cleaned.title, "Song")
        XCTAssertNil(cleaned.artist)
        cleaned = MusicPlaylistReader.cleanVideoTitle("Artist - Song (Lyric Video)", channel: "")
        XCTAssertEqual(cleaned.title, "Song")
        XCTAssertEqual(cleaned.artist, "Artist")
        cleaned = MusicPlaylistReader.cleanVideoTitle("晴天", channel: "周杰伦")
        XCTAssertEqual(cleaned.title, "晴天")
        XCTAssertNil(cleaned.artist)
    }

    func testChannelName() {
        XCTAssertEqual(MusicPlaylistReader.channelName("周杰伦 - Topic"), "周杰伦")
        XCTAssertEqual(MusicPlaylistReader.channelName("Taylor SwiftVEVO"), "Taylor Swift")
        XCTAssertEqual(MusicPlaylistReader.channelName("Artist Official"), "Artist")
        XCTAssertEqual(MusicPlaylistReader.channelName("周杰伦"), "周杰伦")
    }

    func testYouTubeContinuationAndRuns() {
        XCTAssertEqual(
            MusicPlaylistReader.youTubeContinuation(["continuationCommand": ["token": "TOKEN123"]]),
            "TOKEN123")
        XCTAssertEqual(
            MusicPlaylistReader.youTubeContinuation(
                ["x": ["nextContinuationData": ["continuation": "TOKEN456"]]]),
            "TOKEN456")
        XCTAssertNil(MusicPlaylistReader.youTubeContinuation([:]))
        XCTAssertEqual(
            MusicPlaylistReader.runs(["runs": [["text": "a"], ["text": "b"]]]), "ab")
        XCTAssertEqual(MusicPlaylistReader.runs(["simpleText": "hi"]), "hi")
        XCTAssertEqual(
            MusicPlaylistReader.first("target", in: ["a": ["b": ["target": 7]]]) as? Int, 7)
        XCTAssertEqual(
            MusicPlaylistReader.all("k", in: ["a": ["k": 1], "n": ["k": 2]]).count, 2)
    }
}

extension MusicPlaylistImportTests {

    // MARK: - Matching

    private func track(
        _ id: String, title: String, artist: String? = "周杰伦",
        duration: Double? = 269, platform: MusicPlatform = .qq, songID: String? = nil
    ) -> PlaylistTrack {
        PlaylistTrack(
            videoId: id, title: title, artist: artist,
            durationSeconds: duration,
            source: PlaylistSource(rawValue: platform.rawValue),
            catalogIDs: songID.map { [platform: $0] })
    }

    private func song(
        title: String, artists: [String] = ["周杰伦"], duration: Double? = 269,
        unordered: Bool = false
    ) -> MusicImportSong {
        MusicImportSong(title: title, artists: artists, duration: duration, unordered: unordered)
    }

    func testCleanedStripsSameRecordingNotes() {
        let clean = MusicPlaylistMatching.cleaned(title: "晴天 (Remastered)", artists: ["周杰伦"])
        XCTAssertEqual(clean.title, "晴天")
        XCTAssertEqual(clean.artists, ["周杰伦"])
    }

    func testCleanedMovesFeaturedArtistOutOfTitle() {
        let clean = MusicPlaylistMatching.cleaned(title: "Song feat. B", artists: ["A"])
        XCTAssertEqual(clean.title, "Song")
        XCTAssertEqual(clean.artists, ["A", "B"])
    }

    func testCleanedKeepsVersionNotes() {
        // Live is a version, not a same-recording note: it stays in the title.
        XCTAssertEqual(
            MusicPlaylistMatching.cleaned(title: "Song (Live)", artists: []).title, "Song (Live)")
    }

    func testFold() {
        XCTAssertEqual(MusicPlaylistMatching.fold("Ｑｉｎｇ　Ｔｉａｎ"), "qingtian")
        XCTAssertEqual(MusicPlaylistMatching.fold("晴天"), "晴天")
        XCTAssertEqual(MusicPlaylistMatching.fold("Café"), "cafe")
    }

    func testBaseTitleAndQuery() {
        XCTAssertEqual(MusicPlaylistMatching.baseTitle("晴天 (Live)"), "晴天")
        XCTAssertEqual(MusicPlaylistMatching.query(for: song(title: "晴天")), "晴天 周杰伦")
    }

    func testArtistsMatch() {
        XCTAssertTrue(MusicPlaylistMatching.artistsMatch(["周杰伦"], ["周杰伦"]))
        XCTAssertTrue(MusicPlaylistMatching.artistsMatch(["周杰伦"], ["周杰伦 (Jay)"]))
        XCTAssertFalse(MusicPlaylistMatching.artistsMatch(["周杰伦"], ["林俊杰"]))
        XCTAssertFalse(MusicPlaylistMatching.artistsMatch([], ["周杰伦"]))
    }

    func testVerdictExactMatchScores() {
        let verdict = MusicPlaylistMatching.verdict(
            title: "晴天", artists: ["周杰伦"], album: nil, duration: 269,
            candidate: track("qq1", title: "晴天", songID: "qq1"))
        XCTAssertEqual(verdict.score, 195)
        XCTAssertTrue(verdict.sameTitle)
        XCTAssertTrue(verdict.sameArtist)
        XCTAssertTrue(verdict.sameVersion)
        XCTAssertEqual(verdict.length, .close)
    }

    func testJudgeExactMatch() {
        let match = MusicPlaylistMatching.judge(
            song(title: "晴天"), candidates: [track("qq1", title: "晴天")])
        XCTAssertEqual(match.state, .matched)
        XCTAssertEqual(match.track?.videoId, "qq1")
    }

    func testJudgeVersionMismatchIsUnsure() {
        let match = MusicPlaylistMatching.judge(
            song(title: "晴天"),
            candidates: [track("qq1", title: "晴天 (Live)")])
        XCTAssertEqual(match.state, .unsure)
        XCTAssertEqual(match.track?.videoId, "qq1")
    }

    func testJudgeUnrelatedIsNotFound() {
        let match = MusicPlaylistMatching.judge(
            song(title: "晴天"),
            candidates: [track("qq1", title: "七里香", artist: "周杰伦")])
        XCTAssertEqual(match.state, .notFound)
        XCTAssertNil(match.track)
    }

    func testJudgeUnorderedSongBothWays() {
        let match = MusicPlaylistMatching.judge(
            song(title: "周杰伦", artists: ["晴天"], unordered: true),
            candidates: [track("qq1", title: "晴天")])
        XCTAssertEqual(match.state, .matched)
    }

    func testJudgeKeepsAlternatives() {
        let candidates = (1...6).map { track("qq\($0)", title: "晴天 (Live)") }
        let match = MusicPlaylistMatching.judge(song(title: "晴天"), candidates: candidates)
        XCTAssertEqual(match.state, .unsure)
        XCTAssertEqual(match.candidates.count, 4)
    }

    // MARK: - Matcher with stub catalogs

    private final actor StubCatalog: MusicCatalogSource {
        let platform: MusicPlatform
        private let answers: [(String, [PlaylistTrack])]
        private(set) var calls = 0

        init(platform: MusicPlatform, answers: [(String, [PlaylistTrack])]) {
            self.platform = platform
            self.answers = answers
        }

        func search(_ query: String, page: Int) async throws -> [PlaylistTrack] {
            calls += 1
            for (keyword, tracks) in answers where query.contains(keyword) { return tracks }
            return []
        }
    }

    func testMatcherTierOneSettles() async {
        let qq = StubCatalog(platform: .qq, answers: [("晴天", [track("qq1", title: "晴天")])])
        let kuwo = StubCatalog(platform: .kuwo, answers: [("晴天", [track("kw1", title: "晴天")])])
        let matcher = MusicPlaylistMatcher(catalogs: [qq, kuwo])
        let match = await matcher.match(song(title: "晴天"))
        XCTAssertEqual(match.state, .matched)
        XCTAssertEqual(match.track?.videoId, "qq1")
        let kuwoCalls = await kuwo.calls
        XCTAssertEqual(kuwoCalls, 0)
    }

    func testMatcherFallsBackToSupplementaryTier() async {
        let qq = StubCatalog(platform: .qq, answers: [])
        let kuwo = StubCatalog(platform: .kuwo, answers: [("晴天", [track("kw1", title: "晴天")])])
        let matcher = MusicPlaylistMatcher(catalogs: [qq, kuwo])
        let match = await matcher.match(song(title: "晴天"))
        XCTAssertEqual(match.state, .matched)
        XCTAssertEqual(match.track?.videoId, "kw1")
        let kuwoCalls = await kuwo.calls
        XCTAssertEqual(kuwoCalls, 1)
    }

    func testMatcherReturnsSetTrackWithoutSearching() async {
        let qq = StubCatalog(platform: .qq, answers: [])
        let matcher = MusicPlaylistMatcher(catalogs: [qq])
        let owned = track("qq9", title: "晴天")
        let songWithTrack = MusicImportSong(title: "晴天", artists: ["周杰伦"], track: owned)
        let match = await matcher.match(songWithTrack)
        XCTAssertEqual(match.state, .matched)
        XCTAssertEqual(match.track?.videoId, "qq9")
        let qqCalls = await qq.calls
        XCTAssertEqual(qqCalls, 0)
    }

    // MARK: - Session over a typed list

    func testSessionMatchesTypedList() async throws {
        let qq = StubCatalog(platform: .qq, answers: [("晴天", [track("qq1", title: "晴天")])])
        let matcher = MusicPlaylistMatcher(catalogs: [qq])
        let session = await MainActor.run {
            MusicPlaylistImportSession(matcher: matcher)
        }
        await MainActor.run { session.start("晴天 - 周杰伦\n稻香 - 周杰伦") }
        for _ in 0..<200 {
            let phase = await MainActor.run { session.phase }
            if phase == .finished { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let phase = await MainActor.run { session.phase }
        XCTAssertEqual(phase, .finished)
        let items = await MainActor.run { session.items }
        XCTAssertEqual(items.count, 2)
        let done = await MainActor.run { session.done }
        let matched = await MainActor.run { session.count(.matched) }
        let notFound = await MainActor.run { session.count(.notFound) }
        XCTAssertEqual(done, 2)
        XCTAssertEqual(matched, 1)
        XCTAssertEqual(notFound, 1)
        let saved = await MainActor.run { session.tracksToSave }
        XCTAssertEqual(saved.map(\.videoId), ["qq1"])
    }

    func testSessionEmptyListFails() async throws {
        let session = await MainActor.run { MusicPlaylistImportSession() }
        await MainActor.run { session.start("") }
        for _ in 0..<200 {
            let phase = await MainActor.run { session.phase }
            if case .failed = phase { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let phase = await MainActor.run { session.phase }
        if case .failed = phase { return }
        XCTFail("expected a failed phase, got \(phase)")
    }
}
