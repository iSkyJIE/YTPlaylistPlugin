import Foundation
import XCTest
@testable import YTPlaylistCore

// Timeline reconciliation (pure, no network): the parsed/true
// duration governs the display; a stretched item (empty-stts itag
// 140, ~2x) is clamped and its end synthesized.
final class PlaybackTimelineTests: XCTestCase {

    func testAgreeingDurationsPassThrough() {
        // HLS path: item 258.72 vs trusted 259 — within tolerance.
        let r = reconciledPlayback(itemCurrentTime: 149, itemDuration: 258.72, trustedDuration: 259)
        XCTAssertEqual(r.displayTime, 149, accuracy: 0.001)
        XCTAssertEqual(r.displayDuration, 258.72, accuracy: 0.001)
        XCTAssertFalse(r.hasEnded)
    }

    func testDoubledDurationIsClampedAndEndsOnTime() {
        // The reported bug: 4:19 song shows 8:37, elapsed runs past
        // the true length into silence. Clamp to 259 and end there.
        let r = reconciledPlayback(itemCurrentTime: 298, itemDuration: 517.44, trustedDuration: 259)
        XCTAssertEqual(r.displayTime, 259, accuracy: 0.001)
        XCTAssertEqual(r.displayDuration, 259, accuracy: 0.001)
        XCTAssertTrue(r.hasEnded)
    }

    func testDoubledDurationBeforeTheEnd() {
        let r = reconciledPlayback(itemCurrentTime: 149, itemDuration: 517.44, trustedDuration: 259)
        XCTAssertEqual(r.displayTime, 149, accuracy: 0.001)
        XCTAssertEqual(r.displayDuration, 259, accuracy: 0.001)
        XCTAssertFalse(r.hasEnded)
    }

    func testNoTrustedDurationPassesThrough() {
        let r = reconciledPlayback(itemCurrentTime: 42, itemDuration: 300, trustedDuration: nil)
        XCTAssertEqual(r.displayTime, 42, accuracy: 0.001)
        XCTAssertEqual(r.displayDuration, 300, accuracy: 0.001)
        XCTAssertFalse(r.hasEnded)
    }

    func testUnknownItemDurationShowsTrustedTotal() {
        let r = reconciledPlayback(itemCurrentTime: 100, itemDuration: nil, trustedDuration: 259)
        XCTAssertEqual(r.displayTime, 100, accuracy: 0.001)
        XCTAssertEqual(r.displayDuration, 259, accuracy: 0.001)
        XCTAssertFalse(r.hasEnded)
    }

    func testShorterItemEndsEarly() {
        // Item genuinely shorter than the trusted length: report it.
        let r = reconciledPlayback(itemCurrentTime: 100, itemDuration: 120, trustedDuration: 259)
        XCTAssertEqual(r.displayTime, 100, accuracy: 0.001)
        XCTAssertEqual(r.displayDuration, 120, accuracy: 0.001)
        XCTAssertFalse(r.hasEnded)
    }

    func testToleranceEdge() {
        // 268 vs 259: diff 9s, within max(2s, 5% of 259 = 12.95s).
        let r = reconciledPlayback(itemCurrentTime: 10, itemDuration: 268, trustedDuration: 259)
        XCTAssertEqual(r.displayDuration, 268, accuracy: 0.001)
        XCTAssertFalse(r.hasEnded)
    }

    func testNaNTimeBecomesZero() {
        let r = reconciledPlayback(itemCurrentTime: .nan, itemDuration: 259, trustedDuration: 259)
        XCTAssertEqual(r.displayTime, 0, accuracy: 0.001)
        XCTAssertEqual(r.displayDuration, 259, accuracy: 0.001)
        XCTAssertFalse(r.hasEnded)
    }
}
