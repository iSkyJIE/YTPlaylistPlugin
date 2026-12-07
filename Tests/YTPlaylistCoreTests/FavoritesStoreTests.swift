import Foundation
import XCTest
@testable import YTPlaylistCore

// Favorites persistence: like / unlike / toggle, reload from disk,
// and a corrupt file reading as empty (never crashing the plugin).
// Actor calls are hoisted out of the XCTAssert autoclosures —
// `await` is not allowed inside them.

final class FavoritesStoreTests: XCTestCase {

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("FavoritesStoreTests-\(UUID().uuidString)")
    }

    private func track(_ id: String, platform: PlaylistSource = .qq) -> PlaylistTrack {
        PlaylistTrack(videoId: id, title: "Song \(id)", artist: "Artist",
                      durationSeconds: 180, source: platform,
                      catalogIDs: [MusicPlatform(rawValue: platform.rawValue)!: id])
    }

    func testLikeUnlikeToggle() async throws {
        let store = FavoritesStore(directory: temporaryDirectory())
        let song = track("001")
        let initiallyLiked = await store.isLiked(track: song)
        XCTAssertFalse(initiallyLiked)

        let (liked, isLiked) = try await store.toggle(track: song)
        XCTAssertTrue(isLiked)
        XCTAssertEqual(liked.tracks.count, 1)
        let likedNow = await store.isLiked(track: song)
        XCTAssertTrue(likedNow)

        // Liking twice does not duplicate.
        let again = try await store.like(track: song)
        XCTAssertEqual(again.tracks.count, 1)

        let (unliked, isLikedNow) = try await store.toggle(track: song)
        XCTAssertFalse(isLikedNow)
        XCTAssertEqual(unliked.tracks.count, 0)
        let likedAfter = await store.isLiked(track: song)
        XCTAssertFalse(likedAfter)
    }

    func testTrackIdentityIsPlatformScoped() async throws {
        let store = FavoritesStore(directory: temporaryDirectory())
        // Same bare ID on two platforms is two different songs.
        _ = try await store.like(track: track("001", platform: .qq))
        _ = try await store.like(track: track("001", platform: .netease))
        let favorites = await store.load()
        XCTAssertEqual(favorites.tracks.count, 2)
        let qqLiked = await store.isLiked(track: track("001", platform: .qq))
        XCTAssertTrue(qqLiked)
        let kuwoLiked = await store.isLiked(track: track("001", platform: .kuwo))
        XCTAssertFalse(kuwoLiked)
    }

    func testCollectionLikeUnlike() async throws {
        let store = FavoritesStore(directory: temporaryDirectory())
        let album = MusicCollection(kind: .album, platform: .netease, collectionID: "18909", title: "Album")
        let initiallyLiked = await store.isLiked(collection: album)
        XCTAssertFalse(initiallyLiked)
        let (liked, isLiked) = try await store.toggle(collection: album)
        XCTAssertTrue(isLiked)
        XCTAssertEqual(liked.collections.count, 1)
        let (unliked, isLikedNow) = try await store.toggle(collection: album)
        XCTAssertFalse(isLikedNow)
        XCTAssertEqual(unliked.collections.count, 0)
    }

    func testPersistsAcrossInstances() async throws {
        let directory = temporaryDirectory()
        let first = FavoritesStore(directory: directory)
        _ = try await first.like(track: track("001"))
        _ = try await first.like(collection: MusicCollection(
            kind: .playlist, platform: .qq, collectionID: "123", title: "List"))
        // A new store over the same directory sees the same likes.
        let second = FavoritesStore(directory: directory)
        let favorites = await second.load()
        XCTAssertEqual(favorites.tracks.count, 1)
        XCTAssertEqual(favorites.collections.count, 1)
        XCTAssertEqual(favorites.tracks[0].videoId, "001")
    }

    func testCorruptFileReadsAsEmpty() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // swiftlint:disable:next force_unwrapping
        try "{not json".data(using: .utf8)!.write(to: directory.appendingPathComponent("favorites.json"))
        let store = FavoritesStore(directory: directory)
        let favorites = await store.load()
        XCTAssertEqual(favorites.tracks.count, 0)
        XCTAssertEqual(favorites.collections.count, 0)
        // And liking still works afterwards.
        _ = try await store.like(track: track("001"))
        let after = await store.load()
        XCTAssertEqual(after.tracks.count, 1)
    }
}
