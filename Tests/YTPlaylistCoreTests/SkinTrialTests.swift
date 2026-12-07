import Foundation
import XCTest
@testable import YTPlaylistCore

// Pro skin trials (Yingxia `MusicSkinAccess`, UI spec §6): glass
// and studio are Pro with 3 free tries each, counted per style;
// standard and turntable are free, always.

final class SkinTrialTests: XCTestCase {

    func testFreeTriesConstant() {
        XCTAssertEqual(MusicSkinAccess.freeTries, 3)
    }

    func testProStyles() {
        XCTAssertTrue(MusicSkinAccess.isProStyle(.glass))
        XCTAssertTrue(MusicSkinAccess.isProStyle(.studio))
        XCTAssertFalse(MusicSkinAccess.isProStyle(.standard))
        XCTAssertFalse(MusicSkinAccess.isProStyle(.turntable))
    }

    func testTriesRemainingPerStyle() {
        XCTAssertEqual(MusicSkinAccess.triesRemaining(for: .glass, used: [:]), 3)
        XCTAssertEqual(MusicSkinAccess.triesRemaining(for: .glass, used: ["glass": 1]), 2)
        XCTAssertEqual(MusicSkinAccess.triesRemaining(for: .glass, used: ["glass": 3]), 0)
        XCTAssertEqual(MusicSkinAccess.triesRemaining(for: .glass, used: ["glass": 9]), 0)
        // Counters are per style: studio uses do not touch glass.
        XCTAssertEqual(MusicSkinAccess.triesRemaining(for: .glass, used: ["studio": 3]), 3)
        XCTAssertEqual(MusicSkinAccess.triesRemaining(for: .studio, used: ["studio": 2]), 1)
        // Free styles never run out.
        XCTAssertEqual(MusicSkinAccess.triesRemaining(for: .standard, used: [:]), Int.max)
        XCTAssertEqual(MusicSkinAccess.triesRemaining(for: .turntable, used: ["turntable": 99]), Int.max)
    }

    func testRecordUseCountsProStyles() {
        let first = MusicSkinAccess.recordUse(for: .glass, used: [:])
        XCTAssertEqual(first, ["glass": 1])
        let second = MusicSkinAccess.recordUse(for: .glass, used: first ?? [:])
        XCTAssertEqual(second, ["glass": 2])
        let third = MusicSkinAccess.recordUse(for: .glass, used: second ?? [:])
        XCTAssertEqual(third, ["glass": 3])
        // Third use spent the last try: the fourth returns nil.
        XCTAssertNil(MusicSkinAccess.recordUse(for: .glass, used: third ?? [:]))
        // Other styles are untouched by glass uses.
        XCTAssertEqual(MusicSkinAccess.triesRemaining(for: .studio, used: third ?? [:]), 3)
    }

    func testRecordUseIgnoresFreeStyles() {
        let used = ["glass": 1]
        XCTAssertEqual(MusicSkinAccess.recordUse(for: .standard, used: used), used)
        XCTAssertEqual(MusicSkinAccess.recordUse(for: .turntable, used: used), used)
    }

    func testRecordUseDoesNotMutateInput() {
        let used = ["glass": 1]
        let next = MusicSkinAccess.recordUse(for: .glass, used: used)
        XCTAssertEqual(used, ["glass": 1])
        XCTAssertEqual(next, ["glass": 2])
    }
}
