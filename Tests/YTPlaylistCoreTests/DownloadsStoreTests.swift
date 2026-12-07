import Foundation
import XCTest
@testable import YTPlaylistCore

// Downloads store: save / refresh / delete / file URLs, all on a
// caller-supplied directory. Network is never touched here: the
// source URLs are local files.

final class DownloadsStoreTests: XCTestCase {

    private func tempDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadsStoreTests-\(UUID().uuidString)")
    }

    private func writeSource(_ name: String, bytes: [UInt8]) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadsStoreTests-src-\(UUID().uuidString)-\(name)")
        try Data(bytes).write(to: url)
        return url
    }

    func testFileNameSanitisation() {
        XCTAssertEqual(
            DownloadsStore.fileName(for: "abc123", sourceURL: URL(string: "https://example.com/a.mp3")!),
            "abc123.mp3")
        XCTAssertEqual(
            DownloadsStore.fileName(for: "a/b?c=d", sourceURL: URL(string: "https://example.com/a")!),
            "a_b_c_d.m4a")
        XCTAssertEqual(
            DownloadsStore.fileName(for: "///", sourceURL: URL(string: "https://example.com/a.FLAC")!),
            "track.flac")
        XCTAssertEqual(
            DownloadsStore.fileName(for: "song-1_2", sourceURL: URL(string: "https://example.com/a.wav")!),
            "song-1_2.wav")
    }

    func testSaveAndList() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        XCTAssertFalse(store.hasDownloads)
        XCTAssertTrue(store.tracks.isEmpty)
        let source = try writeSource("song.m4a", bytes: [1, 2, 3, 4])
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist",
                                  durationSeconds: 180, source: .qq)
        let saved = try await store.save(track: track, from: source)
        XCTAssertEqual(saved.id, "song-1")
        XCTAssertEqual(saved.title, "Song One")
        XCTAssertEqual(saved.artist, "Artist")
        XCTAssertEqual(saved.fileName, "song-1.m4a")
        XCTAssertEqual(saved.size, 4)
        XCTAssertEqual(saved.duration, 180)
        XCTAssertTrue(store.hasDownloads)
        XCTAssertEqual(store.tracks.count, 1)
        XCTAssertEqual(store.fileURL(for: saved), directory.appendingPathComponent("song-1.m4a"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL(for: saved).path))
        // A fresh store on the same directory reads it back.
        let reopened = DownloadsStore(directory: directory)
        XCTAssertEqual(reopened.tracks.count, 1)
        XCTAssertEqual(reopened.tracks.first?.title, "Song One")
    }

    func testSaveOverwritesSameTrack() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        _ = try await store.save(track: track, from: try writeSource("a.m4a", bytes: [1, 2]))
        let again = try await store.save(track: track, from: try writeSource("b.m4a", bytes: [1, 2, 3]))
        XCTAssertEqual(store.tracks.count, 1)
        XCTAssertEqual(again.size, 3)
    }

    func testDeleteRemovesFileAndEntry() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        let saved = try await store.save(track: track, from: try writeSource("a.m4a", bytes: [1]))
        try store.delete(saved)
        XCTAssertFalse(store.hasDownloads)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(for: saved).path))
        XCTAssertEqual(DownloadsStore(directory: directory).tracks.count, 0)
    }

    func testRefreshDropsMissingFiles() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        let saved = try await store.save(track: track, from: try writeSource("a.m4a", bytes: [1]))
        try FileManager.default.removeItem(at: store.fileURL(for: saved))
        store.refresh()
        XCTAssertTrue(store.tracks.isEmpty)
        // And the stale index entry is gone for the next open.
        XCTAssertEqual(DownloadsStore(directory: directory).tracks.count, 0)
    }

    func testRefreshListsOrphanFiles() throws {
        let directory = tempDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([9, 9]).write(to: directory.appendingPathComponent("orphan.mp3"))
        try Data([1]).write(to: directory.appendingPathComponent("notes.txt"))
        let store = DownloadsStore(directory: directory)
        XCTAssertEqual(store.tracks.count, 1)
        XCTAssertEqual(store.tracks.first?.fileName, "orphan.mp3")
        XCTAssertEqual(store.tracks.first?.title, "orphan")
        XCTAssertEqual(store.tracks.first?.size, 2)
    }

    func testCorruptIndexReadsEmpty() throws {
        let directory = tempDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appendingPathComponent("downloads.json"))
        let store = DownloadsStore(directory: directory)
        XCTAssertTrue(store.tracks.isEmpty)
    }
}
