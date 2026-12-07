import Foundation
import XCTest
@testable import YTPlaylistCore

// Auto-sync throttle + merge + queue replacement (pure, no network).
final class PlaylistSyncTests: XCTestCase {

    private func track(_ id: String) -> PlaylistTrack {
        PlaylistTrack(videoId: id, title: "Track \(id)", durationSeconds: 200)
    }

    private func playlist(tracks: [PlaylistTrack], savedDate: Date, lastSyncAt: Date? = nil, source: PlaylistSource? = nil) -> SavedPlaylist {
        SavedPlaylist(
            playlistId: "PLTESTSYNC001", title: "Test List", sourceInput: "PLTESTSYNC001",
            declaredTotalCount: tracks.count, isComplete: true, tracks: tracks,
            savedDate: savedDate, lastSyncAt: lastSyncAt, source: source)
    }

    // MARK: - Throttle

    func testShouldAutoSyncAfterThirtyMinutes() {
        let now = Date()
        let list = playlist(tracks: [], savedDate: now.addingTimeInterval(-3600), lastSyncAt: now.addingTimeInterval(-31 * 60))
        XCTAssertTrue(list.shouldAutoSync(now: now))
    }

    func testShouldNotAutoSyncWithinThirtyMinutes() {
        let now = Date()
        let list = playlist(tracks: [], savedDate: now.addingTimeInterval(-3600), lastSyncAt: now.addingTimeInterval(-10 * 60))
        XCTAssertFalse(list.shouldAutoSync(now: now))
    }

    func testShouldAutoSyncExactlyAtThirtyMinutes() {
        let now = Date()
        let list = playlist(tracks: [], savedDate: now.addingTimeInterval(-3600), lastSyncAt: now.addingTimeInterval(-30 * 60))
        XCTAssertTrue(list.shouldAutoSync(now: now))
    }

    func testNeverSyncedFallsBackToSavedDate() {
        let now = Date()
        let fresh = playlist(tracks: [], savedDate: now.addingTimeInterval(-10 * 60), lastSyncAt: nil)
        XCTAssertFalse(fresh.shouldAutoSync(now: now))
        let stale = playlist(tracks: [], savedDate: now.addingTimeInterval(-40 * 60), lastSyncAt: nil)
        XCTAssertTrue(stale.shouldAutoSync(now: now))
    }

    // MARK: - Merge

    func testMergedReplacesTracksAndKeepsSaveDate() {
        let now = Date()
        let savedDate = now.addingTimeInterval(-86400)
        let old = playlist(tracks: [track("AAA"), track("BBB")], savedDate: savedDate, lastSyncAt: now.addingTimeInterval(-3600))
        let fresh = playlist(tracks: [track("BBB"), track("CCC")], savedDate: now, lastSyncAt: nil)
        let merged = old.merged(with: fresh, now: now)
        XCTAssertEqual(merged.tracks.map(\.videoId), ["BBB", "CCC"])
        XCTAssertEqual(merged.savedDate, savedDate)
        XCTAssertEqual(merged.lastSyncAt, now)
        XCTAssertEqual(merged.title, fresh.title)
        XCTAssertEqual(merged.playlistId, old.playlistId)
    }

    func testMergedPreservesSource() {
        let now = Date()
        let old = playlist(tracks: [], savedDate: now, source: .spotify)
        let fresh = playlist(tracks: [], savedDate: now, source: nil)
        XCTAssertEqual(old.merged(with: fresh, now: now).source, .spotify)
        let youtubeOld = playlist(tracks: [], savedDate: now, source: nil)
        let spotifyFresh = playlist(tracks: [], savedDate: now, source: .spotify)
        XCTAssertEqual(youtubeOld.merged(with: spotifyFresh, now: now).source, .spotify)
    }

    // MARK: - Queue replacement

    func testReplaceTracksKeepsCurrentTrack() {
        var queue = PlaybackQueue(tracks: [track("AAA"), track("BBB"), track("CCC")], startIndex: 1)
        XCTAssertTrue(queue.replaceTracks([track("BBB"), track("DDD"), track("EEE")]))
        XCTAssertEqual(queue.currentTrack?.videoId, "BBB")
        XCTAssertEqual(queue.currentIndex, 0)
        XCTAssertEqual(queue.tracks.map(\.videoId), ["BBB", "DDD", "EEE"])
        XCTAssertEqual(queue.order, [0, 1, 2])
    }

    func testReplaceTracksReportsRemovedCurrent() {
        var queue = PlaybackQueue(tracks: [track("AAA"), track("BBB")], startIndex: 0)
        XCTAssertFalse(queue.replaceTracks([track("CCC"), track("DDD")]))
        XCTAssertEqual(queue.tracks.map(\.videoId), ["CCC", "DDD"])
        XCTAssertEqual(queue.currentIndex, 0)
        XCTAssertEqual(queue.currentTrack?.videoId, "CCC")
    }

    func testReplaceTracksKeepsShuffleOrderAroundCurrent() {
        var queue = PlaybackQueue(tracks: [track("AAA"), track("BBB"), track("CCC"), track("DDD")], startIndex: 2)
        queue.toggleShuffle()
        XCTAssertTrue(queue.isShuffling)
        XCTAssertTrue(queue.replaceTracks([track("CCC"), track("EEE"), track("FFF"), track("GGG")]))
        XCTAssertEqual(queue.currentTrack?.videoId, "CCC")
        XCTAssertEqual(queue.order.first, queue.currentIndex)
        XCTAssertEqual(Set(queue.order), Set([0, 1, 2, 3]))
    }

    func testReplaceTracksWithEmptyListLeavesQueueUntouched() {
        var queue = PlaybackQueue(tracks: [track("AAA"), track("BBB")], startIndex: 1)
        XCTAssertFalse(queue.replaceTracks([]))
        XCTAssertEqual(queue.tracks.map(\.videoId), ["AAA", "BBB"])
        XCTAssertEqual(queue.currentIndex, 1)
    }
}
