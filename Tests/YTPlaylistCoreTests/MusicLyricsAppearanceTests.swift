import Foundation
import XCTest
@testable import AlohaCore

// Lyrics appearance (1.0.102, Yingxia `MusicLyricsAppearance`):
// defaults, hex colours, load/save round-trip, clamping, and the
// next-line preview the one/two-line views use.

final class MusicLyricsAppearanceTests: XCTestCase {

    private var savedKeys: [String: Any] = [:]

    override func setUp() {
        super.setUp()
        for key in MusicLyricsAppearance.keys + [MusicFloatingLyricsSettings.enabledKey,
                                                MusicFloatingLyricsSettings.twoLinesKey] {
            if let value = UserDefaults.standard.object(forKey: key) { savedKeys[key] = value }
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    override func tearDown() {
        for key in MusicLyricsAppearance.keys + [MusicFloatingLyricsSettings.enabledKey,
                                                MusicFloatingLyricsSettings.twoLinesKey] {
            UserDefaults.standard.removeObject(forKey: key)
            if let value = savedKeys[key] { UserDefaults.standard.set(value, forKey: key) }
        }
        super.tearDown()
    }

    func testStandardDefaults() {
        let appearance = MusicLyricsAppearance.standard
        XCTAssertTrue(appearance.isStandard)
        XCTAssertEqual(appearance.font, "")
        XCTAssertEqual(appearance.scale, 1.0)
        XCTAssertEqual(appearance.lineSpacing, 1.0)
        XCTAssertNil(appearance.sungColor)
        XCTAssertNil(appearance.upcomingColor)
        XCTAssertNil(appearance.highlightColor)
        XCTAssertFalse(appearance.showsNextLine)
        XCTAssertFalse(appearance.hasCustomColors)
        // The floating-lyrics toggles (G5): off, two lines on.
        let floating = MusicFloatingLyricsSettings()
        XCTAssertFalse(floating.enabled)
        XCTAssertTrue(floating.twoLines)
    }

    func testColorHexRoundTrip() {
        XCTAssertEqual(MusicLyricsColor(red: 1, green: 0, blue: 0).hex, "#FF0000FF")
        XCTAssertEqual(MusicLyricsColor(red: 0, green: 0, blue: 0, alpha: 0).hex, "#00000000")
        let red = MusicLyricsColor(hex: "#FF0000")
        XCTAssertEqual(red?.red ?? -1, 1, accuracy: 0.01)
        XCTAssertEqual(red?.green ?? -1, 0, accuracy: 0.01)
        XCTAssertEqual(red?.alpha ?? -1, 1, accuracy: 0.01)
        // Short form expands; an alpha byte survives.
        XCTAssertEqual(MusicLyricsColor(hex: "#F00")?.hex, "#FF0000FF")
        XCTAssertEqual(MusicLyricsColor(hex: "FF000080")?.alpha ?? -1, 0.5, accuracy: 0.01)
        // Out-of-range channels clamp instead of failing.
        XCTAssertEqual(MusicLyricsColor(red: 2, green: -1, blue: 0.5).hex, "#FF0080FF")
        XCTAssertNil(MusicLyricsColor(hex: "red"))
        XCTAssertNil(MusicLyricsColor(hex: "#GGGGGG"))
        XCTAssertNil(MusicLyricsColor(hex: ""))
        XCTAssertNil(MusicLyricsColor(hex: "#12345"))
    }

    func testColorPresets() {
        // Yingxia's ten presets, verbatim.
        XCTAssertEqual(MusicLyricsColor.presets.count, 10)
        XCTAssertEqual(Set(MusicLyricsColor.presets.map(\.hex)).count, 10)
        XCTAssertTrue(MusicLyricsColor.presets.contains { $0.hex == "#FFFFFFFF" })
        XCTAssertTrue(MusicLyricsColor.presets.contains { $0.hex == "#FFD60AFF" })
    }

    func testAppearanceLoadSaveRoundTrip() {
        let custom = MusicLyricsAppearance(font: "rounded", scale: 1.3, lineSpacing: 1.25,
                                           sungColor: MusicLyricsColor(hex: "#FFD60AFF"),
                                           upcomingColor: MusicLyricsColor(hex: "#8E8E93FF"),
                                           highlightColor: nil, showsNextLine: true)
        XCTAssertFalse(custom.isStandard)
        XCTAssertTrue(custom.hasCustomColors)
        custom.save()
        XCTAssertEqual(MusicLyricsAppearance.load(), custom)
        // A reset leaves no keys behind.
        MusicLyricsAppearance.standard.save()
        XCTAssertEqual(MusicLyricsAppearance.load(), .standard)
        for key in MusicLyricsAppearance.keys {
            XCTAssertNil(UserDefaults.standard.object(forKey: key), key)
        }
    }

    func testFloatingSettingsLoadSaveRoundTrip() {
        let floating = MusicFloatingLyricsSettings(enabled: true, twoLines: false)
        floating.save()
        XCTAssertEqual(MusicFloatingLyricsSettings.load(), floating)
        MusicFloatingLyricsSettings().save()
        XCTAssertEqual(MusicFloatingLyricsSettings.load(), MusicFloatingLyricsSettings())
    }

    func testAppearanceInitClamps() {
        XCTAssertEqual(MusicLyricsAppearance(scale: 5).scale, 2.5)
        XCTAssertEqual(MusicLyricsAppearance(scale: -1).scale, 0.5)
        XCTAssertEqual(MusicLyricsAppearance(scale: .nan).scale, 1.0)
        XCTAssertEqual(MusicLyricsAppearance(lineSpacing: 10).lineSpacing, 3)
        XCTAssertEqual(MusicLyricsAppearance(lineSpacing: 0).lineSpacing, 0.3)
        XCTAssertEqual(MusicLyricsAppearance(lineSpacing: .nan).lineSpacing, 1.0)
    }

    func testNextLineSkipsBlankAndSameTime() {
        let lyrics = Lyrics(lines: [
            LyricLine(time: 0, text: "One"),
            LyricLine(time: 5, text: ""),
            LyricLine(time: 5, text: "Two"),
            LyricLine(time: 10, text: "Three"),
            LyricLine(time: 15, text: "Four"),
        ], sourceLabel: "test")
        XCTAssertEqual(lyrics.nextLine(after: nil), 0)
        // The blank break at 5 is skipped; "Two" at the same time
        // as the break is the next line.
        XCTAssertEqual(lyrics.nextLine(after: 0), 2)
        // "Two" (5) and the break share a time, so the next line
        // after "Two" is "Three" (10), not the break.
        XCTAssertEqual(lyrics.nextLine(after: 2), 3)
        XCTAssertNil(lyrics.nextLine(after: 4))
        // Untimed lyrics have no next line.
        let plain = Lyrics(lines: [LyricLine(time: 0, text: "One")], sourceLabel: "test", synced: false)
        XCTAssertNil(plain.nextLine(after: nil))
    }

    func testPreviewCurrentAndNext() {
        let lyrics = Lyrics(lines: [
            LyricLine(time: 0, text: "One"),
            LyricLine(time: 5, text: ""),
            LyricLine(time: 5, text: "Two"),
            LyricLine(time: 10, text: "Three"),
        ], sourceLabel: "test")
        let shown = lyrics.preview(current: 0, showsNext: true)
        XCTAssertEqual(shown.current, 0)
        XCTAssertEqual(shown.next, 2)
        // Without the next line asked for, only the current shows.
        XCTAssertNil(lyrics.preview(current: 0, showsNext: false).next)
        // A blank current line shows nothing, but the next line
        // after it still shows.
        let blank = lyrics.preview(current: 1, showsNext: true)
        XCTAssertNil(blank.current)
        XCTAssertEqual(blank.next, 3)
    }
}
