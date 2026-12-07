import XCTest
@testable import YTPlaylistCore

// Parses a trimmed copy of a real browse page-1 response (recorded
// 2026-12-06 from a public playlist; thumbnail sources reduced to display
// images, continuation token replaced with a placeholder — no signed URLs
// and no real tokens in the fixture).
final class BrowseParsingTests: XCTestCase {

    private func fixtureRoot() throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle.module.url(
            forResource: "browse-page1", withExtension: "json"))
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testTitleAndDeclaredCount() throws {
        let root = try fixtureRoot()
        XCTAssertEqual(InnerTubeClient.playlistTitle(in: root), "音乐")
        XCTAssertEqual(InnerTubeClient.declaredTotalCount(in: root), 1051)
    }

    func testFirstPageTracks() throws {
        let root = try fixtureRoot()
        let items = InnerTubeClient.firstPageItems(in: root)
        XCTAssertEqual(items.count, 5) // 3 videos + 1 playlist lockup + 1 continuation
        var tracks: [PlaylistTrack] = []
        var seen = Set<String>()
        InnerTubeClient.appendTracks(from: items, into: &tracks, seen: &seen)
        // The playlist lockup must be skipped; only videos remain.
        XCTAssertEqual(tracks.count, 3)
        XCTAssertEqual(tracks[0].videoId, "W4aNfRf-80M")
        XCTAssertTrue(tracks[0].title.contains("不能成情人"))
        XCTAssertEqual(tracks[0].artist, "ZEROCHORD")
        XCTAssertEqual(tracks[0].durationSeconds, 216)
        XCTAssertTrue(tracks[0].coverURLString?.contains("i.ytimg.com") == true)
        XCTAssertEqual(tracks[1].videoId, "WFtU6UIY0hw")
        XCTAssertEqual(tracks[2].videoId, "4llGXrICmDY")
    }

    func testContinuationTokenIsTheInListOne() throws {
        let root = try fixtureRoot()
        let items = InnerTubeClient.firstPageItems(in: root)
        // The token followed must be the trailing one inside the same
        // item list — NOT the token of the second section (the related
        // playlists shelf), which the parser never looks at.
        XCTAssertEqual(InnerTubeClient.continuationToken(in: items), "TEST_CONTINUATION_TOKEN")
        XCTAssertNil(InnerTubeClient.continuationToken(in: Array(items.dropLast())))
    }

    func testNoErrorForPublicList() throws {
        let root = try fixtureRoot()
        XCTAssertNil(InnerTubeClient.browseErrorMessage(in: root))
    }

    func testLegacyRendererFallback() {
        let renderer: [String: Any] = [
            "videoId": "dQw4w9WgXcQ",
            "title": ["runs": [["text": "Legacy Title"]]],
            "shortBylineText": ["runs": [["text": "Legacy Artist"]]],
            "lengthText": ["simpleText": "4:20"],
            "thumbnail": ["thumbnails": [["url": "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"]]],
        ]
        let track = InnerTubeClient.parseTrack(from: ["playlistVideoRenderer": renderer])
        XCTAssertEqual(track?.videoId, "dQw4w9WgXcQ")
        XCTAssertEqual(track?.title, "Legacy Title")
        XCTAssertEqual(track?.artist, "Legacy Artist")
        XCTAssertEqual(track?.durationSeconds, 260)
    }

    func testVisitorDataExtraction() {
        let html = "<html><head></head><body>{\"visitorData\":\"CgtTestVisitorData1234567890\"}</body></html>"
        XCTAssertEqual(
            InnerTubeClient.extractVisitorData(from: html),
            "CgtTestVisitorData1234567890")
        XCTAssertNil(InnerTubeClient.extractVisitorData(from: "<html>no visitor here</html>"))
    }
}
