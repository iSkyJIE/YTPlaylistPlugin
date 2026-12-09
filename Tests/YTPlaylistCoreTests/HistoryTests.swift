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
        XCTAssertEqual(recent[0].track?.videoId, "b")
        XCTAssertEqual(recent[1].track?.videoId, "a")
        XCTAssertEqual(recent[0].lastPositionSeconds, 30, accuracy: 0.01)
    }

    func testRecordSameTrackMovesToFront() async throws {
        let store = PlaybackHistoryStore(directory: tempDir())
        try await store.record(track: track("a"), position: 10)
        try await store.record(track: track("b"), position: 20)
        try await store.record(track: track("a"), position: 100)
        let recent = await store.recent()
        XCTAssertEqual(recent.count, 2)
        XCTAssertEqual(recent[0].track?.videoId, "a")
        XCTAssertEqual(recent[0].lastPositionSeconds, 100, accuracy: 0.01)
    }

    func testResumePosition() async throws {
        let store = PlaybackHistoryStore(directory: tempDir())
        let t = track("a", duration: 269)
        // Barely started (Yingxia `PlaybackHistoryEntry.resumePosition`,
        // `PlaybackHistory.swift:165-168`: `resumePosition > 1`):
        // no resume point.
        try await store.record(track: t, position: 1)
        let early = await store.resumePosition(for: t)
        XCTAssertNil(early)
        // Mid-song: resumes.
        try await store.record(track: t, position: 120)
        let mid = await store.resumePosition(for: t)
        XCTAssertEqual(mid ?? -1, 120, accuracy: 0.01)
        // Finished (within 1 s of the end): restarts from 0.
        try await store.record(track: t, position: 268.5)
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
        XCTAssertEqual(newest.first?.track?.videoId, "t59")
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

    // MARK: - Collection entries (1.0.53, Yingxia MusicHistoryEntry)

    private func collection() -> MusicCollection {
        MusicCollection(
            kind: .playlist, platform: .qq, collectionID: "123",
            title: "粤语男声", subtitle: "腾讯音乐人", trackCount: 206)
    }

    func testRecordCollectionMovesToFront() async throws {
        let store = PlaybackHistoryStore(directory: tempDir())
        let c = collection()
        try await store.record(collection: c)
        var recent = await store.recent()
        XCTAssertEqual(recent.count, 1)
        XCTAssertEqual(recent[0].collection?.title, "粤语男声")
        XCTAssertNil(recent[0].track)
        XCTAssertEqual(recent[0].id, c.id)
        // A track recorded after it goes below, not above.
        try await store.record(track: track("a"), position: 10)
        recent = await store.recent()
        XCTAssertEqual(recent.count, 2)
        XCTAssertEqual(recent[0].track?.videoId, "a")
        XCTAssertEqual(recent[1].collection?.title, "粤语男声")
        // Re-recording the same collection moves it to the top,
        // once — no duplicate.
        try await store.record(collection: c)
        recent = await store.recent()
        XCTAssertEqual(recent.count, 2)
        XCTAssertEqual(recent[0].collection?.title, "粤语男声")
    }

    func testRecordPlayTrackPreservesPosition() async throws {
        let store = PlaybackHistoryStore(directory: tempDir())
        let t = track("a")
        try await store.record(track: t, position: 120)
        try await store.recordPlay(track: t)
        let recent = await store.recent()
        XCTAssertEqual(recent.count, 1)
        XCTAssertEqual(recent[0].track?.videoId, "a")
        XCTAssertEqual(recent[0].lastPositionSeconds, 120, accuracy: 0.01)
        // And the resume point still reads back.
        let resumed = await store.resumePosition(for: t)
        XCTAssertEqual(resumed ?? -1, 120, accuracy: 0.01)
    }

    func testOldFileWithoutCollectionDecodes() async throws {
        // A file saved before 1.0.53 has no collection key on its
        // entries: it reads as track-only, collection nil.
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let json = """
        {"entries":[{"track":{"videoId":"a","title":"晴天 a","artist":"周杰伦","durationSeconds":269,"source":"qq"},"lastPositionSeconds":120,"playedAt":"2026-12-08T00:00:00Z"}]}
        """
        try json.write(to: dir.appendingPathComponent("playback-history.json"), atomically: true, encoding: .utf8)
        let store = PlaybackHistoryStore(directory: dir)
        let recent = await store.recent()
        XCTAssertEqual(recent.count, 1)
        XCTAssertEqual(recent[0].track?.videoId, "a")
        XCTAssertNil(recent[0].collection)
    }

    func testResumePointCarriesCollection() async throws {
        let store = PlaybackHistoryStore(directory: tempDir())
        let c = collection()
        let p = PlaybackResumePoint(
            tracks: [track("a"), track("b")],
            currentIndex: 0,
            position: 30,
            savedAt: Date(timeIntervalSince1970: 1_700_000_000),
            source: "粤语男声",
            collection: c
        )
        try await store.saveResumePoint(p)
        let loaded = await store.resumePoint()
        XCTAssertEqual(loaded, p)
        XCTAssertEqual(loaded?.collection?.title, "粤语男声")
    }

    func testResumePointIsResumable() {
        // Yingxia shows the Continue card whenever a point exists
        // and no track is playing (`MusicView.swift:355`) — no
        // position gate. A point a few seconds in resumes there;
        // a point at 0 (the queue ended, then the listener
        // stopped) restarts the last track from the top.
        XCTAssertTrue(PlaybackResumePoint(tracks: [track("a")], currentIndex: 0, position: 5).isResumable)
        XCTAssertTrue(PlaybackResumePoint(tracks: [track("a")], currentIndex: 0, position: 0).isResumable)
        XCTAssertTrue(PlaybackResumePoint(tracks: [track("a")], currentIndex: 0, position: 120).isResumable)
        XCTAssertTrue(PlaybackResumePoint(tracks: [track("a")], currentIndex: 0, position: 265).isResumable)
        // No duration: any position resumes.
        let noDuration = PlaylistTrack(videoId: "x", title: "Live", durationSeconds: nil)
        XCTAssertTrue(PlaybackResumePoint(tracks: [noDuration], currentIndex: 0, position: 120).isResumable)
        // Empty queue: nothing to resume.
        XCTAssertFalse(PlaybackResumePoint(tracks: [], currentIndex: 0, position: 120).isResumable)
    }

    // (1.0.54, Task H) A saved list records by id, not by song.
    func testRecordSavedPlaylist() async throws {
        let store = PlaybackHistoryStore(directory: tempDir())
        try await store.record(savedPlaylistID: "PL123")
        let recent = await store.recent()
        XCTAssertEqual(recent.count, 1)
        XCTAssertEqual(recent[0].savedPlaylistID, "PL123")
        XCTAssertNil(recent[0].track)
        XCTAssertNil(recent[0].collection)
        XCTAssertEqual(recent[0].id, "saved:PL123")
        // Re-recording moves it to the front without duplicating.
        try await store.record(savedPlaylistID: "PL456")
        try await store.record(savedPlaylistID: "PL123")
        let reordered = await store.recent()
        XCTAssertEqual(reordered.count, 2)
        XCTAssertEqual(reordered[0].savedPlaylistID, "PL123")
    }

    // (1.0.54, Task H) A file saved before 1.0.54 has no
    // savedPlaylistID key and still decodes.
    func testOldHistoryFileDecodesWithoutSavedPlaylistID() throws {
        let json = "{\"entries\": [{\"lastPositionSeconds\": 0, \"playedAt\": \"2026-12-08T00:00:00Z\"}], \"resumePoint\": null}".data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(PlaybackHistory.self, from: json)
        XCTAssertEqual(decoded.entries.count, 1)
        XCTAssertNil(decoded.entries[0].savedPlaylistID)
    }
}
