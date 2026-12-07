import Foundation
import XCTest
@testable import YTPlaylistCore

// Apple Music metadata parsing (pure functions, no network): the
// iTunes Search / Lookup response shapes for songs, albums and
// artists. Nothing here plays — the catalog is metadata only.

final class AppleMusicParsingTests: XCTestCase {

    private func data(_ text: String) -> Data {
        // swiftlint:disable:next force_unwrapping
        text.data(using: .utf8)!
    }

    func testSongSearchParse() throws {
        let songs = try AppleMusicCatalog.parseSearch(data("""
        {"resultCount": 2, "results": [
          {"wrapperType": "track", "kind": "song", "trackId": 1440933651,
           "artistId": 159260351, "collectionId": 1440933512,
           "trackName": "Shake It Off", "artistName": "Taylor Swift",
           "collectionName": "1989 (Deluxe Edition)",
           "artworkUrl100": "https://example.com/a/100x100bb.jpg",
           "releaseDate": "2014-08-19T07:00:00Z", "primaryGenreName": "Pop",
           "trackNumber": 6, "trackTimeMillis": 219000},
          {"wrapperType": "track", "kind": "song", "trackId": 1708309002,
           "trackName": "Shake It Off (Taylor's Version)", "artistName": "Taylor Swift",
           "collectionName": "1989 (Taylor's Version)",
           "artworkUrl100": "https://example.com/b/100x100bb.jpg",
           "releaseDate": "2023-10-27T12:00:00Z", "primaryGenreName": "Pop"}
        ]}
        """), kind: .song)
        XCTAssertEqual(songs.count, 2)
        let first = songs[0]
        XCTAssertEqual(first.kind, .song)
        XCTAssertEqual(first.title, "Shake It Off")
        XCTAssertEqual(first.artist, "Taylor Swift")
        XCTAssertEqual(first.album, "1989 (Deluxe Edition)")
        XCTAssertEqual(first.trackID, "1440933651")
        XCTAssertEqual(first.collectionID, "1440933512")
        XCTAssertEqual(first.artistID, "159260351")
        XCTAssertEqual(first.year, "2014")
        XCTAssertEqual(first.genre, "Pop")
        XCTAssertEqual(first.trackNumber, 6)
        XCTAssertEqual(first.durationSeconds, 219)
        // Artwork is upsized from 100px to 600px.
        XCTAssertEqual(first.artworkURLString, "https://example.com/a/600x600bb.jpg")
        XCTAssertEqual(first.id, "song:1440933651")
    }

    func testAlbumLookupParseSkipsFirst() throws {
        // Lookup returns the album record first, then its tracks.
        let tracks = try AppleMusicCatalog.parseSearch(data("""
        {"resultCount": 3, "results": [
          {"wrapperType": "collection", "collectionId": 1440933512,
           "collectionName": "1989 (Deluxe Edition)", "artistName": "Taylor Swift",
           "artworkUrl100": "https://example.com/a/100x100bb.jpg"},
          {"wrapperType": "track", "trackId": 1, "trackName": "Welcome To New York",
           "artistName": "Taylor Swift", "collectionName": "1989 (Deluxe Edition)",
           "trackNumber": 1, "trackTimeMillis": 197000,
           "artworkUrl100": "https://example.com/a/100x100bb.jpg"},
          {"wrapperType": "track", "trackId": 2, "trackName": "Blank Space",
           "artistName": "Taylor Swift", "collectionName": "1989 (Deluxe Edition)",
           "trackNumber": 2, "trackTimeMillis": 231000,
           "artworkUrl100": "https://example.com/a/100x100bb.jpg"}
        ]}
        """), kind: .song, skipFirst: true)
        XCTAssertEqual(tracks.count, 2)
        XCTAssertEqual(tracks[0].title, "Welcome To New York")
        XCTAssertEqual(tracks[0].trackNumber, 1)
        XCTAssertEqual(tracks[1].title, "Blank Space")
    }

    func testArtistSearchParse() throws {
        let artists = try AppleMusicCatalog.parseArtists(data("""
        {"resultCount": 1, "results": [
          {"wrapperType": "artist", "artistId": 159260351, "artistName": "Taylor Swift",
           "artworkUrl100": "https://example.com/a/100x100bb.jpg",
           "primaryGenreName": "Pop"}
        ]}
        """))
        XCTAssertEqual(artists.count, 1)
        XCTAssertEqual(artists[0].artistID, "159260351")
        XCTAssertEqual(artists[0].name, "Taylor Swift")
        XCTAssertNil(artists[0].platform)
        XCTAssertEqual(artists[0].artworkURLString, "https://example.com/a/600x600bb.jpg")
        XCTAssertEqual(artists[0].id, "apple:159260351")
    }

    func testLargerArtwork() {
        XCTAssertEqual(
            AppleMusicCatalog.largerArtwork("https://example.com/a/100x100bb.jpg"),
            "https://example.com/a/600x600bb.jpg")
        // A URL without the size marker passes through unchanged.
        XCTAssertEqual(
            AppleMusicCatalog.largerArtwork("https://example.com/a.jpg"),
            "https://example.com/a.jpg")
    }

    func testBadJSONThrows() {
        XCTAssertThrowsError(try AppleMusicCatalog.parseSearch(data("not json"), kind: .song))
        XCTAssertThrowsError(try AppleMusicCatalog.parseArtists(data("not json")))
    }
}
