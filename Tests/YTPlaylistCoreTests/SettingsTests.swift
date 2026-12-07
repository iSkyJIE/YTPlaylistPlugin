import Foundation
import XCTest
@testable import YTPlaylistCore

// Settings: defaults, Codable round-trip, lenient decode of old /
// partial / unknown values, and the derived quality + sync values.

final class SettingsTests: XCTestCase {

    func testDefaults() {
        let settings = PluginSettings()
        XCTAssertEqual(settings.audioQuality, .auto)
        XCTAssertEqual(settings.playerStyle, .standard)
        XCTAssertEqual(settings.autoSyncMinutes, 30)
        XCTAssertEqual(settings.autoSyncInterval, 30 * 60)
        XCTAssertTrue(settings.disabledChannels.isEmpty)
        XCTAssertEqual(settings.hywKey, "")
        // Auto means the best the channels offer, and the high HLS
        // rendition for YouTube.
        XCTAssertEqual(settings.qualityTier, .lossless)
        XCTAssertTrue(settings.preferHighQuality)
        XCTAssertTrue(settings.shouldAutoSync(lastSync: Date().addingTimeInterval(-31 * 60)))
        XCTAssertFalse(settings.shouldAutoSync(lastSync: Date().addingTimeInterval(-10 * 60)))
    }

    func testQualityMapping() {
        var settings = PluginSettings()
        settings.audioQuality = .high
        XCTAssertEqual(settings.qualityTier, .high)
        XCTAssertTrue(settings.preferHighQuality)
        settings.audioQuality = .standard
        XCTAssertEqual(settings.qualityTier, .standard)
        XCTAssertFalse(settings.preferHighQuality)
    }

    func testManualSyncNeverAutoSyncs() {
        var settings = PluginSettings()
        settings.autoSyncMinutes = nil
        XCTAssertNil(settings.autoSyncInterval)
        XCTAssertFalse(settings.shouldAutoSync(lastSync: Date.distantPast))
    }

    func testCodableRoundTrip() throws {
        var settings = PluginSettings()
        settings.audioQuality = .standard
        settings.playerStyle = .glass
        settings.autoSyncMinutes = 15
        settings.disabledChannels = ["xinghai", "hyw"]
        settings.hywKey = "test-key"
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(PluginSettings.self, from: data)
        XCTAssertEqual(decoded.audioQuality, .standard)
        XCTAssertEqual(decoded.playerStyle, .glass)
        XCTAssertEqual(decoded.autoSyncMinutes, 15)
        XCTAssertEqual(decoded.disabledChannels, ["xinghai", "hyw"])
        XCTAssertEqual(decoded.hywKey, "test-key")
    }

    func testLenientDecodeMissingKeys() throws {
        // An old / partial save decodes with defaults for the rest.
        let decoded = try JSONDecoder().decode(
            PluginSettings.self,
            from: "{}".data(using: .utf8)!
        )
        XCTAssertEqual(decoded, PluginSettings())
    }

    func testLenientDecodeUnknownValues() throws {
        // Unknown enum values and a wrong-typed key fall back to
        // defaults instead of failing the whole decode.
        let decoded = try JSONDecoder().decode(
            PluginSettings.self,
            from: """
            {"audioQuality": "ultra", "playerStyle": "turntable",
             "autoSyncMinutes": 30, "disabledChannels": ["hyw"]}
            """.data(using: .utf8)!
        )
        XCTAssertEqual(decoded.audioQuality, .auto)
        XCTAssertEqual(decoded.playerStyle, .standard)
        XCTAssertEqual(decoded.autoSyncMinutes, 30)
        XCTAssertEqual(decoded.disabledChannels, ["hyw"])
    }

    func testPlaylistTrackCatalogIDs() {
        // Sourced tracks carry their platform IDs; the resolver
        // walks them in subscription order.
        let track = PlaylistTrack(
            videoId: "001", title: "Song", artist: "Artist",
            durationSeconds: 180, source: .qq,
            catalogIDs: [.qq: "001", .netease: "123"])
        XCTAssertEqual(track.songID(for: .qq), "001")
        XCTAssertEqual(track.songID(for: .netease), "123")
        XCTAssertNil(track.songID(for: .migu))
        XCTAssertEqual(track.allSongIDs, [.qq: "001", .netease: "123"])
        // A YouTube track has no catalog IDs at all.
        let yt = PlaylistTrack(videoId: "dQw4w9WgXcQ", title: "Song")
        XCTAssertTrue(yt.allSongIDs.isEmpty)
        XCTAssertNil(yt.songID(for: .qq))
    }

    func testShouldAutoSyncIntervalParameter() {
        let now = Date()
        let playlist = SavedPlaylist(
            playlistId: "x", title: "T", sourceInput: "",
            isComplete: true, tracks: [],
            savedDate: now.addingTimeInterval(-40 * 60),
            source: .youtube)
        XCTAssertTrue(playlist.shouldAutoSync(now: now, interval: 15 * 60))
        XCTAssertFalse(playlist.shouldAutoSync(now: now, interval: 60 * 60))
        // The default is still the old 30-minute throttle.
        XCTAssertTrue(playlist.shouldAutoSync(now: now))
    }
}
