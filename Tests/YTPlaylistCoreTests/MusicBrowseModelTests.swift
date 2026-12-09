import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import AlohaCore

// The browse session model (1.0.74): shelves live in the shared
// `MusicBrowseModel`, not in a view's @State — a second load while
// fresh must be a no-op, a failed catalog is retried alone, and a
// refresh or an expired lifetime refetches everything. Fake sources
// never touch the network; the old view-state implementation lived
// in SwiftUI and cannot run on Linux, so these tests pin the new
// contract rather than failing on the old code.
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

    /// A failed catalog is retried alone: the good catalog is not
    /// asked again, and its shelves stay on screen throughout.
    func testFailedSourceRetriedAlone() async {
        let qq = FakeBrowseSource(platform: .qq, result: .failure(FakeBrowseError()))
        let wy = FakeBrowseSource(platform: .netease, result: .success([shelf("playlists", platform: .netease, titles: ["b"])]))
        let model = MusicBrowseModel(sources: [qq, wy])
        await model.load()
        XCTAssertEqual(model.sections.map(\.id), ["playlists"])
        XCTAssertTrue(model.incomplete)
        XCTAssertEqual(model.failedPlatforms, [.qq])
        // The failed catalog answers next time; the good one is not re-asked.
        await qq.setResult(.success([shelf("charts", platform: .qq, titles: ["a"])]))
        await model.load()
        let qqCalls = await qq.calls
        XCTAssertEqual(qqCalls, 2)
        let wyCalls = await wy.calls
        XCTAssertEqual(wyCalls, 1)
        XCTAssertEqual(model.sections.map(\.id), ["charts", "playlists"])
        XCTAssertFalse(model.incomplete)
        XCTAssertTrue(model.failedPlatforms.isEmpty)
    }

    /// An empty answer is a failure (unless the source may be
    /// empty), not a success — the page retries it next time.
    func testEmptyAnswerCountsAsFailure() async {
        let qq = FakeBrowseSource(platform: .qq, result: .success([]))
        let wy = FakeBrowseSource(platform: .netease, result: .success([shelf("playlists", platform: .netease, titles: ["b"])]))
        let model = MusicBrowseModel(sources: [qq, wy])
        await model.load()
        XCTAssertTrue(model.incomplete)
        XCTAssertEqual(model.failedPlatforms, [.qq])
        await qq.setResult(.success([shelf("charts", platform: .qq, titles: ["a"])]))
        await model.load()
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
        await model.load()
        XCTAssertEqual(model.sections.map(\.id), ["charts", "playlists"])
    }
}
