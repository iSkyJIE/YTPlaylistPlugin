import Foundation
import XCTest
@testable import AlohaCore

// My Lyrics Server (1.0.102, Yingxia `MusicLyricsAPISource`):
// address validation, the per-song URL in both forms, and the
// LRC / TTML / JSON answer parsing. No network in these tests:
// the fetch path itself is covered by the loader's precedence,
// not here (URLSession stubbing is unavailable on Linux).

final class MusicLyricsAPITests: XCTestCase {

    private static let track = PlaylistTrack(videoId: "1", title: "My Song", artist: "The Artist",
                                             durationSeconds: 180, album: "The Album")

    func testIsValidAddress() {
        XCTAssertTrue(MusicLyricsAPISettings.isValidAddress("https://example.com/lyrics"))
        XCTAssertTrue(MusicLyricsAPISettings.isValidAddress("https://example.com/lyrics?title={title}"))
        XCTAssertTrue(MusicLyricsAPISettings.isValidAddress("https://example.com:8443/{title}/{artist}/{album}/{duration}"))
        XCTAssertTrue(MusicLyricsAPISettings.isValidAddress("  https://example.com/lyrics  "))
        XCTAssertFalse(MusicLyricsAPISettings.isValidAddress(""))
        XCTAssertFalse(MusicLyricsAPISettings.isValidAddress("   "))
        XCTAssertFalse(MusicLyricsAPISettings.isValidAddress("http://example.com/lyrics"))
        XCTAssertFalse(MusicLyricsAPISettings.isValidAddress("https://"))
        XCTAssertFalse(MusicLyricsAPISettings.isValidAddress("https://user:pass@example.com/lyrics"))
        XCTAssertFalse(MusicLyricsAPISettings.isValidAddress("https://example.com/lyrics#frag"))
        XCTAssertFalse(MusicLyricsAPISettings.isValidAddress("not a url"))
        XCTAssertFalse(MusicLyricsAPISettings.isValidAddress("https://" + String(repeating: "a", count: 2049)))
    }

    func testIsActiveNeedsEnabledAndValidAddress() {
        XCTAssertFalse(MusicLyricsAPISettings(enabled: false, address: "https://example.com/lyrics").isActive)
        XCTAssertFalse(MusicLyricsAPISettings(enabled: true, address: "").isActive)
        XCTAssertFalse(MusicLyricsAPISettings(enabled: true, address: "http://example.com/lyrics").isActive)
        XCTAssertTrue(MusicLyricsAPISettings(enabled: true, address: "https://example.com/lyrics").isActive)
    }

    func testURLQueryItemsForm() {
        let settings = MusicLyricsAPISettings(enabled: true, address: "https://example.com/lyrics")
        let url = settings.url(for: Self.track)
        let items = URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(url?.host, "example.com")
        XCTAssertEqual(url?.path, "/lyrics")
        XCTAssertEqual(items?.first(where: { $0.name == "title" })?.value, "My Song")
        XCTAssertEqual(items?.first(where: { $0.name == "artist" })?.value, "The Artist")
        XCTAssertEqual(items?.first(where: { $0.name == "album" })?.value, "The Album")
        XCTAssertEqual(items?.first(where: { $0.name == "duration" })?.value, "180")
        // Existing query items are kept.
        let kept = MusicLyricsAPISettings(enabled: true, address: "https://example.com/lyrics?key=abc")
            .url(for: Self.track)
        let keptItems = URLComponents(url: kept!, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(keptItems?.first(where: { $0.name == "key" })?.value, "abc")
        XCTAssertEqual(keptItems?.first(where: { $0.name == "title" })?.value, "My Song")
    }

    func testURLPlaceholderForm() {
        let settings = MusicLyricsAPISettings(enabled: true,
                                              address: "https://example.com/{title}/{artist}/{album}/{duration}")
        let url = settings.url(for: Self.track)?.absoluteString
        XCTAssertEqual(url, "https://example.com/My%20Song/The%20Artist/The%20Album/180")
        // A partial template fills only the placeholders it names.
        let partial = MusicLyricsAPISettings(enabled: true, address: "https://example.com/lyrics?title={title}")
            .url(for: Self.track)
        let items = URLComponents(url: partial!, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(items?.first(where: { $0.name == "title" })?.value, "My Song")
        XCTAssertNil(items?.first(where: { $0.name == "artist" }))
    }

    func testURLInvalidReturnsNil() {
        XCTAssertNil(MusicLyricsAPISettings(enabled: true, address: "http://example.com/lyrics").url(for: Self.track))
        XCTAssertNil(MusicLyricsAPISettings(enabled: true, address: "").url(for: Self.track))
    }

    func testParseLRC() {
        let lyrics = MusicLyricsAPISource.parse("[00:01.00]Hello\n[00:05.00]World".data(using: .utf8)!)
        XCTAssertNotNil(lyrics)
        XCTAssertTrue(lyrics!.synced)
        XCTAssertEqual(lyrics!.lines.count, 2)
        XCTAssertEqual(lyrics!.lines[0].text, "Hello")
        XCTAssertEqual(lyrics!.lines[0].time, 1, accuracy: 0.01)
        XCTAssertEqual(lyrics!.lines[1].text, "World")
        // The server's host is stamped by the caller, not the parser.
        XCTAssertEqual(lyrics!.sourceLabel, "")
    }

    func testParseTTML() {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
        <p begin="00:01.00" end="00:05.00"><span begin="00:01.00" dur="1.00s">Hello </span><span begin="00:02.00" dur="1.00s">world</span></p>
        <p begin="00:05.00" end="00:09.00">Plain line</p>
        </div></body></tt>
        """
        let lyrics = MusicLyricsAPISource.parse(ttml.data(using: .utf8)!)
        XCTAssertNotNil(lyrics)
        XCTAssertEqual(lyrics!.lines.count, 2)
        XCTAssertEqual(lyrics!.lines[0].text, "Hello world")
        XCTAssertEqual(lyrics!.lines[0].words.count, 2)
        XCTAssertEqual(lyrics!.sourceLabel, "")
    }

    func testParseJSONLRCField() {
        let json = """
        {"lrc": "[00:01.00]Hello\\n[00:05.00]World"}
        """
        let lyrics = MusicLyricsAPISource.parse(json.data(using: .utf8)!)
        XCTAssertNotNil(lyrics)
        XCTAssertTrue(lyrics!.synced)
        XCTAssertEqual(lyrics!.lines.count, 2)
        XCTAssertEqual(lyrics!.lines[0].text, "Hello")
    }

    func testParseJSONNestedDataAndLyricWrapper() {
        // NetEase's `lrc.lyric`, nested under `data`.
        let json = """
        {"data": {"lrc": {"lyric": "[00:01.00]Nested"}}}
        """
        let lyrics = MusicLyricsAPISource.parse(json.data(using: .utf8)!)
        XCTAssertNotNil(lyrics)
        XCTAssertEqual(lyrics!.lines.count, 1)
        XCTAssertEqual(lyrics!.lines[0].text, "Nested")
    }

    func testParseJSONFirstSyncedWins() {
        // LrcApi's `/jsonapi` list: a plain entry first, then a
        // timed one — the timed one wins.
        let json = """
        [{"lyrics": "Plain words, no times"}, {"syncedLyrics": "[00:02.00]Synced"}]
        """
        let lyrics = MusicLyricsAPISource.parse(json.data(using: .utf8)!)
        XCTAssertNotNil(lyrics)
        XCTAssertTrue(lyrics!.synced)
        XCTAssertEqual(lyrics!.lines[0].text, "Synced")
        XCTAssertEqual(lyrics!.lines[0].time, 2, accuracy: 0.01)
    }

    func testParseJSONTranslation() {
        let json = """
        {"lrc": "[00:01.00]Hello", "tlyric": "[00:01.00]你好"}
        """
        let lyrics = MusicLyricsAPISource.parse(json.data(using: .utf8)!)
        XCTAssertNotNil(lyrics)
        XCTAssertEqual(lyrics!.lines[0].text, "Hello")
        XCTAssertEqual(lyrics!.lines[0].translation, "你好")
    }

    func testParseRejectsEmptyAndGarbage() {
        XCTAssertNil(MusicLyricsAPISource.parse(Data()))
        XCTAssertNil(MusicLyricsAPISource.parse("   ".data(using: .utf8)!))
        XCTAssertNil(MusicLyricsAPISource.parse("{\"unrelated\": 42}".data(using: .utf8)!))
    }

    func testParsePlainTextIsUnsynced() {
        // A server answering plain words is a lyric, just not a
        // timed one: the loader only takes synced lyrics from the
        // server (`LyricsLoader`, `MusicLyrics.swift:1213`), so a
        // plain answer never replaces the catalogs' lyrics.
        let plain = MusicLyricsAPISource.parse("no timestamps at all".data(using: .utf8)!)
        XCTAssertNotNil(plain)
        XCTAssertFalse(plain!.synced)
        XCTAssertEqual(plain!.lines.map(\.text), ["no timestamps at all"])
        let json = MusicLyricsAPISource.parse("{\"lrc\": \"no timestamps\"}".data(using: .utf8)!)
        XCTAssertNotNil(json)
        XCTAssertFalse(json!.synced)
    }
}
