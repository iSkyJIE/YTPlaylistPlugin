import XCTest
@testable import AlohaCore

// Stream prober (Phase 4): container sniffing is pure — a
// Range read that answers HTML, JSON, or an empty body is not
// audio. The live `verify` (real HTTP) is not tested here: it
// needs the network and would hit YouTube's bot check from a
// datacenter IP.

final class ProberTests: XCTestCase {

    func testSniffMP3FrameSync() {
        // 0xFF 0xFB: MPEG-1 Layer III frame sync.
        XCTAssertEqual(MusicProber.sniff([0xFF, 0xFB, 0x90, 0x00]), .mp3)
    }

    func testSniffMP3ID3() {
        XCTAssertEqual(MusicProber.sniff(Array("ID3".utf8) + [0x04, 0x00, 0x00]), .mp3)
    }

    func testSniffFLAC() {
        XCTAssertEqual(MusicProber.sniff(Array("fLaC".utf8)), .flac)
    }

    func testSniffMP4() {
        let bytes: [UInt8] = [0, 0, 0, 0] + Array("ftyp".utf8)
        XCTAssertEqual(MusicProber.sniff(bytes), .mp4)
    }

    func testSniffOgg() {
        XCTAssertEqual(MusicProber.sniff(Array("OggS".utf8)), .ogg)
    }

    func testSniffWAV() {
        let bytes = Array("RIFF".utf8) + [UInt8](repeating: 0, count: 4) + Array("WAVE".utf8)
        XCTAssertEqual(MusicProber.sniff(bytes), .wav)
    }

    func testSniffRejectsHTMLAndJSON() {
        XCTAssertNil(MusicProber.sniff(Array("<!DO".utf8)))
        XCTAssertNil(MusicProber.sniff(Array("<html".utf8)))
        XCTAssertNil(MusicProber.sniff(Array("{\"er".utf8)))
    }

    func testSniffRejectsShortInput() {
        XCTAssertNil(MusicProber.sniff([]))
        XCTAssertNil(MusicProber.sniff([0xFF]))
    }

    // MARK: - 1.0.88 download content classification
    //
    // A signed QQ/NetEase/LX address whose CONTENT is a playlist
    // was classified by its URL string only (no `.m3u8` in it),
    // so the playlist text was saved as a `.m4a` "audio" file
    // that fake-played (Jack 2026-12-09 21:52 HST). These pin
    // the content decision: they call the new classifier, so
    // old code does not compile — and the old URL-string rule
    // gives the wrong answer on the same inputs (see the first
    // test's comment).

    func testClassifyDownloadHeadPlaylistWithoutM3U8InURL() {
        // The old rule: `url.contains(".m3u8")` is false for a
        // signed `…/play?mid=…` address, so it said `.file`.
        // The content says playlist.
        let head = Data("#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:10\n".utf8)
        XCTAssertEqual(MusicProber.classifyDownloadHead(head, mimeType: "audio/mpeg"), .hls)
        XCTAssertEqual(MusicProber.classifyDownloadHead(head, mimeType: "application/vnd.apple.mpegurl"), .hls)
        XCTAssertEqual(MusicProber.classifyDownloadHead(head, mimeType: nil), .hls)
    }

    func testClassifyDownloadHeadRejectsHTMLErrorPage() {
        let html = Data("<!DOCTYPE html><html><head><title>403 Forbidden</title>".utf8)
        XCTAssertEqual(MusicProber.classifyDownloadHead(html, mimeType: "text/html"), .notMedia)
        // The head itself catches it when the MIME is missing.
        XCTAssertEqual(MusicProber.classifyDownloadHead(html, mimeType: nil), .notMedia)
    }

    func testClassifyDownloadHeadRejectsJSONErrorBody() {
        let json = Data("{\"code\":2001,\"message\":\"gateway rejected\"}".utf8)
        XCTAssertEqual(MusicProber.classifyDownloadHead(json, mimeType: "application/json"), .notMedia)
        XCTAssertEqual(MusicProber.classifyDownloadHead(json, mimeType: nil), .notMedia)
    }

    func testClassifyDownloadHeadRejectsEmptyBody() {
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(), mimeType: "audio/mpeg"), .notMedia)
    }

    func testClassifyDownloadHeadAudioWinsOverMIME() {
        // The bytes win over the declared type: an MP3 head is
        // a file even with a wrong MIME, and a short head that
        // is only an audio magic ("ID3") is still audio.
        let mp3 = Data([0xFF, 0xFB, 0x90, 0x00] + [UInt8](repeating: 0, count: 100))
        XCTAssertEqual(MusicProber.classifyDownloadHead(mp3, mimeType: "text/html"), .file)
        let m4a = Data([0, 0, 0, 0] + Array("ftyp".utf8) + [UInt8](repeating: 0, count: 100))
        XCTAssertEqual(MusicProber.classifyDownloadHead(m4a, mimeType: "application/json"), .file)
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data("ID3".utf8), mimeType: nil), .file)
    }

    // MARK: - 1.0.88 saved-file content probe

    func testClassifySavedFileHead() {
        XCTAssertEqual(
            MusicProber.classifySavedFileHead(Data("#EXTM3U\n#EXT-X-ENDLIST\n".utf8)), .playlist)
        XCTAssertEqual(MusicProber.classifySavedFileHead(Data()), .notMedia)
        XCTAssertEqual(
            MusicProber.classifySavedFileHead(Data("<html><body>expired</body></html>".utf8)), .notMedia)
        XCTAssertEqual(
            MusicProber.classifySavedFileHead(Data("{\"code\":403}".utf8)), .notMedia)
        XCTAssertEqual(
            MusicProber.classifySavedFileHead(Data([0xFF, 0xFB, 0x90, 0x00])), .audio(.mp3))
        XCTAssertEqual(
            MusicProber.classifySavedFileHead(Data([0, 0, 0, 0] + Array("ftyp".utf8))), .audio(.mp4))
        // Unplaceable binary is kept, never deleted: it may be a
        // good file in a container the sniffer does not know.
        XCTAssertEqual(MusicProber.classifySavedFileHead(Data([1, 2, 3, 4])), .unknown)
        // Too short to judge as text: a 2-byte sample proves
        // nothing, so it is kept too.
        XCTAssertEqual(MusicProber.classifySavedFileHead(Data([0x09, 0x09])), .unknown)
    }
}
