import XCTest
@testable import AlohaCore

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

    // MARK: - Resume point (1.0.41, Yingxia MusicResumePoint)

    private func point() -> PlaybackResumePoint {
        // Fixed savedAt (on a second boundary, so the ISO-8601
        // round-trip is exact): two `point()` calls must compare
        // equal, and a default `Date()` would differ by
        // microseconds between the save and the expectation.
        PlaybackResumePoint(
            tracks: [track("a"), track("b"), track("c")],
            currentIndex: 1,
            position: 120,
            savedAt: Date(timeIntervalSince1970: 1_700_000_000),
            isShuffling: true,
            order: [1, 2, 0],
            source: "音乐"
        )
    }

    func testResumePointRoundTrip() async throws {
        let store = PlaybackHistoryStore(directory: tempDir())
        try await store.saveResumePoint(point())
        let loaded = await store.resumePoint()
        XCTAssertEqual(loaded, point())
        XCTAssertEqual(loaded?.currentTrack?.videoId, "b")
        XCTAssertEqual(loaded?.source, "音乐")
    }

    func testResumePointOldFileDecodesNil() async throws {
        // A file saved before 1.0.41 has no resumePoint key.
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let json = """
        {"entries":[{"track":{"videoId":"a","title":"晴天 a","artist":"周杰伦","durationSeconds":269,"source":"qq"},"lastPositionSeconds":120,"playedAt":"2026-12-08T00:00:00Z"}]}
        """
        try json.write(to: dir.appendingPathComponent("playback-history.json"), atomically: true, encoding: .utf8)
        let store = PlaybackHistoryStore(directory: dir)
        let point = await store.resumePoint()
        XCTAssertNil(point)
        let recent = await store.recent()
        XCTAssertEqual(recent.count, 1)
    }

    func testRecordPreservesResumePoint() async throws {
        let store = PlaybackHistoryStore(directory: tempDir())
        try await store.saveResumePoint(point())
        try await store.record(track: track("d"), position: 45)
        let kept = await store.resumePoint()
        XCTAssertEqual(kept, point())
    }

    func testClearClearsResumePoint() async throws {
        let store = PlaybackHistoryStore(directory: tempDir())
        try await store.saveResumePoint(point())
        try await store.clear()
        let cleared = await store.resumePoint()
        XCTAssertNil(cleared)
    }

    func testSaveResumePointNoOpWhenUnchanged() async throws {
        let store = PlaybackHistoryStore(directory: tempDir())
        try await store.saveResumePoint(point())
        // Same point again: no rewrite, still loads.
        try await store.saveResumePoint(point())
        let kept = await store.resumePoint()
        XCTAssertEqual(kept, point())
    }

    func testResumePointIsResumable() {
        // Too early: not a resume point.
        XCTAssertFalse(PlaybackResumePoint(tracks: [track("a")], currentIndex: 0, position: 5).isResumable)
        // Mid-song: resumes.
        XCTAssertTrue(PlaybackResumePoint(tracks: [track("a")], currentIndex: 0, position: 120).isResumable)
        // Near the end: the track is finished.
        XCTAssertFalse(PlaybackResumePoint(tracks: [track("a")], currentIndex: 0, position: 265).isResumable)
        // No duration: any position past 10 s resumes.
        let noDuration = PlaylistTrack(videoId: "x", title: "Live", durationSeconds: nil)
        XCTAssertTrue(PlaybackResumePoint(tracks: [noDuration], currentIndex: 0, position: 120).isResumable)
        // Empty queue: nothing to resume.
        XCTAssertFalse(PlaybackResumePoint(tracks: [], currentIndex: 0, position: 120).isResumable)
    }
}
