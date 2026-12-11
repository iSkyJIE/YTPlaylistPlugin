import Foundation
import XCTest
@testable import AlohaCore

// Choose Lyrics (1.0.102, Yingxia `MusicLyricsPicker`): the
// search query, candidate ranking against the song playing, and
// the catalog search that feeds the picker. The TTML search and
// the per-song fetch are covered by `TTMLParsingTests` and
// `MusicLyricsAPITests`; the network half of `candidates` is
// covered here with fake catalogs.

final class MusicLyricsChoiceTests: XCTestCase {

    private static let track = PlaylistTrack(videoId: "1", title: "Song", artist: "Artist",
                                             durationSeconds: 180, source: .qq,
                                             catalogIDs: [.qq: "001", .netease: "123"])

    func testQueryForTrack() {
        XCTAssertEqual(MusicLyricsSearch.query(for: Self.track), "Song Artist")
        let noArtist = PlaylistTrack(videoId: "2", title: "Song")
        XCTAssertEqual(MusicLyricsSearch.query(for: noArtist), "Song")
    }

    func testCandidateFromTrack() {
        let qq = MusicLyricsCandidate(Self.track, platform: .qq)
        XCTAssertNotNil(qq)
        XCTAssertEqual(qq?.songID, "001")
        XCTAssertEqual(qq?.title, "Song")
        XCTAssertEqual(qq?.artists, ["Artist"])
        XCTAssertEqual(qq?.id, "qq:001")
        // The track has no Migu id, so it has no Migu candidate.
        XCTAssertNil(MusicLyricsCandidate(Self.track, platform: .migu))
        // A YouTube track has no catalog ids at all.
        let yt = PlaylistTrack(videoId: "dQw4w9WgXcQ", title: "Song")
        XCTAssertNil(MusicLyricsCandidate(yt, platform: .qq))
    }

    func testClosenessExactMatchScoresHighest() {
        let exact = MusicLyricsCandidate(platform: .qq, songID: "1", title: "Song",
                                         artists: ["Artist"], duration: 182)
        XCTAssertEqual(MusicLyricsSearch.closeness(exact, to: Self.track), 7)
        // Another version of the song (a live cut) counts less
        // on the title, but still matches artist and length.
        let live = MusicLyricsCandidate(platform: .qq, songID: "2", title: "Song (Live)",
                                        artists: ["Artist"], duration: 182)
        XCTAssertEqual(MusicLyricsSearch.closeness(live, to: Self.track), 5)
        // A different song by the same artist, far in length.
        let other = MusicLyricsCandidate(platform: .qq, songID: "3", title: "Something Else",
                                         artists: ["Artist"], duration: 300)
        XCTAssertEqual(MusicLyricsSearch.closeness(other, to: Self.track), 2)
        // Nothing in common at all.
        let none = MusicLyricsCandidate(platform: .qq, songID: "4", title: "Something Else",
                                        artists: ["Someone Else"], duration: 300)
        XCTAssertEqual(MusicLyricsSearch.closeness(none, to: Self.track), 0)
    }

    func testRankedDedupsAndOrdersByCloseness() {
        let exact = MusicLyricsCandidate(platform: .qq, songID: "1", title: "Song",
                                         artists: ["Artist"], duration: 180)
        let other = MusicLyricsCandidate(platform: .qq, songID: "2", title: "Something Else",
                                         artists: ["Artist"], duration: 300)
        let same = MusicLyricsCandidate(platform: .netease, songID: "1", title: "Song",
                                        artists: ["Artist"], duration: 180)
        // The same QQ entry in both catalogs' lists appears once.
        let ranked = MusicLyricsSearch.ranked([[exact, other], [exact, same]], near: Self.track)
        XCTAssertEqual(ranked.map(\.id), ["qq:1", "netease:1", "qq:2"])
    }

    func testRankedKeepsCatalogOrderWithoutTrack() {
        let first = MusicLyricsCandidate(platform: .qq, songID: "1", title: "A", artists: [])
        let second = MusicLyricsCandidate(platform: .netease, songID: "2", title: "B", artists: [])
        // No track to rank against: each catalog's own order,
        // taking turns.
        let ranked = MusicLyricsSearch.ranked([[first], [second]], near: nil)
        XCTAssertEqual(ranked.map(\.id), ["qq:1", "netease:2"])
    }

    func testCandidatesMergesCatalogsAndSkipsFailures() async {
        struct FakeCatalog: MusicCatalogSource {
            let platform: MusicPlatform
            var results: [PlaylistTrack] = []
            var fails = false
            func search(_ query: String, page: Int) async throws -> [PlaylistTrack] {
                if fails { throw URLError(.badServerResponse) }
                return results
            }
        }
        let qq = FakeCatalog(platform: .qq, results: [
            PlaylistTrack(videoId: "1", title: "Song", artist: "Artist", durationSeconds: 180,
                          catalogIDs: [.qq: "1"]),
        ])
        let netease = FakeCatalog(platform: .netease, fails: true)
        let search = MusicLyricsSearch(catalogs: [qq, netease])
        let found = await search.candidates("Song", near: Self.track)
        XCTAssertEqual(found.map(\.id), ["qq:1"])
        let empty = await search.candidates("", near: Self.track)
        XCTAssertEqual(empty, [])
    }

    func testLyricsForCandidateUsesFetchClosure() async {
        let expected = Lyrics(lines: [LyricLine(time: 0, text: "One")], sourceLabel: "test")
        let search = MusicLyricsSearch(catalogs: [], lyricFetch: { _, _ in expected })
        let candidate = MusicLyricsCandidate(platform: .qq, songID: "1", title: "Song", artists: [])
        let found = await search.lyrics(for: candidate)
        XCTAssertEqual(found?.lines[0].text, "One")
    }
}
