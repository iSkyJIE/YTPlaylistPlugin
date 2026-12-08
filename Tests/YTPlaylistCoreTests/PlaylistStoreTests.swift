import XCTest
@testable import YTPlaylistCore

// The store persists only metadata (videoId + title + artist + duration
// + cover). This test also asserts the stored file never contains an
// audio URL: the model has no such field, so a regression that added one
// would fail here.
final class PlaylistStoreTests: XCTestCase {

    private func makeStore() -> (PlaylistStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("YTPlaylistStoreTests-\(UUID().uuidString)", isDirectory: true)
        return (PlaylistStore(directory: dir), dir)
    }

    private func samplePlaylist(id: String = "PLTESTSTORE00000000000001") -> SavedPlaylist {
        SavedPlaylist(
            playlistId: id,
            title: "Test List",
            sourceInput: "https://www.youtube.com/playlist?list=\(id)",
            declaredTotalCount: 2,
            isComplete: true,
            tracks: [
                PlaylistTrack(videoId: "videoAAAAAAA01", title: "First", artist: "Someone", durationSeconds: 200, coverURLString: "https://i.ytimg.com/vi/videoAAAAAAA01/hqdefault.jpg"),
                PlaylistTrack(videoId: "videoAAAAAAA02", title: "Second", artist: nil, durationSeconds: nil, coverURLString: nil),
            ])
    }

    func testAddLoadRemoveRoundTrip() async throws {
        let (store, dir) = makeStore()
        let initiallyEmpty = await store.loadAll()
        XCTAssertTrue(initiallyEmpty.isEmpty)
        let added = try await store.add(samplePlaylist())
        XCTAssertEqual(added.count, 1)
        XCTAssertEqual(added[0].title, "Test List")
        XCTAssertEqual(added[0].tracks.count, 2)
        let loadedOnce = await store.loadAll()
        XCTAssertEqual(loadedOnce.count, 1)
        // Re-adding the same id replaces, not duplicates.
        let again = try await store.add(samplePlaylist())
        XCTAssertEqual(again.count, 1)
        let removed = try await store.remove(playlistId: samplePlaylist().playlistId)
        XCTAssertTrue(removed.isEmpty)
        let loadedAfterRemove = await store.loadAll()
        XCTAssertTrue(loadedAfterRemove.isEmpty)
        try FileManager.default.removeItem(at: dir)
    }

    func testStoredFileContainsNoAudioURL() async throws {
        let (store, dir) = makeStore()
        _ = try await store.add(samplePlaylist())
        let file = dir.appendingPathComponent("playlists.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains("googlevideo"), "audio URLs must never be persisted")
        XCTAssertFalse(text.contains("videoplayback"), "audio URLs must never be persisted")
        XCTAssertTrue(text.contains("videoAAAAAAA01"), "videoIds are stored")
        try FileManager.default.removeItem(at: dir)
    }

    func testNewestFirstOrdering() async throws {
        let (store, dir) = makeStore()
        _ = try await store.add(samplePlaylist(id: "PLTESTSTORE00000000000001"))
        _ = try await store.add(samplePlaylist(id: "PLTESTSTORE00000000000002"))
        let all = await store.loadAll()
        XCTAssertEqual(all.first?.playlistId, "PLTESTSTORE00000000000002")
        try FileManager.default.removeItem(at: dir)
    }

    func testRenamePersistsAndKeepsUpstreamTitle() async throws {
        let (store, dir) = makeStore()
        _ = try await store.add(samplePlaylist())
        let renamed = try await store.rename(playlistId: samplePlaylist().playlistId, newTitle: "My Renamed List")
        XCTAssertEqual(renamed.count, 1)
        XCTAssertEqual(renamed[0].displayTitle, "My Renamed List")
        // The upstream title is untouched — the rename lives in
        // customTitle, so a later refresh cannot undo it.
        XCTAssertEqual(renamed[0].title, "Test List")
        let loaded = await store.loadAll()
        XCTAssertEqual(loaded[0].displayTitle, "My Renamed List")
        XCTAssertEqual(loaded[0].customTitle, "My Renamed List")
        try FileManager.default.removeItem(at: dir)
    }

    func testRenameMissingIdIsNoop() async throws {
        let (store, dir) = makeStore()
        _ = try await store.add(samplePlaylist())
        let unchanged = try await store.rename(playlistId: "PLTESTSTORE00000000000099", newTitle: "Nope")
        XCTAssertEqual(unchanged.count, 1)
        XCTAssertEqual(unchanged[0].displayTitle, "Test List")
        try FileManager.default.removeItem(at: dir)
    }

    func testRenameSurvivesMergeWithFreshUpstream() async throws {
        let (store, dir) = makeStore()
        _ = try await store.add(samplePlaylist())
        _ = try await store.rename(playlistId: samplePlaylist().playlistId, newTitle: "My Renamed List")
        let saved = await store.loadAll()
        // A refresh brings a new upstream title and track list…
        let fresh = samplePlaylist()
        let merged = saved[0].merged(with: SavedPlaylist(
            playlistId: fresh.playlistId,
            title: "Upstream New Name",
            sourceInput: fresh.sourceInput,
            declaredTotalCount: fresh.declaredTotalCount,
            isComplete: fresh.isComplete,
            tracks: fresh.tracks))
        // …but the display name stays the rename.
        XCTAssertEqual(merged.title, "Upstream New Name")
        XCTAssertEqual(merged.displayTitle, "My Renamed List")
        XCTAssertEqual(merged.customTitle, "My Renamed List")
        try FileManager.default.removeItem(at: dir)
    }
}
