import XCTest
@testable import AlohaCore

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

    func testRepeatOneNextMovesOn() {
        var queue = PlaybackQueue(tracks: tracks(3))
        queue.cycleRepeatMode()
        queue.cycleRepeatMode() // off -> all -> one
        XCTAssertEqual(queue.repeatMode, .one)
        // Repeat One doesn't hold Next back (Yingxia
        // `MusicQueue.nextIndex`): Next moves on, and the song it
        // moves to is the one that repeats.
        XCTAssertEqual(queue.next()?.title, "Track 1")
        XCTAssertEqual(queue.next()?.title, "Track 2")
        // At the last track there is nowhere to move to.
        XCTAssertNil(queue.next(), "repeat one: no next past the last track")
        XCTAssertEqual(queue.currentTrack?.title, "Track 2")
        XCTAssertFalse(queue.hasNext)
    }

    func testRepeatOneHasNextMidQueue() {
        var queue = PlaybackQueue(tracks: tracks(3))
        queue.cycleRepeatMode()
        queue.cycleRepeatMode() // off -> all -> one
        XCTAssertTrue(queue.hasNext)
        XCTAssertFalse(queue.hasPrevious)
        _ = queue.next()
        XCTAssertTrue(queue.hasNext)
        XCTAssertTrue(queue.hasPrevious)
    }

    func testRepeatAllSingleTrackHasNoWrap() {
        // Yingxia `nextIndex`/`previousIndex` only wrap with more
        // than one track.
        var queue = PlaybackQueue(tracks: tracks(1))
        queue.cycleRepeatMode() // off -> all
        XCTAssertNil(queue.next())
        XCTAssertNil(queue.previous())
        XCTAssertFalse(queue.hasNext)
        XCTAssertFalse(queue.hasPrevious)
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

    // MARK: - Restore from a resume point (1.0.41)

    func testRestoreShuffledOrder() {
        var original = PlaybackQueue(tracks: tracks(10), startIndex: 3)
        original.toggleShuffle()
        let order = original.order
        XCTAssertTrue(original.isShuffling)
        XCTAssertEqual(order.first, 3, "current track stays first")

        var restored = PlaybackQueue(tracks: tracks(10), startIndex: 3, isShuffling: true, order: order)
        XCTAssertTrue(restored.isShuffling)
        XCTAssertEqual(restored.order, order, "the saved play order comes back")
        XCTAssertEqual(restored.currentTrack?.title, "Track 3")
        // Advancing follows the restored order, not playlist order.
        XCTAssertEqual(restored.next()?.videoId, tracks(10)[order[1]].videoId)
    }

    func testRestoreSequentialOrder() {
        var restored = PlaybackQueue(tracks: tracks(5), startIndex: 2, isShuffling: false, order: [0, 1, 2, 3, 4])
        XCTAssertFalse(restored.isShuffling)
        XCTAssertEqual(restored.currentTrack?.title, "Track 2")
        XCTAssertEqual(restored.next()?.title, "Track 3")
    }

    func testRestoreInvalidOrderFallsBackToSequential() {
        // Duplicated / short order: not a permutation, so the queue
        // plays in playlist order rather than trusting it.
        var restored = PlaybackQueue(tracks: tracks(4), startIndex: 1, isShuffling: true, order: [1, 1, 2])
        XCTAssertEqual(restored.order, [0, 1, 2, 3])
        XCTAssertEqual(restored.currentTrack?.title, "Track 1")
    }

    // MARK: - End stall (1.0.104, wave 2, G16)

    func testEndStallAtEnd() {
        XCTAssertTrue(MusicEndStall.isAtEnd(position: 258, duration: 260))
        XCTAssertTrue(MusicEndStall.isAtEnd(position: 257, duration: 260))
        XCTAssertFalse(MusicEndStall.isAtEnd(position: 256, duration: 260))
        XCTAssertFalse(MusicEndStall.isAtEnd(position: 2, duration: 2), "a song shorter than the margin never counts as at its end")
        XCTAssertFalse(MusicEndStall.isAtEnd(position: 100, duration: nil))
    }

    func testEndStallPastEnd() {
        XCTAssertTrue(MusicEndStall.isPastEnd(position: 263, duration: 260))
        XCTAssertFalse(MusicEndStall.isPastEnd(position: 262, duration: 260))
        XCTAssertFalse(MusicEndStall.isPastEnd(position: 260, duration: 260), "exactly at the end is not past it")
        XCTAssertFalse(MusicEndStall.isPastEnd(position: 100, duration: nil))
    }
}
