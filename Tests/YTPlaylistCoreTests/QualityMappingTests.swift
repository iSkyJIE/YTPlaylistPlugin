import Foundation
import XCTest
@testable import YTPlaylistCore

// HLS master rendition choice: `auto` / `high` prefer the LC-AAC
// rendition (itag 234 in the URI), `standard` the HE-AAC one
// (itag 233). The fixture master lists both as DEFAULT=YES, as
// YouTube's real masters do.

final class QualityMappingTests: XCTestCase {

    private static let master = """
    #EXTM3U
    #EXT-X-VERSION:3
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="main",DEFAULT=YES,URI="https://example.com/hls/itag/233/playlist.m3u8"
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="main",DEFAULT=YES,URI="https://example.com/hls/itag/234/playlist.m3u8"
    #EXT-X-STREAM-INF:BANDWIDTH=100000,AUDIO="aac"
    https://example.com/hls/video.m3u8
    """

    private static let base = URL(string: "https://example.com/hls/master.m3u8")!

    func testPreferHighPicksLC() {
        let url = InnerTubeClient.parseHLSMaster(Self.master, baseURL: Self.base, preferHighQuality: true)
        XCTAssertEqual(url?.absoluteString, "https://example.com/hls/itag/234/playlist.m3u8")
    }

    func testStandardPicksHE() {
        let url = InnerTubeClient.parseHLSMaster(Self.master, baseURL: Self.base, preferHighQuality: false)
        XCTAssertEqual(url?.absoluteString, "https://example.com/hls/itag/233/playlist.m3u8")
    }

    func testDefaultIsPreferHigh() {
        // Existing callers pass no flag: behaviour is unchanged.
        let url = InnerTubeClient.parseHLSMaster(Self.master, baseURL: Self.base)
        XCTAssertEqual(url?.absoluteString, "https://example.com/hls/itag/234/playlist.m3u8")
    }

    func testNoAudioReturnsNil() {
        let noAudio = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=100000
        https://example.com/hls/video.m3u8
        """
        XCTAssertNil(InnerTubeClient.parseHLSMaster(noAudio, baseURL: Self.base))
    }
}
