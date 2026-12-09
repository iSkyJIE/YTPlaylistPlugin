import Foundation
import XCTest
@testable import AlohaCore

// Keyword-search lyric fallback (1.0.10). Stubbed catalogs + stubbed
// lyric fetch — no network. Pure functions and local files only.

final class LyricsFallbackTests: XCTestCase {

    /// Records which catalogs were searched, with which queries,
    /// and which platform song IDs were fetched, so tests can prove
    /// ordering, prove the query was clean, and prove the fetch was
    /// (not) reached.
    private actor CallLog {
        var searchedPlatforms: [MusicPlatform] = []
        var searchedQueries: [String] = []
        var fetched: [(MusicPlatform, String)] = []
        func recordSearch(platform: MusicPlatform, query: String) {
            searchedPlatforms.append(platform)
            searchedQueries.append(query)
        }
        func recordFetch(platform: MusicPlatform, songID: String) { fetched.append((platform, songID)) }
    }

    private struct StubCatalog: MusicCatalogSource {
        let platform: MusicPlatform
        let tracks: [PlaylistTrack]
        let shouldThrow: Bool
        let log: CallLog

        func search(_ query: String, page: Int) async throws -> [PlaylistTrack] {
            await log.recordSearch(platform: platform, query: query)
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

    // MARK: - 《》 titles, quality tags, 45 s nearest rule

    /// The device track (2026-12-07): the 《》 song title is the
    /// real title, the channel is not a singer, and every NetEase
    /// candidate is more than 3 s from the 215 s track — the old
    /// code found nothing. The loader must search the clean title
    /// "不能成情人" and pick the nearest version, 邓岳章 201 s.
    func testFallbackPicksNearestVersionForBookTitleTrack() async {
        let log = CallLog()
        let tracks = [
            candidate(platform: .netease, songID: "ne-djy-194", title: "不能成情人", artist: "丁家怡", duration: 194),
            candidate(platform: .netease, songID: "ne-ciao-168", title: "不能成情人（男声版）", artist: "Ciao-T", duration: 168),
            candidate(platform: .netease, songID: "ne-deng-201", title: "不能成情人", artist: "邓岳章", duration: 201),
            candidate(platform: .netease, songID: "ne-djy-178", title: "不能成情人(开平DJ小鱼版)", artist: "丁家怡", duration: 178),
            candidate(platform: .netease, songID: "ne-djy-192", title: "不能成情人(港风电音)", artist: "丁家怡", duration: 192),
        ]
        let netease = StubCatalog(platform: .netease, tracks: tracks, shouldThrow: false, log: log)
        let sut = loader(catalogs: [netease]) { [log] platform, songID in
            await log.recordFetch(platform: platform, songID: songID)
            return self.lyricLines()
        }
        let track = youtubeTrack(
            title: "《不能成情人》- 深情粤语女声翻唱 | 和你竟不能绵绵情深，不能成情人 | (High-Quality Audio)",
            artist: "ZEROCHORD", duration: 203)
        let lyrics = await sut.load(track: track)
        XCTAssertNotNil(lyrics)
        let fetched = await log.fetched
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched.first?.0, .netease)
        XCTAssertEqual(fetched.first?.1, "ne-deng-201")
        let queries = await log.searchedQueries
        XCTAssertEqual(queries, ["不能成情人"])
    }

    func testIsLyricMatchBookTitleBeatsPipeSplit() {
        // The 《》 title wins over the " | " split: the last
        // segment "(High-Quality Audio)" is a quality tag, never
        // a song title.
        let track = youtubeTrack(
            title: "《不能成情人》- 深情粤语女声翻唱 | 和你竟不能绵绵情深，不能成情人 | (High-Quality Audio)",
            artist: "ZEROCHORD", duration: 215)
        XCTAssertTrue(LyricsLoader.isLyricMatch(
            track: track,
            candidate: candidate(platform: .netease, songID: "1", title: "不能成情人", artist: "邓岳章", duration: 213)))
        XCTAssertFalse(LyricsLoader.isLyricMatch(
            track: track,
            candidate: candidate(platform: .netease, songID: "1", title: "(High-Quality Audio)", artist: "邓岳章", duration: 213)))
    }

    func testFallbackSearchesCleanTitleForQualityTag() async {
        // "(High-Quality Audio)" strips, so the search query is
        // the clean title — not the raw title with the tag.
        let log = CallLog()
        let netease = StubCatalog(platform: .netease, tracks: [candidate(platform: .netease, songID: "12345")],
                                  shouldThrow: false, log: log)
        let sut = loader(catalogs: [netease]) { [log] platform, songID in
            await log.recordFetch(platform: platform, songID: songID)
            return self.lyricLines()
        }
        let lyrics = await sut.load(track: youtubeTrack(title: "晴天 (High-Quality Audio)", artist: nil))
        XCTAssertNotNil(lyrics)
        let queries = await log.searchedQueries
        XCTAssertEqual(queries, ["晴天"])
    }

    func testIsLyricMatchQualityTagsStrip() {
        // "(4K)" / "(HD)" are quality tags, not version tags:
        // they strip and the plain title matches.
        XCTAssertTrue(LyricsLoader.isLyricMatch(
            track: youtubeTrack(title: "晴天 (4K)"),
            candidate: candidate(platform: .netease, songID: "1")))
        XCTAssertTrue(LyricsLoader.isLyricMatch(
            track: youtubeTrack(title: "晴天 (HD)"),
            candidate: candidate(platform: .netease, songID: "1")))
    }

    func testFallbackNoArtistPicksNearestWithin45s() async {
        // No artist signal: the nearest by duration wins, even
        // though both are more than 3 s away — and ranking beats
        // search order (the 29 s candidate is listed first).
        let log = CallLog()
        let tracks = [
            candidate(platform: .netease, songID: "far", title: "晴天", artist: "周杰伦", duration: 240),
            candidate(platform: .netease, songID: "near", title: "晴天", artist: "林俊杰", duration: 265),
        ]
        let netease = StubCatalog(platform: .netease, tracks: tracks, shouldThrow: false, log: log)
        let sut = loader(catalogs: [netease]) { [log] platform, songID in
            await log.recordFetch(platform: platform, songID: songID)
            return self.lyricLines()
        }
        let lyrics = await sut.load(track: youtubeTrack(artist: nil))
        XCTAssertNotNil(lyrics)
        let fetched = await log.fetched
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched.first?.1, "near")
    }

    func testFallbackNoArtistRejectsWhenNearestBeyond45s() async {
        // No artist signal and the nearest candidate is still
        // more than 45 s away: no lyric, rather than a wrong one.
        let log = CallLog()
        let tracks = [
            candidate(platform: .netease, songID: "far1", title: "晴天", artist: "周杰伦", duration: 200),
            candidate(platform: .netease, songID: "far2", title: "晴天", artist: "林俊杰", duration: 210),
        ]
        let netease = StubCatalog(platform: .netease, tracks: tracks, shouldThrow: false, log: log)
        let sut = loader(catalogs: [netease]) { [log] platform, songID in
            await log.recordFetch(platform: platform, songID: songID)
            return self.lyricLines()
        }
        let lyrics = await sut.load(track: youtubeTrack(artist: nil))
        XCTAssertNil(lyrics)
        let fetched = await log.fetched
        XCTAssertTrue(fetched.isEmpty)
    }

    func testIsLyricMatchNoArtistDurationTolerance() {
        // No artist signal: the duration tolerance is Yingxia's
        // `max(3s, 2%)` (269s track → 5.4s), not the old 45s
        // window — two versions of one song routinely sit within
        // 45s of each other. 2s apart matches, 9s apart does not.
        let track = youtubeTrack(artist: nil)
        XCTAssertTrue(LyricsLoader.isLyricMatch(
            track: track, candidate: candidate(platform: .netease, songID: "1", duration: 267)))
        XCTAssertFalse(LyricsLoader.isLyricMatch(
            track: track, candidate: candidate(platform: .netease, songID: "1", duration: 260)))
    }
}
