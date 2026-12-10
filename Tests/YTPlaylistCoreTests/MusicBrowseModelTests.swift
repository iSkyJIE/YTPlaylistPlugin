import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import AlohaCore

// The browse session model (1.0.74): shelves live in the shared
// `MusicBrowseModel`, not in a view's @State — a second load while
// fresh must be a no-op, a failed catalog is retried alone, and a
// refresh or an expired lifetime refetches everything. (1.0.87: a
// failed catalog is left alone for five minutes before it is
// asked again — the backoff is an Aloha adaptation, not Yingxia —
// and an explicit retry asks at once.) Fake sources never touch
// the network; the old view-state implementation lived in SwiftUI
// and cannot run on Linux, so these tests pin the new contract
// rather than failing on the old code.
@MainActor
final class MusicBrowseModelTests: XCTestCase {

    private struct FakeBrowseError: Error {}

    private actor FakeBrowseSource: MusicBrowseSource {
        let platform: MusicPlatform
        var result: Result<[MusicBrowseSection], FakeBrowseError>
        var delay: Duration
        private(set) var calls = 0

        init(platform: MusicPlatform, result: Result<[MusicBrowseSection], FakeBrowseError>, delay: Duration = .zero) {
            self.platform = platform
            self.result = result
            self.delay = delay
        }

        func setResult(_ result: Result<[MusicBrowseSection], FakeBrowseError>) {
            self.result = result
        }

        func browseSections() async throws -> [MusicBrowseSection] {
            calls += 1
            if delay > .zero { try await Task.sleep(for: delay) }
            return try result.get()
        }
    }

    private func shelf(_ id: String, platform: MusicPlatform, titles: [String]) -> MusicBrowseSection {
        MusicBrowseSection(id: id, title: id, collections: titles.map {
            MusicCollection(kind: .playlist, platform: platform, collectionID: "fake-\($0)", title: $0)
        })
    }

    /// The fix itself: loading twice while fresh asks each catalog
    /// once and keeps the shelves — no re-fetch, no spinner.
    func testSecondLoadIsNoopWhenFresh() async {
        let qq = FakeBrowseSource(platform: .qq, result: .success([shelf("charts", platform: .qq, titles: ["a"])]))
        let wy = FakeBrowseSource(platform: .netease, result: .success([shelf("playlists", platform: .netease, titles: ["b"])]))
        let model = MusicBrowseModel(sources: [qq, wy])
        await model.load()
        XCTAssertEqual(model.sections.map(\.id), ["charts", "playlists"])
        XCTAssertFalse(model.loading)
        XCTAssertFalse(model.incomplete)
        XCTAssertTrue(model.failedPlatforms.isEmpty)
        await model.load()
        let qqCalls = await qq.calls
        XCTAssertEqual(qqCalls, 1)
        let wyCalls = await wy.calls
        XCTAssertEqual(wyCalls, 1)
        XCTAssertEqual(model.sections.map(\.id), ["charts", "playlists"])
    }

    /// A failed catalog is retried alone — but not at once
    /// (1.0.87): it is left alone for five minutes first, so a
    /// dead catalog is not re-fetched on every page appearance.
    /// The good catalog is not asked again, and its shelves stay
    /// on screen throughout; the failed one stays failed until
    /// the backoff passes.
    func testFailedSourceRetriedAlone() async {
        let qq = FakeBrowseSource(platform: .qq, result: .failure(FakeBrowseError()))
        let wy = FakeBrowseSource(platform: .netease, result: .success([shelf("playlists", platform: .netease, titles: ["b"])]))
        let model = MusicBrowseModel(sources: [qq, wy])
        let start = Date()
        await model.load(now: start)
        XCTAssertEqual(model.sections.map(\.id), ["playlists"])
        XCTAssertTrue(model.incomplete)
        XCTAssertEqual(model.failedPlatforms, [.qq])
        // Inside the backoff the failed catalog is not asked
        // again, and it stays failed.
        await model.load(now: start)
        let qqCallsAfterBackoff = await qq.calls
        let wyCallsAfterBackoff = await wy.calls
        XCTAssertEqual(qqCallsAfterBackoff, 1)
        XCTAssertEqual(wyCallsAfterBackoff, 1)
        XCTAssertTrue(model.incomplete)
        XCTAssertEqual(model.failedPlatforms, [.qq])
        // Past the backoff the failed catalog answers; the good
        // one is still not re-asked.
        await qq.setResult(.success([shelf("charts", platform: .qq, titles: ["a"])]))
        await model.load(now: start.addingTimeInterval(MusicBrowseModel.failureBackoff + 1))
        let qqCallsAfterRetry = await qq.calls
        let wyCallsAfterRetry = await wy.calls
        XCTAssertEqual(qqCallsAfterRetry, 2)
        XCTAssertEqual(wyCallsAfterRetry, 1)
        XCTAssertEqual(model.sections.map(\.id), ["charts", "playlists"])
        XCTAssertFalse(model.incomplete)
        XCTAssertTrue(model.failedPlatforms.isEmpty)
    }

    /// An explicit retry asks at once, backoff or not: the
    /// shelves' retry button and `reload(_:)` both use it.
    func testExplicitRetryBypassesBackoff() async {
        let qq = FakeBrowseSource(platform: .qq, result: .failure(FakeBrowseError()))
        let wy = FakeBrowseSource(platform: .netease, result: .success([shelf("playlists", platform: .netease, titles: ["b"])]))
        let model = MusicBrowseModel(sources: [qq, wy])
        let start = Date()
        await model.load(now: start)
        let qqCallsAfterFailure = await qq.calls
        XCTAssertEqual(qqCallsAfterFailure, 1)
        await qq.setResult(.success([shelf("charts", platform: .qq, titles: ["a"])]))
        await model.load(bypassBackoff: true, now: start)
        let qqCallsAfterBypass = await qq.calls
        let wyCallsAfterBypass = await wy.calls
        XCTAssertEqual(qqCallsAfterBypass, 2)
        XCTAssertEqual(wyCallsAfterBypass, 1)
        XCTAssertEqual(model.sections.map(\.id), ["charts", "playlists"])
        XCTAssertFalse(model.incomplete)
    }

    /// A catalog that answers again after failing clears its
    /// backoff: the next failure starts a fresh five minutes.
    func testSuccessClearsBackoff() async {
        let qq = FakeBrowseSource(platform: .qq, result: .failure(FakeBrowseError()))
        let wy = FakeBrowseSource(platform: .netease, result: .success([shelf("playlists", platform: .netease, titles: ["b"])]))
        let model = MusicBrowseModel(sources: [qq, wy])
        let start = Date()
        await model.load(now: start)
        await qq.setResult(.success([shelf("charts", platform: .qq, titles: ["a"])]))
        await model.load(bypassBackoff: true, now: start)
        XCTAssertFalse(model.incomplete)
        // Failing again starts a new backoff from this load.
        await qq.setResult(.failure(FakeBrowseError()))
        await model.reload(.qq)
        let qqCallsAfterSecondFailure = await qq.calls
        XCTAssertEqual(qqCallsAfterSecondFailure, 3)
        XCTAssertTrue(model.incomplete)
        XCTAssertEqual(model.failedPlatforms, [.qq])
        await model.load(now: start.addingTimeInterval(60))
        let qqCallsInsideBackoff = await qq.calls
        XCTAssertEqual(qqCallsInsideBackoff, 3)
        await model.load(now: start.addingTimeInterval(MusicBrowseModel.failureBackoff + 61))
        let qqCallsAfterBackoff = await qq.calls
        XCTAssertEqual(qqCallsAfterBackoff, 4)
    }

    /// An empty answer is a failure (unless the source may be
    /// empty), not a success — the page retries it next time,
    /// once the backoff (1.0.87) has passed.
    func testEmptyAnswerCountsAsFailure() async {
        let qq = FakeBrowseSource(platform: .qq, result: .success([]))
        let wy = FakeBrowseSource(platform: .netease, result: .success([shelf("playlists", platform: .netease, titles: ["b"])]))
        let model = MusicBrowseModel(sources: [qq, wy])
        let start = Date()
        await model.load(now: start)
        XCTAssertTrue(model.incomplete)
        XCTAssertEqual(model.failedPlatforms, [.qq])
        await qq.setResult(.success([shelf("charts", platform: .qq, titles: ["a"])]))
        await model.load(now: start.addingTimeInterval(MusicBrowseModel.failureBackoff + 1))
        XCTAssertEqual(model.sections.map(\.id), ["charts", "playlists"])
        XCTAssertFalse(model.incomplete)
    }

    /// `refresh` refetches every catalog, even while fresh.
    func testRefreshRefetchesEverything() async {
        let qq = FakeBrowseSource(platform: .qq, result: .success([shelf("charts", platform: .qq, titles: ["a"])]))
        let wy = FakeBrowseSource(platform: .netease, result: .success([shelf("playlists", platform: .netease, titles: ["b"])]))
        let model = MusicBrowseModel(sources: [qq, wy])
        await model.load()
        await model.load(refresh: true)
        let qqCalls = await qq.calls
        XCTAssertEqual(qqCalls, 2)
        let wyCalls = await wy.calls
        XCTAssertEqual(wyCalls, 2)
        XCTAssertEqual(model.sections.map(\.id), ["charts", "playlists"])
    }

    /// Inside the 6-hour lifetime a load is a no-op; past it, every
    /// catalog is asked again.
    func testStaleRefetchesEverything() async {
        let qq = FakeBrowseSource(platform: .qq, result: .success([shelf("charts", platform: .qq, titles: ["a"])]))
        let wy = FakeBrowseSource(platform: .netease, result: .success([shelf("playlists", platform: .netease, titles: ["b"])]))
        let model = MusicBrowseModel(sources: [qq, wy])
        let start = Date()
        await model.load(now: start)
        await model.load(now: start.addingTimeInterval(60 * 60))
        var qqCalls = await qq.calls
        var wyCalls = await wy.calls
        XCTAssertEqual(qqCalls, 1)
        XCTAssertEqual(wyCalls, 1)
        await model.load(now: start.addingTimeInterval(MusicBrowseModel.lifetime + 1))
        qqCalls = await qq.calls
        wyCalls = await wy.calls
        XCTAssertEqual(qqCalls, 2)
        XCTAssertEqual(wyCalls, 2)
    }

    /// Leaving the page mid-fetch cancels it; that is not a failure,
    /// and the next visit finishes it.
    func testCancelledLoadIsNotFailure() async {
        let slow = FakeBrowseSource(platform: .qq, result: .success([shelf("charts", platform: .qq, titles: ["a"])]), delay: .seconds(2))
        let fast = FakeBrowseSource(platform: .netease, result: .success([shelf("playlists", platform: .netease, titles: ["b"])]))
        let model = MusicBrowseModel(sources: [slow, fast])
        let task = Task { await model.load() }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await task.value
        XCTAssertFalse(model.incomplete)
        XCTAssertTrue(model.failedPlatforms.isEmpty)
        XCTAssertFalse(model.loading)
        // The next visit finishes the load: the slow catalog answers.
        // (1.0.87: the cancelled attempt leaves no backoff behind,
        // so the next visit asks it at once instead of waiting
        // five minutes.)
        await model.load()
        let slowCallsAfterRetry = await slow.calls
        XCTAssertEqual(slowCallsAfterRetry, 2)
        XCTAssertEqual(model.sections.map(\.id), ["charts", "playlists"])
    }
}
