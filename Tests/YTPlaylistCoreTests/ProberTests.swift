import XCTest
@testable import YTPlaylistCore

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
}
