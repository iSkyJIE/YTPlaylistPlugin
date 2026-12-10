import XCTest
@testable import AlohaCore

// Music matching (Phase 4): normalize / version tags /
// sameRecording / merge / rank. Pure functions, no network.

final class MusicMatchingTests: XCTestCase {

    private func track(
        _ id: String, title: String, artist: String? = "周杰伦",
        duration: Double? = 269, platform: MusicPlatform = .qq, songID: String? = nil
    ) -> PlaylistTrack {
        PlaylistTrack(
            videoId: id, title: title, artist: artist,
            durationSeconds: duration,
            source: PlaylistSource(rawValue: platform.rawValue),
            catalogIDs: songID.map { [platform: $0] }
        )
    }

    func testNormalizeFullWidthAndBrackets() {
        XCTAssertEqual(MusicMatching.normalize("晴天（Ｌｉｖｅ）"), "晴天")
        XCTAssertEqual(MusicMatching.normalize("Qing Tian - Live"), "qingtian")
        XCTAssertEqual(MusicMatching.normalize("  晴天  "), "晴天")
    }

    func testVersionTags() {
        let tags = MusicVersionTag.tags(in: "晴天 (Live)")
        XCTAssertTrue(tags.contains("live"))
        XCTAssertTrue(MusicVersionTag.tags(in: "晴天（伴奏）").contains("伴奏"))
        XCTAssertTrue(MusicVersionTag.tags(in: "晴天 - Remix").contains("remix"))
        XCTAssertTrue(MusicVersionTag.tags(in: "晴天").isEmpty)
    }

    func testTrackTags() {
        // (1.0.99, G7) Yingxia `MusicTrack.tags` (`MusicModels.swift:56,81`): the version kinds
        // the title names, for the import choice view's pills.
        XCTAssertEqual(track("a", title: "晴天 (Live)").tags, [.live])
        XCTAssertEqual(track("b", title: "晴天").tags, [])
        XCTAssertEqual(track("c", title: "晴天 (伴奏版)").tags, [.instrumental])
    }

    func testStripVersion() {
        XCTAssertEqual(MusicVersionTag.stripVersion(from: "晴天 (Live)"), "晴天")
        XCTAssertEqual(MusicVersionTag.stripVersion(from: "晴天 - Remix"), "晴天")
    }

    func testSameRecordingCoreTitleAndDuration() {
        let a = track("a", title: "晴天", duration: 269)
        let b = track("b", title: "晴天", duration: 271, platform: .netease)
        XCTAssertTrue(MusicMatching.sameRecording(a, b))
        // Tolerance is `max(3s, 2%)` (Yingxia `MusicMatching.swift:91`):
        // 5 s apart on a 269 s track is still the same recording.
        let close = track("c", title: "晴天", duration: 274, platform: .netease)
        XCTAssertTrue(MusicMatching.sameRecording(a, close))
        // 11 s apart is a different cut.
        let far = track("d", title: "晴天", duration: 280, platform: .netease)
        XCTAssertFalse(MusicMatching.sameRecording(a, far))
    }

    func testSameRecordingArtistSetIntersects() {
        // Yingxia intersects the artist sets: a duet listed with
        // both artists still matches a listing with one of them.
        let duet = track("a", title: "晴天", artist: "周杰伦, 费玉清")
        let solo = track("b", title: "晴天", artist: "周杰伦", platform: .netease)
        XCTAssertTrue(MusicMatching.sameRecording(duet, solo))
        // No shared artist is still a mismatch.
        let other = track("c", title: "晴天", artist: "林俊杰", platform: .netease)
        XCTAssertFalse(MusicMatching.sameRecording(duet, other))
    }

    func testPinyinFold() {
        XCTAssertEqual(MusicMatching.pinyin("晴天"), "qingtian")
        XCTAssertEqual(MusicMatching.pinyin("周杰伦"), "zhoujielun")
        XCTAssertEqual(MusicMatching.pinyin("Hello"), "hello")
    }

    func testCoreQueryStripsVersionWords() {
        // Yingxia `MusicMatching.coreQuery` (`MusicMatching.swift:243-251`): a bare version
        // word in the query is stripped, so "晴天 live" names the studio title.
        XCTAssertEqual(MusicMatching.coreQuery("晴天 live"), "晴天")
        XCTAssertEqual(MusicMatching.coreQuery("晴天 Live 周杰伦"), "晴天周杰伦")
        XCTAssertEqual(MusicMatching.coreQuery("晴天"), "晴天")
        // Latin keywords match whole words only: "dj" is not stripped out of "adjust".
        XCTAssertEqual(MusicMatching.coreQuery("adjust"), "adjust")
        // Yingxia-exact quirk: the fold keeps bracket content, so the leftover "版" stays.
        XCTAssertEqual(MusicMatching.coreQuery("晴天 (伴奏版)"), "晴天版")
    }

    func testDirectHitByPinyin() {
        let t = track("a", title: "晴天")
        XCTAssertTrue(MusicMatching.isDirectHit(t, query: "qingtian"))
        XCTAssertTrue(MusicMatching.isDirectHit(t, query: "晴天"))
    }

    func testSameRecordingVersionTagsDisambiguate() {
        let studio = track("a", title: "晴天", duration: 269)
        let live = track("b", title: "晴天 (Live)", duration: 269, platform: .netease)
        XCTAssertFalse(MusicMatching.sameRecording(studio, live))
        // One side untagged is a wildcard.
        let untagged = track("c", title: "晴天", duration: 269, platform: .kuwo)
        XCTAssertTrue(MusicMatching.sameRecording(studio, untagged))
    }

    func testSameRecordingDifferentArtist() {
        let a = track("a", title: "晴天", artist: "周杰伦")
        let b = track("b", title: "晴天", artist: "林俊杰", platform: .netease)
        XCTAssertFalse(MusicMatching.sameRecording(a, b))
    }

    func testMergeUnionsCatalogIDs() {
        let qq = track("a", title: "晴天", songID: "qq-1")
        let ne = track("b", title: "晴天", platform: .netease, songID: "ne-2")
        let merged = MusicMatching.merge([[qq], [ne]])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].catalogIDs?[MusicPlatform.qq], "qq-1")
        XCTAssertEqual(merged[0].catalogIDs?[MusicPlatform.netease], "ne-2")
    }

    func testMergeKeepsDistinctTracks() {
        let a = track("a", title: "晴天")
        let b = track("b", title: "七里香", platform: .netease)
        XCTAssertEqual(MusicMatching.merge([[a], [b]]).count, 2)
    }

    func testRankDirectHitFirst() {
        // Both are direct hits once the tag is stripped — but the
        // plain "晴天" ranks ahead of "晴天 (Live)" for a query
        // without a version tag (tag agreement), even though the
        // live cut's platform (NetEase) outranks Kuwo.
        let other = track("a", title: "晴天 (Live)", platform: .netease)
        let exact = track("b", title: "晴天", platform: .kuwo)
        let ranked = MusicMatching.rank([other, exact], query: "晴天")
        XCTAssertEqual(ranked.first?.videoId, "b")
        XCTAssertTrue(MusicMatching.isDirectHit(exact, query: "晴天"))
        XCTAssertTrue(MusicMatching.isDirectHit(other, query: "晴天"))
        // And a query asking for the live cut prefers it.
        let rankedLive = MusicMatching.rank([other, exact], query: "晴天 Live")
        XCTAssertEqual(rankedLive.first?.videoId, "a")
    }

    func testMergeWithQueryRanksDirectHits() {
        let live = track("a", title: "晴天 (Live)", platform: .netease)
        let exact = track("b", title: "晴天", platform: .kuwo)
        let merged = MusicMatching.merge([[live], [exact]], query: "晴天")
        XCTAssertEqual(merged.first?.videoId, "b")
    }
}
