import XCTest
@testable import YTPlaylistCore

// All ids below are synthetic (not real playlists) — the parser must not
// depend on any particular list.
final class PlaylistURLParserTests: XCTestCase {
    private let id = "PLTEST0123456789abcdefghijklm"
    private let video = "dQw4w9WgXcQ"

    func testPlaylistPageURL() {
        XCTAssertEqual(PlaylistURLParser.playlistID(from: "https://www.youtube.com/playlist?list=\(id)"), id)
        XCTAssertEqual(PlaylistURLParser.playlistID(from: "https://music.youtube.com/playlist?list=\(id)"), id)
        XCTAssertEqual(PlaylistURLParser.playlistID(from: "https://m.youtube.com/playlist?list=\(id)&si=abc"), id)
        XCTAssertEqual(PlaylistURLParser.playlistID(from: "https://youtube.com/playlist?list=\(id)"), id)
    }

    func testWatchURLWithList() {
        XCTAssertEqual(
            PlaylistURLParser.playlistID(from: "https://www.youtube.com/watch?v=\(video)&list=\(id)"),
            id)
        XCTAssertEqual(
            PlaylistURLParser.playlistID(from: "https://youtu.be/watch?v=\(video)&list=\(id)"),
            id)
        XCTAssertEqual(
            PlaylistURLParser.playlistID(from: "https://www.youtube.com/embed/\(video)?list=\(id)"),
            id)
    }

    func testBareID() {
        XCTAssertEqual(PlaylistURLParser.playlistID(from: id), id)
        XCTAssertEqual(PlaylistURLParser.playlistID(from: "  \(id)  "), id)
        XCTAssertEqual(PlaylistURLParser.playlistID(from: "UUtest0123456789abcdefghij"), "UUtest0123456789abcdefghij")
        XCTAssertEqual(PlaylistURLParser.playlistID(from: "OLAK5uy_test0123456789abcdef"), "OLAK5uy_test0123456789abcdef")
    }

    func testRejected() {
        // Watch URL without a list is a single video, not a playlist.
        XCTAssertNil(PlaylistURLParser.playlistID(from: "https://www.youtube.com/watch?v=\(video)"))
        // A bare 11-char video id is not a playlist id.
        XCTAssertNil(PlaylistURLParser.playlistID(from: video))
        // Non-YouTube host.
        XCTAssertNil(PlaylistURLParser.playlistID(from: "https://example.com/playlist?list=\(id)"))
        // Empty / garbage.
        XCTAssertNil(PlaylistURLParser.playlistID(from: ""))
        XCTAssertNil(PlaylistURLParser.playlistID(from: "   "))
        XCTAssertNil(PlaylistURLParser.playlistID(from: "not a playlist"))
        XCTAssertNil(PlaylistURLParser.playlistID(from: "PL"))
        // Playlist page without list=.
        XCTAssertNil(PlaylistURLParser.playlistID(from: "https://www.youtube.com/playlist"))
    }

    func testDurationParsing() {
        XCTAssertEqual(parseDurationText("3:36"), 216)
        XCTAssertEqual(parseDurationText("8:00:00"), 28800)
        XCTAssertEqual(parseDurationText("1:02:03"), 3723)
        XCTAssertEqual(parseDurationText("0:45"), 45)
        XCTAssertNil(parseDurationText("LIVE"))
        XCTAssertNil(parseDurationText("UPCOMING"))
        XCTAssertNil(parseDurationText(nil))
        XCTAssertNil(parseDurationText("not a duration"))
    }
}
