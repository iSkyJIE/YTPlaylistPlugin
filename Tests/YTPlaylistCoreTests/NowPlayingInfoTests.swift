import Foundation
import XCTest
@testable import YTPlaylistCore

// Now Playing dictionary (1.0.1): the lock screen / Control Center /
// Dynamic Island info. The builder is a pure function in the core so
// it is testable on Linux, where MediaPlayer does not exist; the keys
// are the documented NSString values of the MediaPlayer constants
// (see NowPlayingInfoKey), and the plugin passes the dictionary
// straight to MPNowPlayingInfoCenter.
final class NowPlayingInfoTests: XCTestCase {

    private func fullTrack() -> PlaylistTrack {
        PlaylistTrack(
            videoId: "W4aNfRf-80M",
            title: "Test Song",
            artist: "Test Channel",
            durationSeconds: 216,
            coverURLString: "https://i.ytimg.com/vi/W4aNfRf-80M/hqdefault.jpg"
        )
    }

    func testKeysMatchMediaPlayerConstantValues() {
        // Guard the mapping the plugin relies on: these strings ARE the
        // values of MPMediaItemPropertyTitle etc. If Apple ever changed
        // them, the plugin would silently show nothing.
        XCTAssertEqual(NowPlayingInfoKey.title, "title")
        XCTAssertEqual(NowPlayingInfoKey.artist, "artist")
        XCTAssertEqual(NowPlayingInfoKey.albumTitle, "albumTitle")
        XCTAssertEqual(NowPlayingInfoKey.playbackDuration, "playbackDuration")
        XCTAssertEqual(NowPlayingInfoKey.elapsedPlaybackTime, "elapsedPlaybackTime")
        XCTAssertEqual(NowPlayingInfoKey.playbackRate, "playbackRate")
        XCTAssertEqual(NowPlayingInfoKey.artwork, "artwork")
    }

    func testFullTrackHasAllFields() {
        let info = nowPlayingInfo(
            for: fullTrack(), albumTitle: "My Playlist",
            elapsedSeconds: 42.5, playbackRate: 1.0
        )
        XCTAssertEqual(info[NowPlayingInfoKey.title] as? String, "Test Song")
        XCTAssertEqual(info[NowPlayingInfoKey.artist] as? String, "Test Channel")
        XCTAssertEqual(info[NowPlayingInfoKey.albumTitle] as? String, "My Playlist")
        XCTAssertEqual(info[NowPlayingInfoKey.playbackDuration] as? Double, 216)
        XCTAssertEqual(info[NowPlayingInfoKey.elapsedPlaybackTime] as? Double, 42.5)
        XCTAssertEqual(info[NowPlayingInfoKey.playbackRate] as? Double, 1.0)
        // Artwork is never built here (needs UIKit) — the plugin
        // attaches it when the cover fetch finishes.
        XCTAssertNil(info[NowPlayingInfoKey.artwork])
    }

    func testPausedRateIsZero() {
        let info = nowPlayingInfo(
            for: fullTrack(), albumTitle: "My Playlist",
            elapsedSeconds: 10, playbackRate: 0.0
        )
        XCTAssertEqual(info[NowPlayingInfoKey.playbackRate] as? Double, 0.0)
        XCTAssertEqual(info[NowPlayingInfoKey.elapsedPlaybackTime] as? Double, 10)
    }

    func testMissingArtistAlbumAndDurationAreOmitted() {
        // Live / upcoming videos have no duration; some listings have
        // no channel name. The system shows less, not a placeholder.
        let track = PlaylistTrack(videoId: "LIVEVIDEOID1", title: "Live Stream")
        let info = nowPlayingInfo(
            for: track, albumTitle: nil, elapsedSeconds: 0, playbackRate: 1.0
        )
        XCTAssertEqual(info[NowPlayingInfoKey.title] as? String, "Live Stream")
        XCTAssertNil(info[NowPlayingInfoKey.artist])
        XCTAssertNil(info[NowPlayingInfoKey.albumTitle])
        XCTAssertNil(info[NowPlayingInfoKey.playbackDuration])
        XCTAssertEqual(info[NowPlayingInfoKey.elapsedPlaybackTime] as? Double, 0)
        XCTAssertEqual(info[NowPlayingInfoKey.playbackRate] as? Double, 1.0)
    }

    func testEmptyArtistAndAlbumAreOmitted() {
        let track = PlaylistTrack(
            videoId: "W4aNfRf-80M", title: "Test Song",
            artist: "", durationSeconds: 100
        )
        let info = nowPlayingInfo(
            for: track, albumTitle: "", elapsedSeconds: 5, playbackRate: 1.0
        )
        XCTAssertNil(info[NowPlayingInfoKey.artist])
        XCTAssertNil(info[NowPlayingInfoKey.albumTitle])
        XCTAssertEqual(info[NowPlayingInfoKey.playbackDuration] as? Double, 100)
    }

    func testZeroOrNegativeDurationIsOmitted() {
        let zero = PlaylistTrack(
            videoId: "W4aNfRf-80M", title: "Test Song", durationSeconds: 0
        )
        XCTAssertNil(nowPlayingInfo(
            for: zero, albumTitle: nil, elapsedSeconds: 0, playbackRate: 1.0
        )[NowPlayingInfoKey.playbackDuration])
        let negative = PlaylistTrack(
            videoId: "W4aNfRf-80M", title: "Test Song", durationSeconds: -5
        )
        XCTAssertNil(nowPlayingInfo(
            for: negative, albumTitle: nil, elapsedSeconds: 0, playbackRate: 1.0
        )[NowPlayingInfoKey.playbackDuration])
    }

    func testElapsedTimeIsClamped() {
        let negative = nowPlayingInfo(
            for: fullTrack(), albumTitle: nil, elapsedSeconds: -3, playbackRate: 1.0
        )
        XCTAssertEqual(negative[NowPlayingInfoKey.elapsedPlaybackTime] as? Double, 0)
        let nan = nowPlayingInfo(
            for: fullTrack(), albumTitle: nil, elapsedSeconds: .nan, playbackRate: 1.0
        )
        XCTAssertEqual(nan[NowPlayingInfoKey.elapsedPlaybackTime] as? Double, 0)
    }
}
