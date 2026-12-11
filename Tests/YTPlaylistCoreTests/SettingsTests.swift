import Foundation
import XCTest
@testable import AlohaCore

// Settings: defaults, Codable round-trip, lenient decode of old /
// partial / unknown values, and the derived quality + sync values.

final class SettingsTests: XCTestCase {

    func testDefaults() {
        let settings = PluginSettings()
        XCTAssertEqual(settings.audioQuality, .losslessFirst)
        XCTAssertEqual(settings.playerStyle, .standard)
        XCTAssertEqual(settings.autoSyncMinutes, 30)
        XCTAssertEqual(settings.autoSyncInterval, 30 * 60)
        XCTAssertTrue(settings.disabledChannels.isEmpty)
        XCTAssertEqual(settings.hywKey, "")
        // Lossless-first means the best the channels offer, and
        // the high HLS rendition for YouTube.
        XCTAssertEqual(settings.qualityTier, .lossless)
        XCTAssertFalse(settings.requiresLossless)
        XCTAssertTrue(settings.preferHighQuality)
        XCTAssertEqual(settings.glassTintLight, 1.0)
        XCTAssertEqual(settings.glassTintDark, 1.0)
        XCTAssertEqual(settings.glassTint(dark: false), 1.0)
        XCTAssertEqual(settings.glassTint(dark: true), 1.0)
        XCTAssertFalse(settings.lyricsAPIEnabled)
        XCTAssertEqual(settings.lyricsAPIAddress, "")
        XCTAssertFalse(settings.onlineTTMLLyrics)
        XCTAssertNil(settings.ttmlMirrorURL)
        // Colour theme (1.0.31): Classic by default, no Custom
        // colours picked yet.
        XCTAssertEqual(settings.colorTheme, "Classic")
        XCTAssertTrue(settings.customThemeColors.isEmpty)
        XCTAssertTrue(settings.shouldAutoSync(lastSync: Date().addingTimeInterval(-31 * 60)))
        XCTAssertFalse(settings.shouldAutoSync(lastSync: Date().addingTimeInterval(-10 * 60)))
    }

    func testQualityMapping() {
        var settings = PluginSettings()
        settings.audioQuality = .losslessFirst
        XCTAssertEqual(settings.qualityTier, .lossless)
        XCTAssertFalse(settings.requiresLossless)
        XCTAssertTrue(settings.preferHighQuality)
        settings.audioQuality = .losslessOnly
        XCTAssertEqual(settings.qualityTier, .lossless)
        XCTAssertTrue(settings.requiresLossless)
        XCTAssertTrue(settings.preferHighQuality)
        settings.audioQuality = .high
        XCTAssertEqual(settings.qualityTier, .high)
        XCTAssertFalse(settings.requiresLossless)
        XCTAssertTrue(settings.preferHighQuality)
        settings.audioQuality = .standard
        XCTAssertEqual(settings.qualityTier, .standard)
        XCTAssertFalse(settings.requiresLossless)
        XCTAssertFalse(settings.preferHighQuality)
    }

    func testGlassTintClamped() {
        // (1.0.102) Two tints, Light and Dark, each 0...1.5.
        XCTAssertEqual(PluginSettings(glassTintLight: 2.0).glassTintLight, 1.5)
        XCTAssertEqual(PluginSettings(glassTintDark: -0.2).glassTintDark, 0.0)
        XCTAssertEqual(PluginSettings(glassTintLight: 0.25).glassTintLight, 0.25)
        var settings = PluginSettings(glassTintLight: 0.3, glassTintDark: 1.2)
        XCTAssertEqual(settings.glassTint(dark: false), 0.3)
        XCTAssertEqual(settings.glassTint(dark: true), 1.2)
    }

    func testLegacyGlassTintMigrates() throws {
        // (1.0.102) A save's single `glassTint` (0...1) migrates
        // into both sides, scaled to the new 0...1.5 range: an old
        // 0.5 reads as 0.75 on both, so the look does not change.
        let decoded = try JSONDecoder().decode(
            PluginSettings.self,
            from: "{\"glassTint\": 0.5}".data(using: .utf8)!
        )
        XCTAssertEqual(decoded.glassTintLight, 0.75)
        XCTAssertEqual(decoded.glassTintDark, 0.75)
        // Out of range still clamps after scaling.
        let over = try JSONDecoder().decode(
            PluginSettings.self,
            from: "{\"glassTint\": 2.5}".data(using: .utf8)!
        )
        XCTAssertEqual(over.glassTintLight, 1.5)
        XCTAssertEqual(over.glassTintDark, 1.5)
        // New keys win over a legacy one in the same save.
        let both = try JSONDecoder().decode(
            PluginSettings.self,
            from: "{\"glassTint\": 0.5, \"glassTintLight\": 0.2, \"glassTintDark\": 1.4}".data(using: .utf8)!
        )
        XCTAssertEqual(both.glassTintLight, 0.2)
        XCTAssertEqual(both.glassTintDark, 1.4)
    }

    func testMirrorURLEmptyBecomesNil() {
        XCTAssertNil(PluginSettings(ttmlMirrorURL: "").ttmlMirrorURL)
        XCTAssertNil(PluginSettings(ttmlMirrorURL: "   ").ttmlMirrorURL)
        XCTAssertEqual(PluginSettings(ttmlMirrorURL: "https://example.com/%s").ttmlMirrorURL, "https://example.com/%s")
    }

    func testManualSyncNeverAutoSyncs() {
        var settings = PluginSettings()
        settings.autoSyncMinutes = nil
        XCTAssertNil(settings.autoSyncInterval)
        XCTAssertFalse(settings.shouldAutoSync(lastSync: Date.distantPast))
    }

    func testCodableRoundTrip() throws {
        var settings = PluginSettings()
        settings.audioQuality = .losslessOnly
        settings.playerStyle = .glass
        settings.autoSyncMinutes = 15
        settings.disabledChannels = ["xinghai", "hyw"]
        settings.hywKey = "test-key"
        settings.glassTintLight = 0.75
        settings.glassTintDark = 1.25
        settings.lyricsAPIEnabled = true
        settings.lyricsAPIAddress = "https://lyrics.example.com/lyrics?title={title}"
        settings.onlineTTMLLyrics = true
        settings.ttmlMirrorURL = "https://mirror.example.com/%s?platform=%p"
        settings.colorTheme = "Ocean"
        settings.customThemeColors = ["highlight": "0.07 0.45 0.86", "panel": "0.9 0.9 0.95"]
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(PluginSettings.self, from: data)
        XCTAssertEqual(decoded.audioQuality, .losslessOnly)
        XCTAssertEqual(decoded.playerStyle, .glass)
        XCTAssertEqual(decoded.autoSyncMinutes, 15)
        XCTAssertEqual(decoded.disabledChannels, ["xinghai", "hyw"])
        XCTAssertEqual(decoded.hywKey, "test-key")
        XCTAssertEqual(decoded.glassTintLight, 0.75)
        XCTAssertEqual(decoded.glassTintDark, 1.25)
        XCTAssertTrue(decoded.lyricsAPIEnabled)
        XCTAssertEqual(decoded.lyricsAPIAddress, "https://lyrics.example.com/lyrics?title={title}")
        XCTAssertTrue(decoded.onlineTTMLLyrics)
        XCTAssertEqual(decoded.ttmlMirrorURL, "https://mirror.example.com/%s?platform=%p")
        XCTAssertTrue(decoded.requiresLossless)
        XCTAssertEqual(decoded.colorTheme, "Ocean")
        XCTAssertEqual(decoded.customThemeColors, ["highlight": "0.07 0.45 0.86", "panel": "0.9 0.9 0.95"])
    }

    func testColorThemeLenientDecode() throws {
        // Missing keys decode to Classic + no Custom colours;
        // a wrong-typed theme / colours map falls back too.
        let missing = try JSONDecoder().decode(
            PluginSettings.self,
            from: "{}".data(using: .utf8)!
        )
        XCTAssertEqual(missing.colorTheme, "Classic")
        XCTAssertTrue(missing.customThemeColors.isEmpty)
        let wrong = try JSONDecoder().decode(
            PluginSettings.self,
            from: """
            {"colorTheme": 42, "customThemeColors": "not-a-map"}
            """.data(using: .utf8)!
        )
        XCTAssertEqual(wrong.colorTheme, "Classic")
        XCTAssertTrue(wrong.customThemeColors.isEmpty)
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
            {"audioQuality": "ultra", "playerStyle": "hologram",
             "autoSyncMinutes": 30, "disabledChannels": ["hyw"]}
            """.data(using: .utf8)!
        )
        XCTAssertEqual(decoded.audioQuality, .losslessFirst)
        XCTAssertEqual(decoded.playerStyle, .standard)
        XCTAssertEqual(decoded.autoSyncMinutes, 30)
        XCTAssertEqual(decoded.disabledChannels, ["hyw"])
    }

    func testLenientDecodeLegacyAutoAndNewFields() throws {
        // The old "auto" raw value decodes to the same tier
        // (losslessFirst) instead of failing; the new fields are
        // lenient too (wrong types / out-of-range tint → defaults).
        let decoded = try JSONDecoder().decode(
            PluginSettings.self,
            from: """
            {"audioQuality": "auto", "glassTint": 2.5,
             "onlineTTMLLyrics": "yes", "ttmlMirrorURL": 42,
             "lyricsAPIEnabled": "yes", "lyricsAPIAddress": 42}
            """.data(using: .utf8)!
        )
        XCTAssertEqual(decoded.audioQuality, .losslessFirst)
        XCTAssertEqual(decoded.glassTintLight, 1.5) // Out-of-range clamps, it does not reset.
        XCTAssertEqual(decoded.glassTintDark, 1.5)
        XCTAssertFalse(decoded.onlineTTMLLyrics)
        XCTAssertNil(decoded.ttmlMirrorURL)
        XCTAssertFalse(decoded.lyricsAPIEnabled)
        XCTAssertEqual(decoded.lyricsAPIAddress, "")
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
