import Foundation
import XCTest
@testable import YTPlaylistCore

// Home sections (UI spec §1): resume → liked songs → liked
// collections → playlists → downloads → browse → history, each
// only when it has something to show; all empty + browse
// unloaded → [.empty].

final class HomeSectionsTests: XCTestCase {

    private func sections(
        hasResume: Bool = false,
        likedSongCount: Int = 0,
        likedCollectionCount: Int = 0,
        playlistCount: Int = 0,
        hasDownloads: Bool = false,
        historyCount: Int = 0,
        browseLoaded: Bool = false
    ) -> [HomeSection] {
        MusicHomeSections.sections(
            hasResume: hasResume,
            likedSongCount: likedSongCount,
            likedCollectionCount: likedCollectionCount,
            playlistCount: playlistCount,
            hasDownloads: hasDownloads,
            historyCount: historyCount,
            browseLoaded: browseLoaded
        )
    }

    func testEmptyWhenNothing() {
        XCTAssertEqual(sections(), [.empty])
    }

    func testFullOrder() {
        XCTAssertEqual(
            sections(hasResume: true, likedSongCount: 5, likedCollectionCount: 2,
                     playlistCount: 3, hasDownloads: true, historyCount: 4, browseLoaded: true),
            [.resume, .likedSongs, .likedCollections, .playlists, .downloads, .browse, .history])
    }

    func testZeroCountsOmitted() {
        XCTAssertEqual(
            sections(hasResume: true, playlistCount: 0, historyCount: 0, browseLoaded: true),
            [.resume, .browse])
        XCTAssertEqual(
            sections(likedSongCount: 0, likedCollectionCount: 0, playlistCount: 1),
            [.playlists])
    }

    func testBrowseAloneKeepsPageNonEmpty() {
        XCTAssertEqual(sections(browseLoaded: true), [.browse])
    }

    func testHistoryAloneKeepsPageNonEmpty() {
        XCTAssertEqual(sections(historyCount: 1), [.history])
    }

    func testDownloadsOnlyWithDownloads() {
        XCTAssertEqual(sections(hasDownloads: true), [.downloads])
        XCTAssertEqual(sections(hasDownloads: false), [.empty])
    }

    func testResumeFirstEvenWhenEverythingElsePresent() {
        let result = sections(hasResume: true, likedSongCount: 1, historyCount: 1)
        XCTAssertEqual(result.first, .resume)
        XCTAssertEqual(result, [.resume, .likedSongs, .history])
    }
}
