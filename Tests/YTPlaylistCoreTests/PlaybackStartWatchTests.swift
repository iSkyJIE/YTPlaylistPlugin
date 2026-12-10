import Foundation
import XCTest
@testable import AlohaCore

// The start watchdog's decision table (1.0.86): when a set item that never
// sounded counts as stalled — Yingxia `MusicPlaybackSession.setItem`'s
// `startWatch` (App/MusicPlaybackSession.swift:911-916, baseline 36053c0)
// and `statusChanged` (:1414-1419). Pure logic, so these run on Linux with
// no player. They pin the new contract; there is no old decision table to
// fail against (the old code had no watchdog at all).

final class PlaybackStartWatchTests: XCTestCase {

    func testWaitingNoProgressFullWindowIsStalled() {
        let watch = PlaybackStartWatch()
        XCTAssertTrue(watch.isStalled(state: .waiting, itemTime: 0, elapsedSeconds: 10))
        XCTAssertTrue(watch.isStalled(state: .waiting, itemTime: 0.4, elapsedSeconds: 12))
    }

    func testTooEarlyIsNotStalled() {
        let watch = PlaybackStartWatch()
        XCTAssertFalse(watch.isStalled(state: .waiting, itemTime: 0, elapsedSeconds: 9.9))
    }

    func testPlayingNeverCounts() {
        let watch = PlaybackStartWatch()
        XCTAssertFalse(watch.isStalled(state: .playing, itemTime: 0, elapsedSeconds: 10))
        XCTAssertFalse(watch.isStalled(state: .playing, itemTime: 0, elapsedSeconds: 60))
    }

    func testPausedNeverCounts() {
        // A user pause inside the window must not count as failure
        // (Yingxia's watch guard also requires `player.rate > 0`).
        let watch = PlaybackStartWatch()
        XCTAssertFalse(watch.isStalled(state: .paused, itemTime: 0, elapsedSeconds: 10))
        XCTAssertFalse(watch.isStalled(state: .paused, itemTime: 0, elapsedSeconds: 60))
    }

    func testProgressCountsAsStarted() {
        let watch = PlaybackStartWatch()
        // 1 s or more of clock movement counts as started, even while
        // the player still reports waiting.
        XCTAssertFalse(watch.isStalled(state: .waiting, itemTime: 1.0, elapsedSeconds: 10))
        XCTAssertFalse(watch.isStalled(state: .waiting, itemTime: 1.5, elapsedSeconds: 10))
        // Just under 1 s does not.
        XCTAssertTrue(watch.isStalled(state: .waiting, itemTime: 0.9, elapsedSeconds: 10))
    }

    func testResumeSeekCountsAsStarted() {
        // A resume seek jumps the clock far past the arming point at
        // once; the watch must not fire on a resumed track.
        let watch = PlaybackStartWatch(armedItemTime: 0)
        XCTAssertFalse(watch.isStalled(state: .waiting, itemTime: 120, elapsedSeconds: 10))
    }

    func testCustomWindow() {
        let watch = PlaybackStartWatch(windowSeconds: 5)
        XCTAssertFalse(watch.isStalled(state: .waiting, itemTime: 0, elapsedSeconds: 4.9))
        XCTAssertTrue(watch.isStalled(state: .waiting, itemTime: 0, elapsedSeconds: 5))
    }
}
