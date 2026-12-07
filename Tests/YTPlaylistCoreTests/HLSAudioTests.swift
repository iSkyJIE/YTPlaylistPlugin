import Foundation
import XCTest
@testable import YTPlaylistCore

// HLS master parsing + format selection (pure, no network).
//
// The master used here is synthetic (example.invalid hosts, itag
// numbers only in the URI path) — no real playlist or URL.
final class HLSAudioTests: XCTestCase {

    private var master: String {
        """
        #EXTM3U
        #EXT-X-INDEPENDENT-SEGMENTS
        #EXT-X-MEDIA:URI="https://example.invalid/hls/itag/233/playlist.m3u8",TYPE=AUDIO,GROUP-ID="233",NAME="Default",DEFAULT=YES,AUTOSELECT=YES
        #EXT-X-MEDIA:URI="https://example.invalid/hls/itag/234/playlist.m3u8",TYPE=AUDIO,GROUP-ID="234",NAME="Default",DEFAULT=YES,AUTOSELECT=YES
        #EXT-X-STREAM-INF:BANDWIDTH=119333,CODECS="avc1.4D400C,mp4a.40.5",AUDIO="233"
        https://example.invalid/hls/itag/229/playlist.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=203905,CODECS="avc1.4D400C,mp4a.40.2",AUDIO="234"
        https://example.invalid/hls/itag/230/playlist.m3u8
        """
    }

    private var base: URL { URL(string: "https://example.invalid/hls/master.m3u8")! }

    func testParseHLSMasterPrefersLCAACRendition() {
        // Both audio renditions are DEFAULT=YES; the higher itag
        // (234, LC-AAC ~itag 140) wins over 233 (HE-AAC ~itag 139).
        let url = InnerTubeClient.parseHLSMaster(master, baseURL: base)
        XCTAssertEqual(url?.absoluteString, "https://example.invalid/hls/itag/234/playlist.m3u8")
    }

    func testParseHLSMasterRelativeURI() {
        let text = """
        #EXTM3U
        #EXT-X-MEDIA:URI="audio/234.m3u8",TYPE=AUDIO,GROUP-ID="234",NAME="Default",DEFAULT=YES,AUTOSELECT=YES
        """
        let url = InnerTubeClient.parseHLSMaster(text, baseURL: base)
        XCTAssertEqual(url?.absoluteString, "https://example.invalid/hls/audio/234.m3u8")
    }

    func testParseHLSMasterNoDefaultFallsBackToFirstAudio() {
        let text = """
        #EXTM3U
        #EXT-X-MEDIA:URI="https://example.invalid/hls/itag/233/playlist.m3u8",TYPE=AUDIO,GROUP-ID="233",NAME="Default",AUTOSELECT=YES
        #EXT-X-MEDIA:URI="https://example.invalid/hls/itag/234/playlist.m3u8",TYPE=AUDIO,GROUP-ID="234",NAME="Default",AUTOSELECT=YES
        """
        let url = InnerTubeClient.parseHLSMaster(text, baseURL: base)
        XCTAssertEqual(url?.absoluteString, "https://example.invalid/hls/itag/233/playlist.m3u8")
    }

    func testParseHLSMasterNoAudioReturnsNil() {
        let text = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=119333,CODECS="avc1.4D400C,mp4a.40.5"
        https://example.invalid/hls/itag/229/playlist.m3u8
        """
        XCTAssertNil(InnerTubeClient.parseHLSMaster(text, baseURL: base))
        XCTAssertNil(InnerTubeClient.parseHLSMaster("", baseURL: base))
    }

    func testParseHLSAttributesKeepsCommasInsideQuotes() {
        let attrs = InnerTubeClient.parseHLSAttributes(
            "URI=\"https://example.invalid/a,b/c.m3u8\",TYPE=AUDIO,DEFAULT=YES")
        XCTAssertEqual(attrs["URI"], "https://example.invalid/a,b/c.m3u8")
        XCTAssertEqual(attrs["TYPE"], "AUDIO")
        XCTAssertEqual(attrs["DEFAULT"], "YES")
    }

    func testItagNumber() {
        XCTAssertEqual(InnerTubeClient.itagNumber(in: "https://example.invalid/hls/itag/234/playlist.m3u8"), 234)
        XCTAssertNil(InnerTubeClient.itagNumber(in: "https://example.invalid/hls/audio.m3u8"))
    }

    // MARK: - Format selection

    private func format(itag: Int, url: String?) -> [String: Any] {
        var dict: [String: Any] = ["itag": itag]
        if let url { dict["url"] = url }
        return dict
    }

    func testSelectProgressiveAudioPrefers140() {
        let formats = [
            format(itag: 139, url: "https://example.invalid/139"),
            format(itag: 140, url: "https://example.invalid/140"),
            format(itag: 251, url: "https://example.invalid/251"),
        ]
        let picked = InnerTubeClient.selectProgressiveAudioURL(from: formats)
        XCTAssertEqual(picked?.itag, 140)
        XCTAssertEqual(picked?.url.absoluteString, "https://example.invalid/140")
    }

    func testSelectProgressiveAudioFallsBackTo139AndSkipsCipher() {
        // 140 has no direct url (signatureCipher) -> 139 wins; 251 never wins.
        let formats = [
            format(itag: 140, url: nil),
            format(itag: 251, url: "https://example.invalid/251"),
            format(itag: 139, url: "https://example.invalid/139"),
        ]
        let picked = InnerTubeClient.selectProgressiveAudioURL(from: formats)
        XCTAssertEqual(picked?.itag, 139)
    }

    func testSelectProgressiveAudioNoneReturnsNil() {
        XCTAssertNil(InnerTubeClient.selectProgressiveAudioURL(from: [format(itag: 251, url: "https://example.invalid/251")]))
        XCTAssertNil(InnerTubeClient.selectProgressiveAudioURL(from: []))
    }

    func testSelectVideoFormatPrefers134() {
        let formats = [
            format(itag: 136, url: "https://example.invalid/136"),
            format(itag: 135, url: "https://example.invalid/135"),
            format(itag: 134, url: "https://example.invalid/134"),
        ]
        XCTAssertEqual(
            InnerTubeClient.selectVideoFormatURL(from: formats)?.absoluteString,
            "https://example.invalid/134")
    }

    func testSelectVideoFormatSkipsCipherAndEmpty() {
        XCTAssertNil(InnerTubeClient.selectVideoFormatURL(from: [format(itag: 134, url: nil)]))
        XCTAssertNil(InnerTubeClient.selectVideoFormatURL(from: []))
    }

    func testLengthSecondsStringAndNumber() {
        XCTAssertEqual(InnerTubeClient.lengthSeconds(in: ["videoDetails": ["lengthSeconds": "259"]]), 259)
        XCTAssertEqual(InnerTubeClient.lengthSeconds(in: ["videoDetails": ["lengthSeconds": 259]]), 259)
        XCTAssertNil(InnerTubeClient.lengthSeconds(in: ["videoDetails": [:]]))
        XCTAssertNil(InnerTubeClient.lengthSeconds(in: [:]))
    }
}
