import XCTest
@testable import YTPlaylistCore

// Playback history + resume points (Phase 4). Local files
// only — no network.

final class HistoryTests: XCTestCase {

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    private func track(_ id: String, duration: Double = 269) -> PlaylistTrack {
        PlaylistTrack(videoId: id, title: "晴天 \(id)", artist: "周杰伦", durationSeconds: duration, source: .qq)
    }

    func testRecordAndRecentOrder() async throws {
        let store = PlaybackHistoryStore(directory: tempDir())
        try await store.record(track: track("a"), position: 120)
        try await store.record(track: track("b"), position: 30)
        let recent = await store.recent()
        XCTAssertEqual(recent.count, 2)
        // Newest first.
        XCTAssertEqual(recent[0].track.videoId, "b")
        XCTAssertEqual(recent[1].track.videoId, "a")
        XCTAssertEqual(recent[0].lastPositionSeconds, 30, accuracy: 0.01)
    }

    func testRecordSameTrackMovesToFront() async throws {
        let store = PlaybackHistoryStore(directory: tempDir())
        try await store.record(track: track("a"), position: 10)
        try await store.record(track: track("b"), position: 20)
        try await store.record(track: track("a"), position: 100)
        let recent = await store.recent()
        XCTAssertEqual(recent.count, 2)
        XCTAssertEqual(recent[0].track.videoId, "a")
        XCTAssertEqual(recent[0].lastPositionSeconds, 100, accuracy: 0.01)
    }

    func testResumePosition() async throws {
        let store = PlaybackHistoryStore(directory: tempDir())
        let t = track("a", duration: 269)
        // Too early: no resume point.
        try await store.record(track: t, position: 5)
        let early = await store.resumePosition(for: t)
        XCTAssertNil(early)
        // Mid-song: resumes.
        try await store.record(track: t, position: 120)
        let mid = await store.resumePosition(for: t)
        XCTAssertEqual(mid ?? -1, 120, accuracy: 0.01)
        // Near the end: no resume point (the track is finished).
        try await store.record(track: t, position: 265)
        let late = await store.resumePosition(for: t)
        XCTAssertNil(late)
    }

    func testResumePositionUnknownTrack() async {
        let store = PlaybackHistoryStore(directory: tempDir())
        let resumed = await store.resumePosition(for: track("never-played"))
        XCTAssertNil(resumed)
    }

    func testCapAtFifty() async throws {
        let store = PlaybackHistoryStore(directory: tempDir())
        for i in 0..<60 {
            try await store.record(track: track("t\(i)"), position: 60)
        }
        let all = await store.recent(limit: 100)
        XCTAssertEqual(all.count, 50)
        // The newest survives.
        let newest = await store.recent()
        XCTAssertEqual(newest.first?.track.videoId, "t59")
    }

    func testPersistenceAcrossInstances() async throws {
        let dir = tempDir()
        let first = PlaybackHistoryStore(directory: dir)
        try await first.record(track: track("a"), position: 120)
        let second = PlaybackHistoryStore(directory: dir)
        let recent = await second.recent()
        XCTAssertEqual(recent.count, 1)
        let resumed = await second.resumePosition(for: track("a"))
        XCTAssertEqual(resumed ?? -1, 120, accuracy: 0.01)
    }

    func testClear() async throws {
        let store = PlaybackHistoryStore(directory: tempDir())
        try await store.record(track: track("a"), position: 120)
        try await store.clear()
        let recent = await store.recent()
        XCTAssertTrue(recent.isEmpty)
    }
}
