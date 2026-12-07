import Foundation
import XCTest
@testable import YTPlaylistCore

// Migu + Kuwo search parsing (pure functions, no network): MD5
// vectors, the Migu signature, and both catalogs' response shapes.

final class MiguKuwoParsingTests: XCTestCase {

    private func data(_ text: String) -> Data {
        // swiftlint:disable:next force_unwrapping
        text.data(using: .utf8)!
    }

    // MARK: MD5

    func testMD5Vectors() {
        XCTAssertEqual(MD5.hex(""), "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(MD5.hex("abc"), "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(
            MD5.hex("The quick brown fox jumps over the lazy dog"),
            "9e107d9d372bb6826bd81d3542a419d6")
        // A multi-block input (56+ bytes) exercises the padding.
        XCTAssertEqual(
            MD5.hex(String(repeating: "a", count: 100)),
            "36a92cc94a9e0fa21f625f8bfb007adf")
    }

    func testMiguSignatureIsPinned() {
        // The signature for a fixed timestamp, cross-checked with
        // Python hashlib (and with the live request, which answered
        // code 000000 with this construction).
        let request = MiguMusicCatalog.request(
            query: "周杰伦 晴天", page: 1, timestampMilliseconds: 1_796_653_938_381)
        XCTAssertEqual(request.value(forHTTPHeaderField: "sign"), "09e49f08ebe14e1b3557d31e088f4b41")
        XCTAssertEqual(request.value(forHTTPHeaderField: "timestamp"), "1796653938381")
        XCTAssertEqual(request.value(forHTTPHeaderField: "deviceId"), MiguMusicCatalog.deviceID)
        XCTAssertEqual(request.value(forHTTPHeaderField: "channel"), "0146921")
        XCTAssertTrue(request.url?.absoluteString.contains("searchAll") == true)
    }

    func testMiguIDsSplit() {
        let ids = MiguMusicCatalog.ids("600902000006889366_60054701923")
        XCTAssertEqual(ids?.content, "600902000006889366")
        XCTAssertEqual(ids?.copyright, "60054701923")
        XCTAssertNil(MiguMusicCatalog.ids("no-underscore"))
        XCTAssertNil(MiguMusicCatalog.ids("_60054701923"))
    }

    // MARK: Migu parse

    func testMiguParse() throws {
        let tracks = try MiguMusicCatalog.parse(data("""
        {"code": "000000", "songResultData": {"resultList": [
          [
            {"contentId": "600902000006889366", "copyrightId": "60054701923",
             "name": "晴天", "singerList": [{"name": "周杰伦"}], "album": "叶惠美",
             "duration": 270, "img3": "https://example.com/cover.jpg"},
            {"contentId": "600913000007163534", "copyrightId": "60054704101",
             "songName": "晴天 (Live)", "singerList": [{"name": "周杰伦"}], "duration": 249}
          ],
          [
            {"contentId": "x", "copyrightId": "y", "name": "Other",
             "singerList": [], "duration": 100}
          ]
        ]}}
        """))
        XCTAssertEqual(tracks.count, 3)
        let first = tracks[0]
        XCTAssertEqual(first.videoId, "600902000006889366_60054701923")
        XCTAssertEqual(first.title, "晴天")
        XCTAssertEqual(first.artist, "周杰伦")
        XCTAssertEqual(first.durationSeconds, 270)
        XCTAssertEqual(first.coverURLString, "https://example.com/cover.jpg")
        XCTAssertEqual(first.source, .migu)
        XCTAssertEqual(first.catalogIDs, [.migu: "600902000006889366_60054701923"])
        XCTAssertEqual(first.album, "叶惠美")
        // No cover: no cover URL.
        XCTAssertNil(tracks[1].coverURLString)
        XCTAssertEqual(tracks[1].title, "晴天 (Live)")
    }

    func testMiguParseBadCodeThrows() {
        XCTAssertThrowsError(try MiguMusicCatalog.parse(data("""
        {"code": "000001", "songResultData": {}}
        """))) { error in
            if case .invalidResponse(let detail) = error as? SourceError {
                XCTAssertTrue(detail.contains("000001"))
            } else {
                XCTFail("expected invalidResponse, got \(error)")
            }
        }
    }

    // MARK: Kuwo parse

    func testKuwoParse() throws {
        let tracks = try KuwoMusicCatalog.parse(data("""
        {"abslist": [
          {"MUSICRID": "MUSIC_228908", "NAME": "晴天", "ARTIST": "周杰伦",
           "ALBUM": "叶惠美", "DURATION": 269,
           "web_albumpic_short": "120/s3s94/93/211513640.jpg"},
          {"MUSICRID": "MUSIC_80456317", "NAME": "晴天 (Live)", "ARTIST": "周杰伦&方文山",
           "ALBUM": "Live", "DURATION": "249"},
          {"MUSICRID": "MUSIC_1", "NAME": "No Cover", "ARTIST": "", "DURATION": 100}
        ]}
        """))
        XCTAssertEqual(tracks.count, 3)
        let first = tracks[0]
        XCTAssertEqual(first.videoId, "228908")
        XCTAssertEqual(first.title, "晴天")
        XCTAssertEqual(first.artist, "周杰伦")
        XCTAssertEqual(first.durationSeconds, 269)
        XCTAssertEqual(first.coverURLString, "https://img4.kuwo.cn/star/albumcover/500/s3s94/93/211513640.jpg")
        XCTAssertEqual(first.source, .kuwo)
        XCTAssertEqual(first.catalogIDs, [.kuwo: "228908"])
        XCTAssertEqual(first.album, "叶惠美")
        // "&" joins several artists; the first is the display artist.
        XCTAssertEqual(tracks[1].artist, "周杰伦")
        XCTAssertEqual(tracks[1].durationSeconds, 249)
        // No cover field: no cover URL.
        XCTAssertNil(tracks[2].coverURLString)
    }

    func testKuwoParseNoListThrows() {
        XCTAssertThrowsError(try KuwoMusicCatalog.parse(data("""
        {"error": "no list here"}
        """))) { error in
            if case .invalidResponse = error as? SourceError { return }
            XCTFail("expected invalidResponse, got \(error)")
        }
    }
}
