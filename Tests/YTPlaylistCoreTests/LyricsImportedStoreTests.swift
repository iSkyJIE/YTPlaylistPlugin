import Foundation
import XCTest
@testable import AlohaCore

// Imported TTML lyrics (1.0.102, Yingxia
// `MusicImportedLyricsStore`): save / load / forget per song,
// and the 2 MB cap on what one import may keep.

final class LyricsImportedStoreTests: XCTestCase {

    private var directory: URL!
    private var store: LyricsImportedStore!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aloha-imported-tests-\(UUID().uuidString)")
        store = LyricsImportedStore(directory: directory)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private static let track = PlaylistTrack(videoId: "1", title: "Song", artist: "Artist")
    private static let lyrics = Lyrics(lines: [
        LyricLine(time: 0, text: "One", words: [LyricWord(time: 0, text: "One")]),
        LyricLine(time: 5, text: "Two"),
    ], sourceLabel: "imported")

    func testSaveLoadAndForget() async {
        let before = await store.lyrics(for: Self.track)
        XCTAssertNil(before)
        let containsBefore = await store.contains(Self.track)
        XCTAssertFalse(containsBefore)
        let saved = await store.save(Self.lyrics, for: Self.track)
        XCTAssertTrue(saved)
        let containsAfter = await store.contains(Self.track)
        XCTAssertTrue(containsAfter)
        let loaded = await store.lyrics(for: Self.track)
        XCTAssertEqual(loaded?.lines.count, 2)
        XCTAssertEqual(loaded?.lines[0].text, "One")
        XCTAssertEqual(loaded?.lines[0].words.count, 1)
        XCTAssertEqual(loaded?.sourceLabel, "imported")
        // Forgetting the import leaves nothing behind.
        let forgotten = await store.save(nil, for: Self.track)
        XCTAssertTrue(forgotten)
        let afterForget = await store.lyrics(for: Self.track)
        XCTAssertNil(afterForget)
        let containsAfterForget = await store.contains(Self.track)
        XCTAssertFalse(containsAfterForget)
    }

    func testSaveSurvivesReload() async {
        let saved = await store.save(Self.lyrics, for: Self.track)
        XCTAssertTrue(saved)
        let reopened = LyricsImportedStore(directory: directory)
        let loaded = await reopened.lyrics(for: Self.track)
        XCTAssertEqual(loaded?.lines[1].text, "Two")
    }

    func testTooBigImportIsRefused() async {
        let huge = Lyrics(lines: [LyricLine(time: 0, text: String(repeating: "x", count: 2_100_000))],
                          sourceLabel: "imported")
        let saved = await store.save(huge, for: Self.track)
        XCTAssertFalse(saved)
        let loaded = await store.lyrics(for: Self.track)
        XCTAssertNil(loaded)
    }

    func testCorruptFileLoadsEmpty() async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? "not json".write(to: directory.appendingPathComponent("lyrics-imported.json"),
                              atomically: true, encoding: .utf8)
        let loaded = await store.load()
        XCTAssertEqual(loaded.entries.count, 0)
        let lyrics = await store.lyrics(for: Self.track)
        XCTAssertNil(lyrics)
    }
}
