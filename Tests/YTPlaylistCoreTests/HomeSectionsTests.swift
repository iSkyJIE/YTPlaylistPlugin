import Foundation
import XCTest
@testable import AlohaCore

// Home sections (UI spec §1): resume → liked songs → liked
// collections → liked artists → downloads → playlists → browse
// → history. (1.0.110) Downloads sits above playlists, per Jack
// (2026-12-10 23:14 HST); Yingxia has them the other way round.
// Every section except `.downloads` only renders when it has
// something to show; `.downloads` always renders (1.0.83, audit
// item 11).
// The downloads *link* is not the downloads *library*: with
// nothing else to show, `sections()` returns
// `[.downloads, .empty]` (1.0.98 G5, Yingxia
// `App/MusicView.swift:437`) — the link stays, and the empty
// state renders after it. `.empty` is the safety-net fallback
// inside `sections()`.

final class HomeSectionsTests: XCTestCase {

    private func sections(
        hasResume: Bool = false,
        likedSongCount: Int = 0,
        likedCollectionCount: Int = 0,
        likedArtistCount: Int = 0,
        playlistCount: Int = 0,
        historyCount: Int = 0,
        browseLoaded: Bool = false,
        browseHasShelves: Bool = false,
        browseLoading: Bool = false
    ) -> [HomeSection] {
        MusicHomeSections.sections(
            hasResume: hasResume,
            likedSongCount: likedSongCount,
            likedCollectionCount: likedCollectionCount,
            likedArtistCount: likedArtistCount,
            playlistCount: playlistCount,
            historyCount: historyCount,
            browseLoaded: browseLoaded,
            browseHasShelves: browseHasShelves,
            browseLoading: browseLoading
        )
    }

    func testDownloadsAlwaysPresent() {
        // (1.0.83) The downloads link is the only entry to the
        // cached-songs page, so it renders even with nothing
        // cached. (1.0.98 G5) The link is not the library: with
        // nothing cached the empty state renders after it.
        XCTAssertEqual(sections(), [.downloads, .empty])
        XCTAssertEqual(sections(hasResume: true), [.resume, .downloads])
    }

    func testFullOrder() {
        XCTAssertEqual(
            sections(hasResume: true, likedSongCount: 5, likedCollectionCount: 2,
                     playlistCount: 3, historyCount: 4, browseLoaded: true),
            [.resume, .likedSongs, .likedCollections, .downloads, .playlists, .browse, .history])
    }

    func testLikedArtistsBetweenCollectionsAndPlaylists() {
        // (1.0.107, Yingxia #5389: `App/MusicView.swift:458-466`)
        // Liked Artists sits after liked collections, before
        // playlists, and only once an artist is liked.
        // (1.0.110) Downloads now sits between liked artists and
        // playlists (Jack's order).
        XCTAssertEqual(
            sections(likedSongCount: 1, likedCollectionCount: 1, likedArtistCount: 2, playlistCount: 1),
            [.likedSongs, .likedCollections, .likedArtists, .downloads, .playlists])
        XCTAssertEqual(
            sections(likedArtistCount: 1),
            // Liked artists are not in Yingxia's empty formula
            // either (`App/MusicView.swift:437`): the link renders
            // and the empty state still follows, as with liked
            // songs and collections.
            [.likedArtists, .downloads, .empty])
        XCTAssertEqual(
            sections(likedArtistCount: 0, playlistCount: 1),
            [.downloads, .playlists])
    }

    func testZeroCountsOmitted() {
        XCTAssertEqual(
            sections(hasResume: true, playlistCount: 0, historyCount: 0, browseLoaded: true),
            [.resume, .downloads, .browse])
        XCTAssertEqual(
            sections(likedSongCount: 0, likedCollectionCount: 0, playlistCount: 1),
            [.downloads, .playlists])
    }

    func testBrowseKeepsPageNonEmpty() {
        // A browse section WITH shelves keeps the page non-empty.
        XCTAssertEqual(sections(browseLoaded: true, browseHasShelves: true), [.downloads, .browse])
        // (1.0.98 G5) A rendered browse section with no shelves
        // does not: Yingxia's empty formula counts settled
        // browse with no shelves as empty.
        XCTAssertEqual(sections(browseLoaded: true), [.downloads, .browse, .empty])
    }

    func testHistoryKeepsPageNonEmpty() {
        XCTAssertEqual(sections(historyCount: 1), [.downloads, .history])
    }

    func testResumeFirstEvenWhenEverythingElsePresent() {
        let result = sections(hasResume: true, likedSongCount: 1, historyCount: 1)
        XCTAssertEqual(result.first, .resume)
        XCTAssertEqual(result, [.resume, .likedSongs, .downloads, .history])
    }
}
