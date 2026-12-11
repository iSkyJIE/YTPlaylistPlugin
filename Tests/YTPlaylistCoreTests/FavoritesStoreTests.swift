import Foundation
import XCTest
@testable import AlohaCore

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

    // MARK: Liked artists (1.0.107, Yingxia #5389)

    func testArtistLikeUnlikeToggle() async throws {
        let store = FavoritesStore(directory: temporaryDirectory())
        let artist = MusicLikedArtist(name: "周杰伦")
        let initiallyLiked = await store.isLiked(artist: "周杰伦")
        XCTAssertFalse(initiallyLiked)

        let (liked, isLiked) = try await store.toggle(artist: artist)
        XCTAssertTrue(isLiked)
        XCTAssertEqual(liked.artists.map(\.name), ["周杰伦"])
        let likedNow = await store.isLiked(artist: "周杰伦")
        XCTAssertTrue(likedNow)

        // Newest first: a second like goes to the top.
        let (two, _) = try await store.toggle(artist: MusicLikedArtist(name: "Taylor Swift"))
        XCTAssertEqual(two.artists.map(\.name), ["Taylor Swift", "周杰伦"])

        let (unliked, isLikedNow) = try await store.toggle(artist: artist)
        XCTAssertFalse(isLikedNow)
        XCTAssertEqual(unliked.artists.map(\.name), ["Taylor Swift"])
    }

    func testArtistIdentityFoldsWidthAndCase() async throws {
        // One artist however the catalogs spell the name
        // (Yingxia `MusicLikedArtist.key`): full-width and case
        // variants are the same like, not a second one.
        let store = FavoritesStore(directory: temporaryDirectory())
        _ = try await store.toggle(artist: MusicLikedArtist(name: "Ｊａｙ"))
        let folded = await store.isLiked(artist: "jay")
        XCTAssertTrue(folded)
        let (unliked, isLiked) = try await store.toggle(artist: MusicLikedArtist(name: "JAY"))
        XCTAssertFalse(isLiked)
        XCTAssertEqual(unliked.artists.count, 0)
    }

    func testArtistArtworkKeptOnceFound() async throws {
        let store = FavoritesStore(directory: temporaryDirectory())
        let picture = URL(string: "https://example.com/jay.jpg")!
        // Not liked yet: nothing is kept.
        let before = try await store.setArtwork(picture, forArtist: "周杰伦")
        XCTAssertEqual(before.artists.count, 0)

        _ = try await store.toggle(artist: MusicLikedArtist(name: "周杰伦"))
        let kept = try await store.setArtwork(picture, forArtist: "周杰伦")
        XCTAssertEqual(kept.artists.first?.artwork, picture)
        // The same picture again changes nothing.
        let again = try await store.setArtwork(picture, forArtist: "周杰伦")
        XCTAssertEqual(again.artists.first?.artwork, picture)
        // And it persists.
        let reloaded = await store.load()
        XCTAssertEqual(reloaded.artists.first?.artwork, picture)
    }

    func testOldFavoritesFileWithoutArtistsStillReads() async throws {
        // A favorites.json written before 1.0.107 has no `artists`
        // key; the liked songs in it must survive the upgrade.
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let old = #"{"collections":[],"tracks":[]}"#
        try old.data(using: .utf8)!.write(to: directory.appendingPathComponent("favorites.json"))
        let store = FavoritesStore(directory: directory)
        let favorites = await store.load()
        XCTAssertEqual(favorites.artists.count, 0)
        _ = try await store.like(track: track("001"))
        _ = try await store.toggle(artist: MusicLikedArtist(name: "周杰伦"))
        let after = await store.load()
        XCTAssertEqual(after.tracks.count, 1)
        XCTAssertEqual(after.artists.count, 1)
    }
}
