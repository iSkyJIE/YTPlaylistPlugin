import XCTest
@testable import YTPlaylistCore

// LRC parsing + lyric mirror storage (Phase 4). Pure functions
// and local files only — no network.

final class LyricsParsingTests: XCTestCase {

    func testParseBasicLRC() {
        let lines = LyricParser.parseLRC("""
        [00:12.00]第一行
        [00:15.50]第二行
        [00:20.00]第三行
        """)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0].time, 12, accuracy: 0.01)
        XCTAssertEqual(lines[0].text, "第一行")
        XCTAssertEqual(lines[1].time, 15.5, accuracy: 0.01)
    }

    func testParseOffsetShiftsTimes() {
        let lines = LyricParser.parseLRC("""
        [offset:500]
        [00:12.00]第一行
        """)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].time, 12.5, accuracy: 0.01)
    }

    func testParseMultipleTagsOneLine() {
        let lines = LyricParser.parseLRC("[00:10.00][00:20.00]副歌")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].time, 10, accuracy: 0.01)
        XCTAssertEqual(lines[1].time, 20, accuracy: 0.01)
        XCTAssertEqual(lines[1].text, "副歌")
    }

    func testParseEnhancedWordTimings() {
        let lines = LyricParser.parseLRC("[00:10.00]<00:10.00>晴<00:10.50>天")
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].words.count, 2)
        XCTAssertEqual(lines[0].words[0].text, "晴")
        XCTAssertEqual(lines[0].words[1].time, 10.5, accuracy: 0.01)
    }

    func testParseSkipsEmptyLinesAndTags() {
        let lines = LyricParser.parseLRC("""
        [ti:晴天]
        [ar:周杰伦]
        [00:12.00]
        [00:15.00]有词
        """)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].text, "有词")
    }

    func testParseEmptyTextIsEmpty() {
        XCTAssertTrue(LyricParser.parseLRC("").isEmpty)
        XCTAssertTrue(LyricParser.parseLRC("[ti:only tags]").isEmpty)
    }

    func testLineIndex() {
        let lyrics = Lyrics(lines: [
            LyricLine(time: 10, text: "一"),
            LyricLine(time: 20, text: "二"),
            LyricLine(time: 30, text: "三"),
        ], sourceLabel: "QQ")
        XCTAssertNil(lyrics.lineIndex(at: 5))
        XCTAssertEqual(lyrics.lineIndex(at: 10), 0)
        XCTAssertEqual(lyrics.lineIndex(at: 25), 1)
        XCTAssertEqual(lyrics.lineIndex(at: 99), 2)
    }

    func testTimeTagParsing() {
        XCTAssertEqual(LyricParser.timeTag("01:02.50") ?? -1, 62.5, accuracy: 0.01)
        XCTAssertEqual(LyricParser.timeTag("00:00.00") ?? -1, 0, accuracy: 0.01)
        XCTAssertNil(LyricParser.timeTag("not a time"))
    }

    // MARK: Mirror store round-trip

    func testMirrorStoreRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let store = LyricsMirrorStore(directory: dir)
        let track = PlaylistTrack(videoId: "t1", title: "晴天", artist: "周杰伦", source: .qq, catalogIDs: [.qq: "qq-1"])
        let before = await store.lyrics(for: track)
        XCTAssertNil(before)
        try await store.save("[00:10.00]测试歌词", for: track)
        let loaded = await store.lyrics(for: track)
        XCTAssertNotNil(loaded)
        XCTAssertTrue(loaded?.isMirrored ?? false)
        XCTAssertEqual(loaded?.lines.first?.text, "测试歌词")
        let raw = await store.rawText(for: track)
        XCTAssertEqual(raw, "[00:10.00]测试歌词")
        try await store.remove(for: track)
        let afterRemove = await store.lyrics(for: track)
        XCTAssertNil(afterRemove)
    }

    func testMirrorEmptyTextDeletes() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let store = LyricsMirrorStore(directory: dir)
        let track = PlaylistTrack(videoId: "t1", title: "晴天", source: .qq)
        try await store.save("[00:10.00]词", for: track)
        let before = await store.lyrics(for: track)
        XCTAssertNotNil(before)
        try await store.save("   ", for: track)
        let after = await store.lyrics(for: track)
        XCTAssertNil(after)
    }
}
