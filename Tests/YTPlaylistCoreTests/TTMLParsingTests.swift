import Foundation
import XCTest
@testable import YTPlaylistCore

// TTML parsing + AMLL TTML DB fetching (Yingxia `MusicTimedLyrics`
// / `MusicOnlineTTML`, adapted). No network in these tests: the
// parser, the URL templates, the JSON envelope and the title-search
// matching are all pure functions.

final class TTMLParsingTests: XCTestCase {

    private static let ttml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
      <head><metadata><ttm:title>Test</ttm:title></metadata></head>
      <body><div>
        <p begin="00:01.00" end="00:05.00"><span begin="00:01.00" dur="1.00s">Hello </span><span begin="00:02.00" dur="1.00s">world</span></p>
        <p begin="00:05.00" end="00:09.00">Plain line<br/>second half</p>
        <p begin="00:10.00"><span begin="00:10.00" dur="500ms">One</span><span begin="00:10.50" dur="500ms">Two</span></p>
      </div></body>
    </tt>
    """

    func testParseTTMLLinesAndWords() {
        let lines = LyricParser.parseTTML(Self.ttml)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0].time, 1, accuracy: 0.01)
        XCTAssertEqual(lines[0].text, "Hello world")
        XCTAssertEqual(lines[0].words.count, 2)
        XCTAssertEqual(lines[0].words[0].text, "Hello")
        XCTAssertEqual(lines[0].words[0].time, 1, accuracy: 0.01)
        XCTAssertEqual(lines[0].words[1].text, "world")
        XCTAssertEqual(lines[0].words[1].time, 2, accuracy: 0.01)
        // Plain line: no words, but <br/> is a newline in the text.
        XCTAssertEqual(lines[1].time, 5, accuracy: 0.01)
        XCTAssertEqual(lines[1].text, "Plain line\nsecond half")
        XCTAssertTrue(lines[1].words.isEmpty)
        // Millisecond durations.
        XCTAssertEqual(lines[2].words[0].time, 10, accuracy: 0.01)
        XCTAssertEqual(lines[2].words[1].time, 10.5, accuracy: 0.01)
    }

    func testParseTTMLSkipsHeadMetadata() {
        // The <ttm:title> in <head> must not become a lyric line.
        let lines = LyricParser.parseTTML(Self.ttml)
        XCTAssertFalse(lines.contains { $0.text.contains("Test") })
    }

    func testParseTTMLLineTimeFallsBackToFirstWord() {
        let lines = LyricParser.parseTTML("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
        <p><span begin="00:03.50" dur="1s">Timed</span></p>
        </div></body></tt>
        """)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].time, 3.5, accuracy: 0.01)
        XCTAssertEqual(lines[0].text, "Timed")
    }

    func testParseTTMLPartiallyTimedLineLosesWords() {
        // One timed span + one untimed span: the text survives,
        // the word timings do not (they would be wrong).
        let lines = LyricParser.parseTTML("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
        <p begin="00:01.00"><span begin="00:01.00" dur="1s">Timed</span> untimed</p>
        </div></body></tt>
        """)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].text, "Timed untimed")
        XCTAssertTrue(lines[0].words.isEmpty)
    }

    func testParseTTMLRejectsDoctypeAndEntity() {
        XCTAssertTrue(LyricParser.parseTTML("<!DOCTYPE tt [<!ENTITY x \"y\">]><tt></tt>").isEmpty)
        XCTAssertTrue(LyricParser.parseTTML("<tt><!ENTITY x \"y\"></tt>").isEmpty)
    }

    func testParseTTMLEmptyAndMalformed() {
        XCTAssertTrue(LyricParser.parseTTML("").isEmpty)
        XCTAssertTrue(LyricParser.parseTTML("not xml at all").isEmpty)
        XCTAssertTrue(LyricParser.parseTTML("<tt><body><p>unclosed").isEmpty)
    }

    func testParseTTMLDecodesEntities() {
        let lines = LyricParser.parseTTML("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
        <p begin="00:01.00"><span begin="00:01.00" dur="1s">A &amp; B &#x4e2d;&#25991;</span></p>
        </div></body></tt>
        """)
        XCTAssertEqual(lines.first?.text, "A & B 中文")
    }

    func testParseTTMLNamespacedTags() {
        let lines = LyricParser.parseTTML("""
        <tt:tt xmlns:tt="http://www.w3.org/ns/ttml"><tt:body><tt:div>
        <tt:p begin="00:02.00"><tt:span begin="00:02.00" dur="1s">Prefixed</tt:span></tt:p>
        </tt:div></tt:body></tt:tt>
        """)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].text, "Prefixed")
        XCTAssertEqual(lines[0].time, 2, accuracy: 0.01)
    }

    // MARK: - Time expressions

    func testTTMLSeconds() {
        XCTAssertEqual(LyricParser.ttmlSeconds("00:01.50") ?? -1, 1.5, accuracy: 0.001)
        XCTAssertEqual(LyricParser.ttmlSeconds("01:02:03.50") ?? -1, 3723.5, accuracy: 0.001)
        XCTAssertEqual(LyricParser.ttmlSeconds("12.5") ?? -1, 12.5, accuracy: 0.001)
        XCTAssertEqual(LyricParser.ttmlSeconds("12.5s") ?? -1, 12.5, accuracy: 0.001)
        XCTAssertEqual(LyricParser.ttmlSeconds("500ms") ?? -1, 0.5, accuracy: 0.001)
        XCTAssertEqual(LyricParser.ttmlSeconds("2m") ?? -1, 120, accuracy: 0.001)
        XCTAssertEqual(LyricParser.ttmlSeconds("1h") ?? -1, 3600, accuracy: 0.001)
        XCTAssertNil(LyricParser.ttmlSeconds("nope"))
        XCTAssertNil(LyricParser.ttmlSeconds("-1s"))
        XCTAssertNil(LyricParser.ttmlSeconds("00:61.00"))
    }

    // MARK: - Acceptance gate

    func testLyricsFromTTMLGate() {
        XCTAssertNotNil(TTMLLyricsSource.lyricsFromTTML(Self.ttml))
        // No word timings at all: rejected (the loader must fall
        // back to LRC rather than show unsynced TTML).
        let plain = """
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
        <p begin="00:01.00">No words timed</p>
        </div></body></tt>
        """
        XCTAssertNil(TTMLLyricsSource.lyricsFromTTML(plain))
        // One untimed line among timed ones: rejected.
        let mixed = """
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
        <p begin="00:01.00"><span begin="00:01.00" dur="1s">Timed</span></p>
        <p>Untimed</p>
        </div></body></tt>
        """
        XCTAssertNil(TTMLLyricsSource.lyricsFromTTML(mixed))
        XCTAssertEqual(TTMLLyricsSource.lyricsFromTTML(Self.ttml)?.sourceLabel, "AMLL TTML DB")
    }

    // MARK: - URL templates

    func testOfficialGetURLs() {
        XCTAssertEqual(
            TTMLLyricsSource.officialGetURL(songID: "123", platform: .netease).absoluteString,
            "https://api.amll.dev/v1/lyrics/get?ncmMusicId=123")
        XCTAssertEqual(
            TTMLLyricsSource.officialGetURL(songID: "0039MnYb0qxYhV", platform: .qq).absoluteString,
            "https://api.amll.dev/v1/lyrics/get?qqMusicId=0039MnYb0qxYhV")
        XCTAssertEqual(
            TTMLLyricsSource.officialGetByRecordID("abc").absoluteString,
            "https://api.amll.dev/v1/lyrics/get?id=abc")
        XCTAssertTrue(TTMLLyricsSource.officialSearchURL(title: "晴天").absoluteString
            .hasPrefix("https://api.amll.dev/v1/lyrics/search?musicName="))
    }

    func testMirrorURLSubstitution() {
        let template = "https://mirror.example.com/lyrics/%p/%s.ttml"
        XCTAssertEqual(
            TTMLLyricsSource.mirrorURL(songID: "123", platform: .netease, template: template)?.absoluteString,
            "https://mirror.example.com/lyrics/ncm-lyrics/123.ttml")
        XCTAssertEqual(
            TTMLLyricsSource.mirrorURL(songID: "mid", platform: .qq, template: template)?.absoluteString,
            "https://mirror.example.com/lyrics/qq-lyrics/mid.ttml")
        // A hostile ID cannot smuggle a path or query in.
        XCTAssertEqual(
            TTMLLyricsSource.mirrorURL(songID: "a/b?c=d", platform: .qq, template: "https://m.example.com/%s")?.absoluteString,
            "https://m.example.com/a%2Fb%3Fc%3Dd")
    }

    func testMirrorTemplateValidation() {
        XCTAssertTrue(TTMLLyricsSource.isValidMirrorTemplate(""))
        XCTAssertTrue(TTMLLyricsSource.isValidMirrorTemplate("https://mirror.example.com/%s"))
        XCTAssertTrue(TTMLLyricsSource.isValidMirrorTemplate("https://mirror.example.com/%p/%s.ttml"))
        XCTAssertFalse(TTMLLyricsSource.isValidMirrorTemplate("https://mirror.example.com/lyrics"))
        XCTAssertFalse(TTMLLyricsSource.isValidMirrorTemplate("http://mirror.example.com/%s"))
        XCTAssertFalse(TTMLLyricsSource.isValidMirrorTemplate("https://user@mirror.example.com/%s"))
        XCTAssertFalse(TTMLLyricsSource.isValidMirrorTemplate("https://mirror.example.com/%s#frag"))
    }

    func testOrderedIDsQQFirstForQQTracks() {
        let qq = PlaylistTrack(videoId: "mid", title: "Song", artist: "Artist", source: .qq,
                               catalogIDs: [.qq: "mid", .netease: "123"])
        XCTAssertEqual(TTMLLyricsSource.orderedIDs(for: qq).map { $0.platform }, [.qq, .netease])
        let netease = PlaylistTrack(videoId: "123", title: "Song", artist: "Artist", source: .netease,
                                    catalogIDs: [.qq: "mid", .netease: "123"])
        XCTAssertEqual(TTMLLyricsSource.orderedIDs(for: netease).map { $0.platform }, [.netease, .qq])
        // Only QQ/NetEase IDs are ever tried: AMLL knows no others.
        let kuwo = PlaylistTrack(videoId: "MUSIC_1", title: "Song", artist: "Artist", source: .kuwo)
        XCTAssertTrue(TTMLLyricsSource.orderedIDs(for: kuwo).isEmpty)
    }

    // MARK: - Envelope + search matching (pure)

    func testEnvelopeParsing() throws {
        let ttmlData = "{\"status\":200,\"data\":{\"lyrics\":\"<tt></tt>\"}}".data(using: .utf8)!
        XCTAssertEqual(TTMLLyricsSource.envelopeLyrics(from: ttmlData), "<tt></tt>")
        let missing = "{\"status\":404}".data(using: .utf8)!
        XCTAssertNil(TTMLLyricsSource.envelopeLyrics(from: missing))
        let empty = "{\"status\":200,\"data\":{\"lyrics\":\"\"}}".data(using: .utf8)!
        XCTAssertNil(TTMLLyricsSource.envelopeLyrics(from: empty))
        XCTAssertNil(TTMLLyricsSource.envelopeLyrics(from: "not json".data(using: .utf8)!))
    }

    func testSearchMatchID() throws {
        let track = PlaylistTrack(videoId: "123", title: "晴天", artist: "周杰伦", source: .netease,
                                  catalogIDs: [.netease: "123"], album: "叶惠美")
        let data = """
        {"status":200,"data":{"items":[
          {"id":"rec-1","musicNames":["晴天"],"artistNames":["周杰伦"],"albumNames":["叶惠美"],
           "ncmMusicIds":["123"],"qqMusicIds":[]},
          {"id":"rec-2","musicNames":["晴天"],"artistNames":["周杰伦"],"albumNames":["其他专辑"],
           "ncmMusicIds":["999"],"qqMusicIds":[]}
        ],"pagination":{"total":2}}}
        """.data(using: .utf8)!
        // Only rec-1 matches the album, so the single match wins.
        XCTAssertEqual(TTMLLyricsSource.searchMatchID(from: data, track: track), "rec-1")
    }

    func testSearchMatchIDRequiresSingleRecord() {
        let track = PlaylistTrack(videoId: "123", title: "晴天", artist: "周杰伦", source: .netease,
                                  catalogIDs: [.netease: "123"])
        // Two different records fit: ambiguous, no match.
        let data = """
        {"status":200,"data":{"items":[
          {"id":"rec-1","musicNames":["晴天"],"artistNames":["周杰伦"],"albumNames":[]},
          {"id":"rec-2","musicNames":["晴天"],"artistNames":["周杰伦"],"albumNames":[]}
        ]}}
        """.data(using: .utf8)!
        XCTAssertNil(TTMLLyricsSource.searchMatchID(from: data, track: track))
        // A full 50-item page with no pagination marker may hide
        // more matches: incomplete, no match.
        let many = (0..<50).map { "{\"id\":\"rec-\($0)\",\"musicNames\":[\"晴天\"],\"artistNames\":[\"周杰伦\"],\"albumNames\":[]}" }.joined(separator: ",")
        let full = "{\"status\":200,\"data\":{\"items\":[\(many)]}}".data(using: .utf8)!
        XCTAssertNil(TTMLLyricsSource.searchMatchID(from: full, track: track))
    }

    func testDisabledSourceNeverFetches() async {
        let track = PlaylistTrack(videoId: "123", title: "晴天", artist: "周杰伦", source: .netease)
        let source = TTMLLyricsSource(enabled: false, mirrorTemplate: nil)
        // Would need the network if it tried; disabled returns nil
        // before any fetch.
        let lyrics = await source.lyrics(for: track)
        XCTAssertNil(lyrics)
    }
}
