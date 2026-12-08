import XCTest
@testable import YTPlaylistCore

/// `PlaylistTrack.displayArtist` / `DownloadedTrack.displayArtist`
/// (1.0.12): a blank artist (nil, "" or whitespace-only) reads as
/// unknown. A downloaded track stores "" when the listing named no
/// artist, and the display fallback (`??`) does not catch "" — the
/// mini bar showed a blank second line instead of the "unknown
/// artist" copy.
final class DisplayArtistTests: XCTestCase {
    func testNilArtistIsUnknown() {
        let track = PlaylistTrack(videoId: "v1", title: "Song", artist: nil, durationSeconds: 200)
        XCTAssertNil(track.displayArtist)
    }

    func testEmptyArtistIsUnknown() {
        let track = PlaylistTrack(videoId: "v1", title: "Song", artist: "", durationSeconds: 200)
        XCTAssertNil(track.displayArtist)
    }

    func testWhitespaceArtistIsUnknown() {
        let track = PlaylistTrack(videoId: "v1", title: "Song", artist: "   ", durationSeconds: 200)
        XCTAssertNil(track.displayArtist)
    }

    func testRealArtistPassesThrough() {
        let track = PlaylistTrack(videoId: "v1", title: "Song", artist: "ZEROCHORD", durationSeconds: 200)
        XCTAssertEqual(track.displayArtist, "ZEROCHORD")
    }

    func testDownloadedBlankArtistIsUnknown() {
        let track = DownloadedTrack(id: "v1", title: "Song", artist: "", fileName: "v1.m4a", size: 10, date: Date())
        XCTAssertNil(track.displayArtist)
    }

    func testDownloadedArtistPassesThrough() {
        let track = DownloadedTrack(id: "v1", title: "Song", artist: "Vivian Koo", fileName: "v1.m4a", size: 10, date: Date())
        XCTAssertEqual(track.displayArtist, "Vivian Koo")
    }

    func testAppleMetadataBlankArtistIsUnknown() {
        let track = AppleMusicMetadata(kind: .song, title: "Song", artist: "")
        XCTAssertNil(track.displayArtist)
    }

    func testAppleMetadataArtistPassesThrough() {
        let track = AppleMusicMetadata(kind: .song, title: "Song", artist: "Jay Chou")
        XCTAssertEqual(track.displayArtist, "Jay Chou")
    }
}
