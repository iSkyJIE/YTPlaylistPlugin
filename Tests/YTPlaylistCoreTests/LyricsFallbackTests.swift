import Foundation
import XCTest
@testable import YTPlaylistCore

// Keyword-search lyric fallback (1.0.10). Stubbed catalogs + stubbed
// lyric fetch — no network. Pure functions and local files only.

final class LyricsFallbackTests: XCTestCase {

    /// Records which catalogs were searched and which platform song
    /// IDs were fetched, so tests can prove ordering and prove the
    /// fetch was (not) reached.
    private actor CallLog {
        var searchedPlatforms: [MusicPlatform] = []
        var fetched: [(MusicPlatform, String)] = []
        func recordSearch(platform: MusicPlatform) { searchedPlatforms.append(platform) }
        func recordFetch(platform: MusicPlatform, songID: String) { fetched.append((platform, songID)) }
    }

    private struct StubCatalog: MusicCatalogSource {
        let platform: MusicPlatform
        let tracks: [PlaylistTrack]
        let shouldThrow: Bool
        let log: CallLog

        func search(_ query: String, page: Int) async throws -> [PlaylistTrack] {
            await log.recordSearch(platform: platform)
            if shouldThrow { throw SourceError.noResource }
            return tracks
        }
    }

    private func tempMirror() -> LyricsMirrorStore {
        LyricsMirrorStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("lyrics-fallback-\(UUID().uuidString)"))
    }

    private func loader(
        catalogs: [any MusicCatalogSource],
        fetch: @escaping @Sendable (MusicPlatform, String) async throws -> Lyrics
    ) -> LyricsLoader {
        LyricsLoader(mirror: tempMirror(), catalogs: catalogs, lyricFetch: fetch)
    }

    private func lyricLines(_ text: String = "第一行") -> Lyrics {
        Lyrics(lines: [LyricLine(time: 0, text: text)], sourceLabel: "stub")
    }

    private func youtubeTrack(title: String = "晴天", artist: String? = "周杰伦", duration: Double? = 269) -> PlaylistTrack {
        PlaylistTrack(videoId: "dQw4w9WgXcQ", title: title, artist: artist, durationSeconds: duration)
    }

    private func candidate(
        platform: MusicPlatform, songID: String, title: String = "晴天",
        artist: String? = "周杰伦", duration: Double? = 269
    ) -> PlaylistTrack {
        PlaylistTrack(videoId: songID, title: title, artist: artist, durationSeconds: duration,
                      source: platform == .qq ? .qq : .netease)
    }

    func testFallbackAcceptsTitleAndArtistMatch() async {
        let log = CallLog()
        let netease = StubCatalog(platform: .netease, tracks: [candidate(platform: .netease, songID: "12345")],
                                  shouldThrow: false, log: log)
        let sut = loader(catalogs: [netease]) { [log] platform, songID in
            await log.recordFetch(platform: platform, songID: songID)
            return self.lyricLines()
        }
        let lyrics = await sut.load(track: youtubeTrack())
        XCTAssertNotNil(lyrics)
        XCTAssertEqual(lyrics?.lines.first?.text, "第一行")
        let fetched = await log.fetched
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched.first?.0, .netease)
        XCTAssertEqual(fetched.first?.1, "12345")
    }

    func testFallbackRejectsWrongArtist() async {
        let log = CallLog()
        let netease = StubCatalog(platform: .netease,
                                  tracks: [candidate(platform: .netease, songID: "12345", artist: "林俊杰")],
                                  shouldThrow: false, log: log)
        let sut = loader(catalogs: [netease]) { [log] platform, songID in
            await log.recordFetch(platform: platform, songID: songID)
            return self.lyricLines()
        }
        let lyrics = await sut.load(track: youtubeTrack())
        XCTAssertNil(lyrics)
        let fetched = await log.fetched
        XCTAssertTrue(fetched.isEmpty)
    }

    func testFallbackRejectsLiveVersion() async {
        // Same title + artist, but the strong Live tag disagrees:
        // a live cut must not lend its lyric to the studio track.
        let log = CallLog()
        let netease = StubCatalog(platform: .netease,
                                  tracks: [candidate(platform: .netease, songID: "12345", title: "晴天 (Live)")],
                                  shouldThrow: false, log: log)
        let sut = loader(catalogs: [netease]) { [log] platform, songID in
            await log.recordFetch(platform: platform, songID: songID)
            return self.lyricLines()
        }
        let lyrics = await sut.load(track: youtubeTrack())
        XCTAssertNil(lyrics)
        let fetched = await log.fetched
        XCTAssertTrue(fetched.isEmpty)
    }

    func testFallbackRejectsTitleMismatch() async {
        let log = CallLog()
        let netease = StubCatalog(platform: .netease,
                                  tracks: [candidate(platform: .netease, songID: "12345", title: "七里香")],
                                  shouldThrow: false, log: log)
        let sut = loader(catalogs: [netease]) { [log] platform, songID in
            await log.recordFetch(platform: platform, songID: songID)
            return self.lyricLines()
        }
        let lyrics = await sut.load(track: youtubeTrack())
        XCTAssertNil(lyrics)
        let fetched = await log.fetched
        XCTAssertTrue(fetched.isEmpty)
    }

    func testFallbackRejectsDurationMismatch() async {
        let log = CallLog()
        let netease = StubCatalog(platform: .netease,
                                  tracks: [candidate(platform: .netease, songID: "12345", duration: 240)],
                                  shouldThrow: false, log: log)
        let sut = loader(catalogs: [netease]) { [log] platform, songID in
            await log.recordFetch(platform: platform, songID: songID)
            return self.lyricLines()
        }
        let lyrics = await sut.load(track: youtubeTrack())
        XCTAssertNil(lyrics)
        let fetched = await log.fetched
        XCTAssertTrue(fetched.isEmpty)
    }

    func testFallbackAcceptsWhenTrackHasNoArtist() async {
        let log = CallLog()
        let netease = StubCatalog(platform: .netease, tracks: [candidate(platform: .netease, songID: "12345")],
                                  shouldThrow: false, log: log)
        let sut = loader(catalogs: [netease]) { [log] platform, songID in
            await log.recordFetch(platform: platform, songID: songID)
            return self.lyricLines()
        }
        let lyrics = await sut.load(track: youtubeTrack(artist: nil))
        XCTAssertNotNil(lyrics)
        let fetched = await log.fetched
        XCTAssertEqual(fetched.count, 1)
    }

    func testFallbackSearchThrowsMeansNoLyric() async {
        let log = CallLog()
        let netease = StubCatalog(platform: .netease, tracks: [], shouldThrow: true, log: log)
        let sut = loader(catalogs: [netease]) { [log] platform, songID in
            await log.recordFetch(platform: platform, songID: songID)
            return self.lyricLines()
        }
        let lyrics = await sut.load(track: youtubeTrack())
        XCTAssertNil(lyrics)
        let fetched = await log.fetched
        XCTAssertTrue(fetched.isEmpty)
    }

    func testFallbackSearchEmptyMeansNoLyric() async {
        let log = CallLog()
        let netease = StubCatalog(platform: .netease, tracks: [], shouldThrow: false, log: log)
        let sut = loader(catalogs: [netease]) { [log] platform, songID in
            await log.recordFetch(platform: platform, songID: songID)
            return self.lyricLines()
        }
        let lyrics = await sut.load(track: youtubeTrack())
        XCTAssertNil(lyrics)
        let fetched = await log.fetched
        XCTAssertTrue(fetched.isEmpty)
    }

    func testFallbackTriesNetEaseFirstForYouTubeTrack() async {
        let log = CallLog()
        let netease = StubCatalog(platform: .netease, tracks: [candidate(platform: .netease, songID: "ne-1")],
                                  shouldThrow: false, log: log)
        let qq = StubCatalog(platform: .qq, tracks: [candidate(platform: .qq, songID: "qq-1")],
                             shouldThrow: false, log: log)
        let sut = loader(catalogs: [netease, qq]) { [log] platform, songID in
            await log.recordFetch(platform: platform, songID: songID)
            return Lyrics(lines: [LyricLine(time: 0, text: "x")], sourceLabel: platform.rawValue)
        }
        let lyrics = await sut.load(track: youtubeTrack())
        XCTAssertEqual(lyrics?.sourceLabel, "netease")
        let searched = await log.searchedPlatforms
        XCTAssertEqual(searched, [.netease])
    }

    func testFallbackTriesQQFirstForQQTrack() async {
        // A QQ track's own ID path runs first and fails (its fetch
        // throws), so the fallback runs — QQ before NetEase.
        let log = CallLog()
        let qq = StubCatalog(platform: .qq, tracks: [candidate(platform: .qq, songID: "qq-1")],
                             shouldThrow: false, log: log)
        let netease = StubCatalog(platform: .netease, tracks: [candidate(platform: .netease, songID: "ne-1")],
                                  shouldThrow: false, log: log)
        let sut = loader(catalogs: [netease, qq]) { [log] platform, songID in
            await log.recordFetch(platform: platform, songID: songID)
            if songID == "qqmid123" { throw SourceError.noResource }
            return Lyrics(lines: [LyricLine(time: 0, text: "x")], sourceLabel: platform.rawValue)
        }
        let track = PlaylistTrack(videoId: "qqmid123", title: "晴天", artist: "周杰伦",
                                  durationSeconds: 269, source: .qq)
        let lyrics = await sut.load(track: track)
        XCTAssertEqual(lyrics?.sourceLabel, "qq")
        let searched = await log.searchedPlatforms
        XCTAssertEqual(searched, [.qq])
    }

    func testIDPathWinsOverFallback() async {
        // The track carries a NetEase ID: the ID lyric wins and the
        // keyword search never runs.
        let log = CallLog()
        let netease = StubCatalog(platform: .netease, tracks: [candidate(platform: .netease, songID: "ne-1")],
                                  shouldThrow: false, log: log)
        let sut = loader(catalogs: [netease]) { [log] platform, songID in
            await log.recordFetch(platform: platform, songID: songID)
            return Lyrics(lines: [LyricLine(time: 0, text: "x")], sourceLabel: "id-\(songID)")
        }
        let track = PlaylistTrack(videoId: "dQw4w9WgXcQ", title: "晴天", artist: "周杰伦",
                                  durationSeconds: 269, catalogIDs: [.netease: "999"])
        let lyrics = await sut.load(track: track)
        XCTAssertEqual(lyrics?.sourceLabel, "id-999")
        let searched = await log.searchedPlatforms
        XCTAssertTrue(searched.isEmpty)
    }

    func testIsLyricMatch() {
        let track = youtubeTrack()
        XCTAssertTrue(LyricsLoader.isLyricMatch(track: track, candidate: candidate(platform: .netease, songID: "1")))
        XCTAssertFalse(LyricsLoader.isLyricMatch(
            track: track, candidate: candidate(platform: .netease, songID: "1", artist: "林俊杰")))
        XCTAssertFalse(LyricsLoader.isLyricMatch(
            track: track, candidate: candidate(platform: .netease, songID: "1", title: "七里香")))
        XCTAssertFalse(LyricsLoader.isLyricMatch(
            track: track, candidate: candidate(platform: .netease, songID: "1", title: "晴天 (Live)")))
        XCTAssertFalse(LyricsLoader.isLyricMatch(
            track: track, candidate: candidate(platform: .netease, songID: "1", duration: 240)))
        XCTAssertTrue(LyricsLoader.isLyricMatch(
            track: youtubeTrack(artist: nil),
            candidate: candidate(platform: .netease, songID: "1")))
    }

    func testIsLyricMatchArtistDashTitle() {
        // YouTube-style "Artist - Title"; the track artist is the
        // channel, the singer is split out of the title.
        let track = youtubeTrack(title: "周杰伦 - 晴天", artist: "JayChouVEVO")
        XCTAssertTrue(LyricsLoader.isLyricMatch(
            track: track, candidate: candidate(platform: .netease, songID: "1")))
    }

    func testIsLyricMatchOfficialVideoSuffix() {
        // "(Official Video)" is a video tag, not a version tag:
        // it strips and the plain title matches.
        let track = youtubeTrack(title: "晴天 (Official Video)")
        XCTAssertTrue(LyricsLoader.isLyricMatch(
            track: track, candidate: candidate(platform: .netease, songID: "1")))
    }

    func testIsLyricMatchSplitArtistBeatsChannelName() {
        // The candidate artist matches the artist split out of
        // the title, not the channel name in the artist field.
        let track = youtubeTrack(title: "周杰伦 - 晴天", artist: "MusicTV Official")
        XCTAssertTrue(LyricsLoader.isLyricMatch(
            track: track, candidate: candidate(platform: .netease, songID: "1", artist: "周杰伦")))
    }

    func testIsLyricMatchDurationOnlyWhenNoArtist() {
        // No artist signal at all (no artist field, no split):
        // equal durations suffice, even though the candidate's
        // artist is unrelated to anything on the track.
        let track = youtubeTrack(title: "晴天", artist: nil)
        XCTAssertTrue(LyricsLoader.isLyricMatch(
            track: track, candidate: candidate(platform: .netease, songID: "1", artist: "林俊杰")))
    }

    func testIsLyricMatchRejectsSplitTitleMismatch() {
        // The split song title ("七里香") still does not match
        // the candidate ("晴天").
        let track = youtubeTrack(title: "周杰伦 - 七里香", artist: "JayChouVEVO")
        XCTAssertFalse(LyricsLoader.isLyricMatch(
            track: track, candidate: candidate(platform: .netease, songID: "1")))
    }

    func testIsLyricMatchRejectsNoArtistNoDuration() {
        // Strict: no artist signal and no durations — nothing
        // tells this "晴天" from any other song of the same title.
        let track = youtubeTrack(title: "晴天", artist: nil, duration: nil)
        XCTAssertFalse(LyricsLoader.isLyricMatch(
            track: track, candidate: candidate(platform: .netease, songID: "1", artist: "林俊杰", duration: nil)))
    }

    func testFallbackAcceptsArtistDashTitle() async {
        // End to end: a YouTube-style track reaches the fallback
        // and its lyric is fetched through the matched candidate.
        let log = CallLog()
        let netease = StubCatalog(platform: .netease, tracks: [candidate(platform: .netease, songID: "12345")],
                                  shouldThrow: false, log: log)
        let sut = loader(catalogs: [netease]) { [log] platform, songID in
            await log.recordFetch(platform: platform, songID: songID)
            return self.lyricLines()
        }
        let lyrics = await sut.load(track: youtubeTrack(title: "周杰伦 - 晴天", artist: "JayChouVEVO"))
        XCTAssertNotNil(lyrics)
        let fetched = await log.fetched
        XCTAssertEqual(fetched.count, 1)
    }
}
