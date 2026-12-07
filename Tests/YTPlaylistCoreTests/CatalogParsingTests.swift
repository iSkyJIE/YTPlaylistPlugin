import Foundation
import XCTest
@testable import YTPlaylistCore

// Catalog response parsing (pure functions, no network): QQ
// mobile search, NetEase cloudsearch, GD Studio search +
// details, and the search merge.

final class CatalogParsingTests: XCTestCase {

    private func data(_ text: String) -> Data {
        // swiftlint:disable:next force_unwrapping
        text.data(using: .utf8)!
    }

    // MARK: QQ

    func testQQParse() throws {
        let tracks = try QQMusicCatalog.parse(data("""
        {
          "req": {"code": 0, "data": {"body": {"item_song": [
            {"mid": "001abc", "title": "Test <em>Song</em>", "singer": [{"name": "Singer A"}],
             "album": {"name": "Album", "mid": "ALB123"}, "interval": 200},
            {"mid": "002def", "name": "Second", "singer": [{"name": "Singer B"}],
             "album": {"name": "Album 2", "mid": ""}, "interval": 0}
          ]}}}
        }
        """))
        XCTAssertEqual(tracks.count, 2)
        let first = tracks[0]
        XCTAssertEqual(first.videoId, "001abc")
        XCTAssertEqual(first.title, "Test Song")
        XCTAssertEqual(first.artist, "Singer A")
        XCTAssertEqual(first.durationSeconds, 200)
        XCTAssertEqual(first.coverURLString, "https://y.gtimg.cn/music/photo_new/T002R300x300M000ALB123.jpg")
        XCTAssertEqual(first.source, .qq)
        XCTAssertEqual(first.catalogIDs, [.qq: "001abc"])
        // No album mid: no cover.
        XCTAssertNil(tracks[1].coverURLString)
    }

    func testQQParseSongListShape() throws {
        // The older `song.list` shape parses the same way.
        let tracks = try QQMusicCatalog.parse(data("""
        {
          "req": {"code": 0, "data": {"body": {"song": {"list": [
            {"mid": "003ghi", "name": "Third", "singer": [], "album": {}, "interval": 123}
          ]}}}}
        }
        """))
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].videoId, "003ghi")
        XCTAssertNil(tracks[0].artist)
    }

    func testQQCode2001Throws() {
        // The anonymous-caller refusal from datacenter IPs.
        XCTAssertThrowsError(try QQMusicCatalog.parse(data("""
        {"req": {"code": 2001, "data": {}}}
        """))) { error in
            if case .invalidResponse(let detail) = error as? SourceError {
                XCTAssertTrue(detail.contains("2001"))
            } else {
                XCTFail("expected invalidResponse with the code, got \(error)")
            }
        }
    }

    // MARK: NetEase

    func testNeteaseCloudSearchParse() throws {
        let tracks = try NeteaseMusicCatalog.parseCloudSearch(data("""
        {
          "result": {"songs": [
            {"id": 123, "name": "Song One", "ar": [{"name": "Artist X"}],
             "al": {"name": "Album", "picUrl": "http://example.com/cover.jpg"}, "dt": 180000},
            {"id": "456", "name": "Song Two", "artists": [{"name": "Artist Y"}],
             "album": {"name": "Album 2", "picUrl": "https://example.com/c2.jpg"}, "duration": 200000}
          ]}
        }
        """))
        XCTAssertEqual(tracks.count, 2)
        let first = tracks[0]
        XCTAssertEqual(first.videoId, "123")
        XCTAssertEqual(first.title, "Song One")
        XCTAssertEqual(first.artist, "Artist X")
        XCTAssertEqual(first.durationSeconds, 180)
        XCTAssertEqual(first.coverURLString, "https://example.com/cover.jpg?param=300y300")
        XCTAssertEqual(first.source, .netease)
        XCTAssertEqual(first.catalogIDs, [.netease: "123"])
        XCTAssertEqual(tracks[1].durationSeconds, 200)
    }

    func testGDSearchParse() throws {
        let tracks = try NeteaseMusicCatalog.parseGD(data("""
        [
          {"id": "789", "name": "GD Song", "artist": ["GD Artist"]},
          {"id": 101, "name": "GD Song 2", "artist": [{"name": "Other"}]}
        ]
        """))
        XCTAssertEqual(tracks.count, 2)
        XCTAssertEqual(tracks[0].videoId, "789")
        XCTAssertEqual(tracks[0].artist, "GD Artist")
        XCTAssertEqual(tracks[0].source, .netease)
        // GD search brings no duration or cover; details fill them.
        XCTAssertNil(tracks[0].durationSeconds)
        XCTAssertNil(tracks[0].coverURLString)
        XCTAssertEqual(tracks[1].videoId, "101")
    }

    func testGDSearchErrorThrows() {
        XCTAssertThrowsError(try NeteaseMusicCatalog.parseGD(data("""
        {"error": "no such song"}
        """))) { error in
            if case .invalidResponse = error as? SourceError { return }
            XCTFail("expected invalidResponse, got \(error)")
        }
    }

    func testNeteaseDetailsParse() {
        let root = try! JSONSerialization.jsonObject(with: data("""
        {"songs": [
          {"id": 123, "dt": 180000, "al": {"picUrl": "https://example.com/c.jpg"}},
          {"id": "456", "duration": 200000, "album": {"picUrl": "https://example.com/c2.jpg"}}
        ]}
        """)) as! [String: Any]
        let details = NeteaseMusicCatalog.parseDetails(root)
        XCTAssertEqual(details["123"]?.duration, 180)
        XCTAssertEqual(details["123"]?.cover, "https://example.com/c.jpg?param=300y300")
        XCTAssertEqual(details["456"]?.duration, 200)
        XCTAssertEqual(details["456"]?.cover, "https://example.com/c2.jpg?param=300y300")
    }

    // MARK: Merge

    func testMergeDedupesAcrossPlatforms() {
        let qq = PlaylistTrack(
            videoId: "001", title: "Same Song", artist: "Artist",
            durationSeconds: 180, source: .qq, catalogIDs: [.qq: "001"])
        let netease = PlaylistTrack(
            videoId: "123", title: "Same Song", artist: "Artist",
            durationSeconds: 180, source: .netease, catalogIDs: [.netease: "123"])
        let other = PlaylistTrack(
            videoId: "002", title: "Other Song", artist: "Artist",
            durationSeconds: 200, source: .qq, catalogIDs: [.qq: "002"])
        // QQ first: its entry wins the dedupe.
        let merged = SourcedSearch.merge([[qq, other], [netease]])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].videoId, "001")
        XCTAssertEqual(merged[1].videoId, "002")
    }

    func testMergeKeepsDifferentLengthsApart() {
        // Duration-aware matching (MusicMatching, Phase 4): the
        // same title + artist at 180 s vs 240 s is a different
        // cut, not the same recording, so both entries stay. The
        // Phase 1 merge keyed on title + artist only and deduped
        // these; the Phase 3 test that asserted that is replaced
        // by this one.
        let a = PlaylistTrack(
            videoId: "001", title: "Song", artist: "Artist",
            durationSeconds: 180, source: .qq, catalogIDs: [.qq: "001"])
        let b = PlaylistTrack(
            videoId: "123", title: "Song", artist: "Artist",
            durationSeconds: 240, source: .netease, catalogIDs: [.netease: "123"])
        let merged = SourcedSearch.merge([[a], [b]])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].videoId, "001")
        XCTAssertEqual(merged[1].videoId, "123")
    }
}
