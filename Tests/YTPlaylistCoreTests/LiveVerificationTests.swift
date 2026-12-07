import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import YTPlaylistCore

// Live network verification — runs ONLY when the playlist ids are passed
// via environment variables, so no playlist id is hardcoded anywhere in
// this repo:
//
//   YTPLAYLIST_LIVE_ID_1=<first public playlist id> \
//   YTPLAYLIST_LIVE_ID_2=<second public playlist id> swift test --filter LiveVerificationTests
//
// What it proves, end to end, in Swift (not just in Python):
//   1. fetchPlaylist lists a real public playlist across pagination
//      (>200 tracks means the continuation loop actually ran).
//   2. resolveAudioURL returns a fresh audio URL for a track of a
//      DIFFERENT playlist (genericity — the code knows no list).
//   3. That URL serves bytes: a Range fetch returns HTTP 206 audio/mp4.
// The test never prints the audio URL (it expires in ~6h and is
// IP-bound); it only asserts scheme/host shape and the 206 response.
final class LiveVerificationTests: XCTestCase {

    func testLiveFetchAndResolve() async throws {
        guard let id1 = ProcessInfo.processInfo.environment["YTPLAYLIST_LIVE_ID_1"],
              let id2 = ProcessInfo.processInfo.environment["YTPLAYLIST_LIVE_ID_2"],
              !id1.isEmpty, !id2.isEmpty, id1 != id2 else {
            throw XCTSkip("Set YTPLAYLIST_LIVE_ID_1 and YTPLAYLIST_LIVE_ID_2 (two different public playlist ids) to run the live check.")
        }
        let client = InnerTubeClient()

        // 1. Full fetch of list 1, across pagination.
        let playlist1 = try await client.fetchPlaylist(playlistId: id1, sourceInput: "https://www.youtube.com/playlist?list=\(id1)")
        XCTAssertFalse(playlist1.title.isEmpty)
        XCTAssertGreaterThan(playlist1.tracks.count, 200, "continuation pagination must have run")
        XCTAssertEqual(Set(playlist1.tracks.map(\.videoId)).count, playlist1.tracks.count, "no duplicate tracks")
        XCTAssertTrue(playlist1.tracks.allSatisfy { !$0.videoId.isEmpty && !$0.title.isEmpty })

        // 2. Resolve audio for the first track of list 2 (a different list).
        let playlist2 = try await client.fetchPlaylist(playlistId: id2, sourceInput: "https://www.youtube.com/playlist?list=\(id2)")
        XCTAssertFalse(playlist2.tracks.isEmpty)
        let first = try XCTUnwrap(playlist2.tracks.first)
        let audioURL = try await client.resolveAudioURL(videoId: first.videoId)
        XCTAssertEqual(audioURL.scheme, "https")
        XCTAssertTrue(audioURL.host?.contains("googlevideo") == true, "audio must come from the media host")

        // 3. The URL serves bytes.
        var request = URLRequest(url: audioURL)
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.fetchData(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 206)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Type"), "audio/mp4")
        XCTAssertEqual(data.count, 1024)
    }
}
