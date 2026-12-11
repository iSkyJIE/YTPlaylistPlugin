import XCTest
@testable import AlohaCore

// The store persists only metadata (videoId + title + artist + duration
// + cover). This test also asserts the stored file never contains an
// audio URL: the model has no such field, so a regression that added one
// would fail here.
final class PlaylistStoreTests: XCTestCase {

    private func makeStore() -> (PlaylistStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlohaStoreTests-\(UUID().uuidString)", isDirectory: true)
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

    // MARK: Collage cover (1.0.112)

    private func collageTrack(_ id: String, cover: String?) -> PlaylistTrack {
        PlaylistTrack(videoId: id, title: id, coverURLString: cover)
    }

    func testCollageCoverURLsFirstFourDistinct() {
        let tracks = [
            collageTrack("a", cover: "https://img/a.jpg"),
            collageTrack("b", cover: nil),
            collageTrack("c", cover: "https://img/a.jpg"),
            collageTrack("d", cover: "https://img/d.jpg"),
            collageTrack("e", cover: "https://img/e.jpg"),
            collageTrack("f", cover: "https://img/f.jpg"),
            collageTrack("g", cover: "https://img/g.jpg"),
        ]
        XCTAssertEqual(
            PlaylistCollage.coverURLs(tracks: tracks).map(\.absoluteString),
            ["https://img/a.jpg", "https://img/d.jpg", "https://img/e.jpg", "https://img/f.jpg"])
        XCTAssertTrue(PlaylistCollage.coverURLs(tracks: [collageTrack("x", cover: nil)]).isEmpty)
    }

    func testCollageCandidateOnlyYouTubeSpotifyImports() {
        func list(id: String, source: PlaylistSource?) -> SavedPlaylist {
            SavedPlaylist(playlistId: id, title: "T", sourceInput: "", isComplete: true, tracks: [], source: source)
        }
        XCTAssertTrue(PlaylistCollage.isCandidate(list(id: "PL123", source: nil)))
        XCTAssertTrue(PlaylistCollage.isCandidate(list(id: "PL123", source: .youtube)))
        XCTAssertTrue(PlaylistCollage.isCandidate(list(id: "37i9dQ", source: .spotify)))
        XCTAssertFalse(PlaylistCollage.isCandidate(list(id: "local-abc", source: .youtube)))
        XCTAssertFalse(PlaylistCollage.isCandidate(list(id: "local-imported-abc", source: .qq)))
        XCTAssertFalse(PlaylistCollage.isCandidate(list(id: "123", source: .netease)))
    }

    func testCollageLayoutTilesCoverUnitSquare() {
        XCTAssertTrue(PlaylistCollage.layout(count: 0).isEmpty)
        for count in 1...4 {
            let tiles = PlaylistCollage.layout(count: count)
            XCTAssertEqual(tiles.count, count)
            let area = tiles.reduce(0) { $0 + $1.width * $1.height }
            XCTAssertEqual(area, 1, accuracy: 0.0001, "count \(count)")
            for tile in tiles {
                XCTAssertGreaterThanOrEqual(tile.x, 0)
                XCTAssertGreaterThanOrEqual(tile.y, 0)
                XCTAssertLessThanOrEqual(tile.x + tile.width, 1.0001)
                XCTAssertLessThanOrEqual(tile.y + tile.height, 1.0001)
            }
        }
        // Four is the 2x2 Jack asked for, in reading order.
        XCTAssertEqual(PlaylistCollage.layout(count: 4).map { [$0.x, $0.y] },
                       [[0, 0], [0.5, 0], [0, 0.5], [0.5, 0.5]])
    }
}
