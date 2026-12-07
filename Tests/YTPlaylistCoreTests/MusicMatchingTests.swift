import XCTest
@testable import YTPlaylistCore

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

    func testStripVersion() {
        XCTAssertEqual(MusicVersionTag.stripVersion(from: "晴天 (Live)"), "晴天")
        XCTAssertEqual(MusicVersionTag.stripVersion(from: "晴天 - Remix"), "晴天")
    }

    func testSameRecordingCoreTitleAndDuration() {
        let a = track("a", title: "晴天", duration: 269)
        let b = track("b", title: "晴天", duration: 271, platform: .netease)
        XCTAssertTrue(MusicMatching.sameRecording(a, b))
        // 4 s apart is a different cut.
        let c = track("c", title: "晴天", duration: 274, platform: .netease)
        XCTAssertFalse(MusicMatching.sameRecording(a, c))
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
