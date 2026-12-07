import XCTest
@testable import YTPlaylistCore

final class PlaybackQueueTests: XCTestCase {

    private func tracks(_ count: Int) -> [PlaylistTrack] {
        (0..<count).map { PlaylistTrack(videoId: "video\($0)", title: "Track \($0)") }
    }

    func testSequentialNextAndEnd() {
        var queue = PlaybackQueue(tracks: tracks(3))
        XCTAssertEqual(queue.currentTrack?.title, "Track 0")
        XCTAssertEqual(queue.next()?.title, "Track 1")
        XCTAssertEqual(queue.next()?.title, "Track 2")
        XCTAssertNil(queue.next(), "repeat off: the end stops playback")
        XCTAssertEqual(queue.currentTrack?.title, "Track 2")
    }

    func testPreviousAtStart() {
        var queue = PlaybackQueue(tracks: tracks(3))
        XCTAssertNil(queue.previous())
        _ = queue.next()
        XCTAssertEqual(queue.previous()?.title, "Track 0")
    }

    func testRepeatAllLoops() {
        var queue = PlaybackQueue(tracks: tracks(2))
        queue.cycleRepeatMode() // off -> all
        XCTAssertEqual(queue.repeatMode, .all)
        _ = queue.next()
        XCTAssertEqual(queue.next()?.title, "Track 0", "loops back to the first track")
        XCTAssertEqual(queue.previous()?.title, "Track 1", "previous wraps to the last track")
    }

    func testRepeatOneStays() {
        var queue = PlaybackQueue(tracks: tracks(3))
        queue.cycleRepeatMode()
        queue.cycleRepeatMode() // off -> all -> one
        XCTAssertEqual(queue.repeatMode, .one)
        XCTAssertEqual(queue.next()?.title, "Track 0")
        XCTAssertEqual(queue.next()?.title, "Track 0")
    }

    func testShuffleKeepsCurrentFirstAndCoversAll() {
        var queue = PlaybackQueue(tracks: tracks(10), startIndex: 3)
        queue.toggleShuffle()
        XCTAssertTrue(queue.isShuffling)
        XCTAssertEqual(queue.order.first, 3, "current track stays first")
        XCTAssertEqual(Set(queue.order), Set(0..<10), "every track appears exactly once")
        XCTAssertEqual(queue.currentTrack?.title, "Track 3")
        queue.toggleShuffle()
        XCTAssertFalse(queue.isShuffling)
        XCTAssertEqual(queue.order, Array(0..<10), "playlist order is restored")
        XCTAssertEqual(queue.currentTrack?.title, "Track 3")
    }

    func testJump() {
        var queue = PlaybackQueue(tracks: tracks(5))
        XCTAssertEqual(queue.jump(to: 4)?.title, "Track 4")
        XCTAssertNil(queue.jump(to: 99))
        XCTAssertEqual(queue.currentTrack?.title, "Track 4", "failed jump keeps position")
    }

    func testEmptyQueue() {
        var queue = PlaybackQueue(tracks: [])
        XCTAssertNil(queue.currentTrack)
        XCTAssertNil(queue.next())
        XCTAssertNil(queue.previous())
    }

    func testQueuePosition() {
        var queue = PlaybackQueue(tracks: tracks(5))
        XCTAssertEqual(queue.queuePosition.index, 1)
        XCTAssertEqual(queue.queuePosition.total, 5)
        queue.next()
        XCTAssertEqual(queue.queuePosition.index, 2)
        queue.jump(to: 4)
        XCTAssertEqual(queue.queuePosition.index, 5)
        XCTAssertEqual(PlaybackQueue(tracks: []).queuePosition.total, 0)
    }
}
