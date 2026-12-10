import Foundation
import XCTest
@testable import AlohaCore

// Home sections (UI spec §1): resume → liked songs → liked
// collections → playlists → downloads → browse → history. Every
// section except `.downloads` only renders when it has something
// to show; `.downloads` always renders (1.0.83, audit item 11),
// so the home is never empty because of downloads alone —
// `sections()` with nothing else returns `[.downloads]`, and
// `.empty` is only the safety-net fallback inside `sections()`.

final class HomeSectionsTests: XCTestCase {

    private func sections(
        hasResume: Bool = false,
        likedSongCount: Int = 0,
        likedCollectionCount: Int = 0,
        playlistCount: Int = 0,
        historyCount: Int = 0,
        browseLoaded: Bool = false
    ) -> [HomeSection] {
        MusicHomeSections.sections(
            hasResume: hasResume,
            likedSongCount: likedSongCount,
            likedCollectionCount: likedCollectionCount,
            playlistCount: playlistCount,
            historyCount: historyCount,
            browseLoaded: browseLoaded
        )
    }

    func testDownloadsAlwaysPresent() {
        // (1.0.83) The downloads link is the only entry to the
        // cached-songs page, so it renders even with nothing
        // cached. Fails on the old code (which returned [.empty]).
        XCTAssertEqual(sections(), [.downloads])
        XCTAssertEqual(sections(hasResume: true), [.resume, .downloads])
    }

    func testFullOrder() {
        XCTAssertEqual(
            sections(hasResume: true, likedSongCount: 5, likedCollectionCount: 2,
                     playlistCount: 3, historyCount: 4, browseLoaded: true),
            [.resume, .likedSongs, .likedCollections, .playlists, .downloads, .browse, .history])
    }

    func testZeroCountsOmitted() {
        XCTAssertEqual(
            sections(hasResume: true, playlistCount: 0, historyCount: 0, browseLoaded: true),
            [.resume, .downloads, .browse])
        XCTAssertEqual(
            sections(likedSongCount: 0, likedCollectionCount: 0, playlistCount: 1),
            [.playlists, .downloads])
    }

    func testBrowseKeepsPageNonEmpty() {
        XCTAssertEqual(sections(browseLoaded: true), [.downloads, .browse])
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
