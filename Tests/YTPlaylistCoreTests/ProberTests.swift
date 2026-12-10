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

    func testSniffADTS() {
        // (1.0.90) Yingxia `Transfer.fileExtension`
        // (`DownloadTransfer.swift:468-496`) splits ADTS AAC
        // (0xFF, 0xF0 & 0xF6) from MPEG (0xFF, 0xE0): ADTS is
        // aac, NOT mp3. 0xF1 and 0xF9 both match the ADTS mask;
        // 0xFB is MPEG (0xFB & 0xF6 == 0xF2) and stays mp3.
        XCTAssertEqual(MusicProber.sniff([0xFF, 0xF1, 0x50, 0x80]), .aac)
        XCTAssertEqual(MusicProber.sniff([0xFF, 0xF9, 0x50, 0x80]), .aac)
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

    // (1.0.89) Download classification is by content, never by
    // the URL string: a signed address with no ".m3u8" in it
    // whose body IS a playlist must still classify HLS, and an
    // error page whose MIME says so must classify not-media.
    // These call the new classifier, so old code does not
    // compile; the behaviour they pin is the regression (the
    // old code classified by the URL string only and saved
    // playlist text as .m4a). The order is Yingxia
    // `Transfer.prepare` verbatim (playlist, then MIME, then
    // file): `prepare` has no text-head rule and no empty-head
    // rule, so neither does this classifier — the download's
    // recorded probe (1.0.90) is the backstop for those.
    func testClassifyDownloadHeadPlaylistBeatsMime() {
        let playlist = Array("#EXTM3U\n#EXTINF:10,\nhttp://x/y.ts\n".utf8)
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(playlist), mimeType: "audio/mpeg"), .hls)
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(playlist), mimeType: nil), .hls)
    }

    func testClassifyDownloadHeadMimeGateBeforeFile() {
        // `prepare`'s MIME gate (:173) runs before the file
        // plan: an ID3 head served as text/html is not-media,
        // not a file. `fileExtension`'s "first bytes win"
        // (:468-496) only decides the EXTENSION of a file
        // `prepare` already accepted — it does not override
        // the MIME gate.
        let head = Array("ID3".utf8) + [0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(head), mimeType: "text/html"), .notMedia)
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(head), mimeType: "audio/mpeg"), .file)
    }

    func testClassifyDownloadHeadRejectsErrorPages() {
        let html = Array("<!DOCTYPE html><html><body>403</body></html>".utf8)
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(html), mimeType: "text/html"), .notMedia)
        // No text-head rule in `prepare`: with a missing or
        // wrong MIME an error page is saved as a file, and the
        // download's recorded probe refuses it at local play
        // instead (`localSelection`, `MusicDownloads.swift:299-306`).
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(html), mimeType: nil), .file)
        let json = Array("{\"error\":\"not found\",\"code\":404}".utf8)
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(json), mimeType: "application/json"), .notMedia)
    }

    func testClassifyDownloadHeadEmptyFallsThroughToFile() {
        // No empty-head rule in `prepare`: an empty answer
        // falls through to `.file`. The download's recorded
        // probe places nothing for an empty file, so an empty
        // download can never fake-play.
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(), mimeType: "audio/mpeg"), .file)
    }

    func testClassifyDownloadHeadUnknownBinaryIsFile() {
        // Binary the sniffer cannot place, and a MIME that does
        // not condemn it: a file, not an error — the local
        // watchdog is the backstop for it.
        let bytes: [UInt8] = [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08]
        XCTAssertEqual(MusicProber.classifyDownloadHead(Data(bytes), mimeType: "audio/mpeg"), .file)
    }
}
