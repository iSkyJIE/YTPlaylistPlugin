import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import AlohaCore

/// A URLProtocol that accepts any request and never answers: the
/// hanging endpoint for the 1.0.70 cancellation tests.
/// `stopLoading` is called when the task is cancelled.
private final class HangingURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
}

// The resolution chain: order, disabled skip, platform skip,
// all-fail, and the per-service budgets. Fake providers never
// touch the network.

final class SourceResolverTests: XCTestCase {

    struct FakeProvider: MusicStreamProvider {
        let id: String
        let platforms: Set<MusicPlatform>
        let result: Result<ResolvedSourceStream, SourceError>

        func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality, key: String) async throws -> ResolvedSourceStream {
            try result.get()
        }
    }

    private static func stream(_ url: String, provider: String) -> ResolvedSourceStream {
        ResolvedSourceStream(url: URL(string: url)!, upstream: provider)
    }

    private static func order() -> [MusicRoutes.Route] {
        [
            MusicRoutes.Route(.qq, "vkeys"),
            MusicRoutes.Route(.netease, "gdstudio"),
            MusicRoutes.Route(.netease, "xinghai"),
        ]
    }

    func testParallelWaveEarlierRouteWinsWithinGrace() async throws {
        // (1.0.85) The 1.0.68 contract was arrival-wins: the first
        // answer won, not the first route in order — GD is earlier
        // in the order but answers slowly, Xinghai answers fast
        // and won. That let a fast bad answer from a low-priority
        // source beat the good channel. The winner is order-gated
        // now: Xinghai's fast success is held for the 1 s grace
        // while GD is still unanswered, and GD's success at 0.3 s
        // wins instead. The elapsed lower bound proves the hold
        // happened — arrival-wins would have returned Xinghai at
        // ~0.05 s — so this test fails on the old code.
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .failure(.noResource)),
                DelayedProvider(id: "gdstudio", platforms: [.netease], delayNanoseconds: 300_000_000, result: .success(Self.stream("https://example.com/gd.mp3", provider: "gdstudio"))),
                DelayedProvider(id: "xinghai", platforms: [.netease], delayNanoseconds: 50_000_000, result: .success(Self.stream("https://example.com/xh.mp3", provider: "xinghai"))),
            ],
            order: Self.order()
        )
        let start = Date()
        let stream = try await resolver.select(
            trackIDs: [.qq: "001", .netease: "123"],
            quality: .high, key: ""
        ).stream
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/gd.mp3")
        XCTAssertEqual(stream.upstream, "gdstudio")
        XCTAssertGreaterThanOrEqual(elapsed, 0.2)
        XCTAssertLessThan(elapsed, 1.0)
    }

    func testDisabledChannelSkipped() async {
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .failure(.noResource)),
                FakeProvider(id: "gdstudio", platforms: [.netease], result: .success(Self.stream("https://example.com/gd.mp3", provider: "gdstudio"))),
            ],
            order: Self.order()
        )
        do {
            _ = try await resolver.select(
                trackIDs: [.qq: "001", .netease: "123"],
                quality: .high, key: "", disabledProviders: ["gdstudio"]
            )
            XCTFail("expected the last channel error")
        } catch {
            XCTAssertEqual(error as? SourceError, .noResource)
        }
    }

    func testPlatformWithoutIDSkipped() async throws {
        // The track only has a QQ id: the NetEase routes are
        // skipped, vkeys answers.
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .success(Self.stream("https://example.com/qq.mp3", provider: "vkeys"))),
                FakeProvider(id: "gdstudio", platforms: [.netease], result: .success(Self.stream("https://example.com/gd.mp3", provider: "gdstudio"))),
            ],
            order: Self.order()
        )
        let stream = try await resolver.select(
            trackIDs: [.qq: "001"], quality: .high, key: ""
        ).stream
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/qq.mp3")
    }

    func testNoRouteAttemptedThrowsNoChannels() async {
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .success(Self.stream("https://example.com/qq.mp3", provider: "vkeys"))),
            ],
            order: Self.order()
        )
        do {
            // A Migu-only track: no route in the order has an id.
            _ = try await resolver.select(
                trackIDs: [.migu: "1_2"], quality: .high, key: ""
            )
            XCTFail("expected noChannels")
        } catch {
            XCTAssertEqual(error as? SourceError, .noChannels)
        }
    }

    func testAllFailThrowsLastError() async {
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .failure(.noResource)),
                FakeProvider(id: "gdstudio", platforms: [.netease], result: .failure(.rateLimited(until: nil))),
            ],
            order: Self.order()
        )
        do {
            _ = try await resolver.select(
                trackIDs: [.qq: "001", .netease: "123"], quality: .high, key: ""
            )
            XCTFail("expected the last error")
        } catch {
            if case .rateLimited = error as? SourceError { return }
            XCTFail("expected rateLimited, got \(error)")
        }
    }

    func testBudgetAdmitsThenLimits() throws {
        var budget = SourceBudget()
        let now = Date()
        // Limit 1: the first request passes, the second (inside
        // the same 5-minute window) is refused.
        try budget.admit(service: "gdstudio", limit: 1, now: now)
        XCTAssertEqual(budget.remaining(service: "gdstudio", limit: 1, now: now), 0)
        XCTAssertThrowsError(try budget.admit(service: "gdstudio", limit: 1, now: now)) { error in
            if case .rateLimited = error as? SourceError { return }
            XCTFail("expected rateLimited, got \(error)")
        }
        // After the window passes, the budget is fresh again.
        XCTAssertEqual(
            budget.remaining(service: "gdstudio", limit: 1, now: now.addingTimeInterval(5 * 60 + 1)),
            1
        )
        try budget.admit(service: "gdstudio", limit: 1, now: now.addingTimeInterval(5 * 60 + 1))
    }

    func testResolverPassesTrackToProviders() async throws {
        // Providers that need more than an ID (LX sources need the
        // title/artist for musicInfo) receive the track through the
        // track-based overload; the resolver forwards it.
        final class TrackCapturingProvider: MusicStreamProvider, @unchecked Sendable {
            let id = "lx-test"
            let platforms: Set<MusicPlatform> = [.qq]
            var seenTrack: PlaylistTrack?
            func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality, key: String) async throws -> ResolvedSourceStream {
                throw SourceError.noResource
            }
            func resolve(_ songID: String, platform: MusicPlatform, track: PlaylistTrack?, quality: MusicAudioQuality, key: String) async throws -> ResolvedSourceStream {
                seenTrack = track
                return ResolvedSourceStream(url: URL(string: "https://example.com/lx.mp3")!, upstream: "lx-test")
            }
        }
        let provider = TrackCapturingProvider()
        let resolver = SourceResolver(
            providers: [provider],
            order: [MusicRoutes.Route(.qq, "lx-test")]
        )
        let track = PlaylistTrack(
            videoId: "004abc", title: "晴天", artist: "周杰伦",
            durationSeconds: 259, source: .qq, catalogIDs: [.qq: "004abc"])
        let stream = try await resolver.select(
            trackIDs: track.allSongIDs, track: track, quality: .high, key: "").stream
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/lx.mp3")
        XCTAssertEqual(provider.seenTrack?.title, "晴天")
        XCTAssertEqual(provider.seenTrack?.artist, "周杰伦")
    }

    func testResolverHonoursBudget() async throws {
        // GD with a budget of 1: the first select succeeds, the
        // second select skips GD (rate-limited) and fails with the
        // recorded error.
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "gdstudio", platforms: [.netease], result: .success(Self.stream("https://example.com/gd.mp3", provider: "gdstudio"))),
            ],
            order: [MusicRoutes.Route(.netease, "gdstudio")],
            budgets: ["gdstudio": 1]
        )
        let first = try await resolver.select(trackIDs: [.netease: "123"], quality: .high, key: "").stream
        XCTAssertEqual(first.url.absoluteString, "https://example.com/gd.mp3")
        do {
            _ = try await resolver.select(trackIDs: [.netease: "123"], quality: .high, key: "")
            XCTFail("expected rateLimited after the budget is spent")
        } catch {
            if case .rateLimited = error as? SourceError { return }
            XCTFail("expected rateLimited, got \(error)")
        }
    }

    // MARK: - Phase 4: parallel wave, companion, verifier

    struct DelayedProvider: MusicStreamProvider {
        let id: String
        let platforms: Set<MusicPlatform>
        let delayNanoseconds: UInt64
        let result: Result<ResolvedSourceStream, SourceError>

        func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality, key: String) async throws -> ResolvedSourceStream {
            try await Task.sleep(nanoseconds: delayNanoseconds)
            return try result.get()
        }
    }

    struct FakeCatalog: MusicCatalogSource {
        let platform: MusicPlatform
        let tracks: [PlaylistTrack]
        var seenQuery: String?
        /// Answer delay, to pin which catalog completes first
        /// (the companion tests use it to make the old first-hit
        /// code fail deterministically).
        let delayNanoseconds: UInt64

        init(platform: MusicPlatform, tracks: [PlaylistTrack], delayNanoseconds: UInt64 = 0) {
            self.platform = platform
            self.tracks = tracks
            self.delayNanoseconds = delayNanoseconds
        }

        func search(_ query: String, page: Int) async throws -> [PlaylistTrack] {
            if delayNanoseconds > 0 { try await Task.sleep(nanoseconds: delayNanoseconds) }
            return tracks
        }
    }

    func testParallelWaveHeldSuccessReturnsWhenEarlierRouteFails() async throws {
        // (1.0.85) Slow failure (0.5 s) vs fast success (0.05 s):
        // the fast success is from the LATER route, so it is
        // held while the earlier route is unanswered, and
        // returned as soon as the earlier route fails at 0.5 s —
        // the wave does not wait out the 15 s deadline for it.
        // The elapsed lower bound proves the hold happened:
        // arrival-wins would have returned at ~0.05 s, so this
        // test fails on the old code.
        let resolver = SourceResolver(
            providers: [
                DelayedProvider(id: "slow", platforms: [.qq], delayNanoseconds: 500_000_000, result: .failure(.noResource)),
                DelayedProvider(id: "fast", platforms: [.qq], delayNanoseconds: 50_000_000, result: .success(Self.stream("https://example.com/fast.mp3", provider: "fast"))),
            ],
            order: [
                MusicRoutes.Route(.qq, "slow"),
                MusicRoutes.Route(.qq, "fast"),
            ]
        )
        let start = Date()
        let stream = try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "").stream
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/fast.mp3")
        XCTAssertGreaterThanOrEqual(elapsed, 0.35)
        XCTAssertLessThan(elapsed, 1.0)
    }

    func testTailRoutesRaceInParallel() async throws {
        // (1.0.68) Every usable route races in one wave: the 8th
        // route — past the old first-4 window — wins fast. The
        // old first-4 + serial rest would have needed ~1.7 s
        // here (0.4 s first wave, then three 0.4 s serial
        // failures before the tail was even asked).
        var providers: [any MusicStreamProvider] = []
        var order: [MusicRoutes.Route] = []
        for i in 1...7 {
            providers.append(DelayedProvider(id: "r\(i)", platforms: [.qq], delayNanoseconds: 400_000_000, result: .failure(.noResource)))
            order.append(MusicRoutes.Route(.qq, "r\(i)"))
        }
        providers.append(DelayedProvider(id: "tail", platforms: [.qq], delayNanoseconds: 50_000_000, result: .success(Self.stream("https://example.com/tail.mp3", provider: "tail"))))
        order.append(MusicRoutes.Route(.qq, "tail"))
        let resolver = SourceResolver(providers: providers, order: order)
        let start = Date()
        let stream = try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "").stream
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/tail.mp3")
        XCTAssertEqual(stream.upstream, "tail")
        XCTAssertLessThan(elapsed, 1.0)
    }

    func testParallelWaveEnforcesDeadline() async {
        // (1.0.68) The wave's timer ends the selection at the
        // deadline: one route that hangs 30 s must not hold the
        // wave open — the selection throws .timeout after ~1 s
        // (injected budget), not after the route answers.
        let resolver = SourceResolver(
            providers: [
                DelayedProvider(id: "hang", platforms: [.qq], delayNanoseconds: 30_000_000_000, result: .failure(.noResource)),
            ],
            order: [MusicRoutes.Route(.qq, "hang")],
            selectionTimeout: 1
        )
        let start = Date()
        do {
            _ = try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "")
            XCTFail("a hanging route must time out")
        } catch let error as SourceError {
            XCTAssertEqual(error, .timeout)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5.0)
    }

    // MARK: - 1.0.70: cancelled continuations end the wave

    /// One-shot box for `race` below. A nested type (a local type
    /// cannot be declared in a generic function or in a closure in
    /// a generic context).
    private final class RaceBox<T>: @unchecked Sendable {
        let gate = NSLock()
        var done = false
        let continuation: CheckedContinuation<Result<T, Error>?, Never>
        init(_ continuation: CheckedContinuation<Result<T, Error>?, Never>) {
            self.continuation = continuation
        }
        func resume(_ value: Result<T, Error>?) {
            gate.lock()
            guard !done else { gate.unlock(); return }
            done = true
            gate.unlock()
            continuation.resume(returning: value)
        }
    }

    /// Race an operation against a watchdog: the operation's
    /// result, or nil when the watchdog fires first. The operation
    /// runs in an unstructured task, so a hung operation is
    /// abandoned (not waited for) when the watchdog wins — a
    /// regression fails the test instead of hanging the runner.
    private static func race<T>(
        _ operation: @escaping @Sendable () async throws -> T,
        timeout seconds: TimeInterval
    ) async -> Result<T, Error>? {
        await withCheckedContinuation { continuation in
            let box = RaceBox<T>(continuation)
            let opTask = Task {
                let result: Result<T, Error>
                do { result = .success(try await operation()) }
                catch { result = .failure(error) }
                box.resume(result)
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                box.resume(nil)
                opTask.cancel()
            }
        }
    }

    func testFetchDataCancellationEndsPromptly() async {
        // (1.0.70) fetchData must end when its task is cancelled:
        // the old continuation never resumed, so a cancelled wave
        // waited for the request's own timeout. The endpoint never
        // answers; the fetch is cancelled after 0.3 s and must
        // throw (the cancelled request) well within 2 s. The
        // elapsed lower bound proves the endpoint really hung
        // until the cancel — if it failed fast (protocol ignored),
        // the fetch would throw before the cancel and the test
        // fails here instead of passing vacuously.
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HangingURLProtocol.self]
        let session = URLSession(configuration: config)
        let url = URL(string: "https://hang.local/slow")!
        let start = Date()
        let result = await Self.race({
            let fetchTask = Task { try await session.fetchData(from: url) }
            try? await Task.sleep(for: .milliseconds(300))
            fetchTask.cancel()
            return try await fetchTask.value
        }, timeout: 2)
        let elapsed = Date().timeIntervalSince(start)
        guard let result else {
            XCTFail("fetchData did not end within 2 s of cancellation")
            return
        }
        XCTAssertGreaterThanOrEqual(elapsed, 0.25, "the endpoint answered before the cancel — the hanging endpoint is broken")
        XCTAssertLessThan(elapsed, 2.0)
        if case .success = result {
            XCTFail("the hanging endpoint answered — the test endpoint is broken")
        }
    }

    func testWaveExitsPromptlyAfterWinDespiteHangingFetch() async throws {
        // (1.0.70) The 1.0.68 regression: a fast channel wins at
        // 0.05 s, but a hanging route (a fetch that never answers
        // — the shape of a cold LX load or a stuck channel) held
        // the wave open until its own timeout (7.5 s / 20 s)
        // because the continuation never resumed on cancel, so
        // every song waited for the slowest route and a cold LX
        // source timed the whole selection out. With the fix the
        // losers end at once and the selection returns in well
        // under 1 s.
        final class HangingFetchProvider: MusicStreamProvider, @unchecked Sendable {
            let id: String
            let platforms: Set<MusicPlatform> = [.qq]
            let session: URLSession
            var entered = false
            init(id: String, session: URLSession) {
                self.id = id
                self.session = session
            }
            func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality, key: String) async throws -> ResolvedSourceStream {
                entered = true
                _ = try await session.fetchData(from: URL(string: "https://hang.local/slow")!)
                // Unreachable: the endpoint never answers.
                throw SourceError.noResource
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HangingURLProtocol.self]
        let session = URLSession(configuration: config)
        let hanging = HangingFetchProvider(id: "hang", session: session)
        let resolver = SourceResolver(
            providers: [
                DelayedProvider(id: "fast", platforms: [.qq], delayNanoseconds: 50_000_000, result: .success(Self.stream("https://example.com/fast.mp3", provider: "fast"))),
                hanging,
            ],
            order: [
                MusicRoutes.Route(.qq, "fast"),
                MusicRoutes.Route(.qq, "hang"),
            ]
        )
        let start = Date()
        let result = await Self.race(
            { try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "") },
            timeout: 2
        )
        guard let result else {
            XCTFail("select did not return within 2 s after the fast win")
            return
        }
        let stream = try result.get().stream
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/fast.mp3")
        XCTAssertEqual(stream.upstream, "fast")
        XCTAssertTrue(hanging.entered, "the hanging route was never asked")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }

    // MARK: - 1.0.73: cancelled waits forward to the load task

    func testWaveExitsPromptlyAfterWinDespiteColdLoad() async throws {
        // (1.0.73) The 1.0.70 shape, still broken: a fast channel
        // wins at 0.05 s, but a cold LX load — an unstructured
        // task + await task.value, the shape of
        // JSCSourceRuntime.load — held the wave open until the
        // load finished (~20 s in production, 5 s here) because
        // awaiting a task's value does not respond to the wave's
        // cancel. With the 1.0.73 forwarding in load, the loser
        // ends at once and select returns in well under 1 s.
        // The cold provider below mirrors the fixed shape;
        // written in the old shape (plain await task.value) this
        // test takes ~5 s and fails the 2 s watchdog — verified
        // by running it that way first.
        struct ColdLoadProvider: MusicStreamProvider {
            let id: String = "lx:cold"
            let platforms: Set<MusicPlatform> = [.qq]
            func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality, key: String) async throws -> ResolvedSourceStream {
                let task = Task<String, Error> {
                    try await Task.sleep(for: .seconds(5))
                    return "https://example.com/lx.mp3"
                }
                let urlString = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
                return ResolvedSourceStream(url: URL(string: urlString)!, claimedQuality: "128k", upstream: "lx:cold")
            }
        }
        let resolver = SourceResolver(
            providers: [
                DelayedProvider(id: "fast", platforms: [.qq], delayNanoseconds: 50_000_000, result: .success(Self.stream("https://example.com/fast.mp3", provider: "fast"))),
                ColdLoadProvider(),
            ],
            order: [
                MusicRoutes.Route(.qq, "fast"),
                MusicRoutes.Route(.qq, "lx:cold"),
            ]
        )
        let start = Date()
        let result = await Self.race(
            { try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "") },
            timeout: 2
        )
        guard let result else {
            XCTFail("select did not return within 2 s after the fast win")
            return
        }
        let stream = try result.get().stream
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/fast.mp3")
        XCTAssertEqual(stream.upstream, "fast")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }

    func testAwaitTaskValueIgnoresCancellation() async {
        // (1.0.73) The premise the fix rests on, pinned:
        // awaiting an unstructured task's value does NOT respond
        // to the waiting task being cancelled — the waiter still
        // waits for the inner task to finish (the investigation
        // measured ~10 s with a 10 s load; 5 s here to keep the
        // suite fast — the semantics, not the duration, is
        // what's pinned). If this ever returns promptly, the
        // premise of the 1.0.73 forwarding is wrong.
        let start = Date()
        let waiter = Task<String, Error> {
            let inner = Task<String, Error> {
                try await Task.sleep(for: .seconds(5))
                return "done"
            }
            return try await inner.value
        }
        try? await Task.sleep(for: .milliseconds(300))
        waiter.cancel()
        let value = try? await waiter.value
        XCTAssertEqual(value, "done")
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 4.0, "the waiter returned before the inner task finished — await task.value responded to cancel")
    }

    func testForwardedCancellationEndsPromptly() async {
        // (1.0.73) The same wait with the cancel forwarded to
        // the inner task ends at once — this is the shape
        // JSCSourceRuntime.load and LXSourceLibraryStore
        // .checkForUpdates now use. If the forwarding is ever
        // removed, this test fails.
        let start = Date()
        let waiter = Task<String, Error> {
            let inner = Task<String, Error> {
                try await Task.sleep(for: .seconds(5))
                return "done"
            }
            return try await withTaskCancellationHandler {
                try await inner.value
            } onCancel: {
                inner.cancel()
            }
        }
        try? await Task.sleep(for: .milliseconds(300))
        waiter.cancel()
        do {
            _ = try await waiter.value
            XCTFail("the forwarded wait should have thrown on cancel")
        } catch is CancellationError {
            // Expected: the inner sleep threw on cancel and the
            // wait rethrew it.
        } catch {
            XCTFail("wrong error type: \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.0)
    }

    // MARK: - 1.0.85: order-gated winner

    func testOrderGatedWinnerEarlyFailureUsesLateSuccess() async throws {
        // (1.0.85) The early route fails fast (0.05 s) and the
        // late route succeeds (0.3 s): the late success is used —
        // holding a later success while earlier routes are
        // unanswered must never starve it when those routes
        // fail. This pins the new contract; it also passes on
        // the old arrival-wins code (the late success was the
        // only success there too), so it is not a regression
        // test — the two tests above are.
        let resolver = SourceResolver(
            providers: [
                DelayedProvider(id: "early", platforms: [.qq], delayNanoseconds: 50_000_000, result: .failure(.noResource)),
                DelayedProvider(id: "late", platforms: [.qq], delayNanoseconds: 300_000_000, result: .success(Self.stream("https://example.com/late.mp3", provider: "late"))),
            ],
            order: [
                MusicRoutes.Route(.qq, "early"),
                MusicRoutes.Route(.qq, "late"),
            ]
        )
        let start = Date()
        let stream = try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "").stream
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/late.mp3")
        XCTAssertEqual(stream.upstream, "late")
        XCTAssertLessThan(elapsed, 1.0)
    }

    func testOrderGatedWinnerEarliestWinsImmediately() async throws {
        // (1.0.85) The earliest route wins first (0.05 s) while
        // a later route is still hanging: the success returns at
        // once — the grace only applies when a LATER route wins
        // while an earlier one is unanswered, never to the
        // earliest route itself. This pins the new contract; it
        // also passes on the old code (first-wins returned at
        // once there too), so it is not a regression test.
        let resolver = SourceResolver(
            providers: [
                DelayedProvider(id: "early", platforms: [.qq], delayNanoseconds: 50_000_000, result: .success(Self.stream("https://example.com/early.mp3", provider: "early"))),
                DelayedProvider(id: "late", platforms: [.qq], delayNanoseconds: 2_000_000_000, result: .failure(.noResource)),
            ],
            order: [
                MusicRoutes.Route(.qq, "early"),
                MusicRoutes.Route(.qq, "late"),
            ]
        )
        let start = Date()
        let stream = try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "").stream
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/early.mp3")
        XCTAssertEqual(stream.upstream, "early")
        XCTAssertLessThan(elapsed, 1.0)
    }

    func testOrderGatedWinnerHeldSuccessReturnsAtGraceExpiry() async throws {
        // (1.0.85) The early route hangs (30 s) and the late
        // route succeeds fast (0.05 s): the late success is held
        // for the 1 s grace, then returned — the wave does not
        // wait for the hanging route or the 15 s deadline. The
        // elapsed lower bound proves the grace ran: arrival-wins
        // would have returned at ~0.05 s, so this test fails on
        // the old code. The hanging route's sleep is cancelled
        // when the wave returns (1.0.70/1.0.73), so the suite
        // does not wait out its 30 s.
        let resolver = SourceResolver(
            providers: [
                DelayedProvider(id: "hang", platforms: [.qq], delayNanoseconds: 30_000_000_000, result: .failure(.noResource)),
                DelayedProvider(id: "late", platforms: [.qq], delayNanoseconds: 50_000_000, result: .success(Self.stream("https://example.com/late.mp3", provider: "late"))),
            ],
            order: [
                MusicRoutes.Route(.qq, "hang"),
                MusicRoutes.Route(.qq, "late"),
            ]
        )
        let start = Date()
        let result = await Self.race(
            { try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "") },
            timeout: 3
        )
        guard let result else {
            XCTFail("select did not return within 3 s after the grace expired")
            return
        }
        let stream = try result.get().stream
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/late.mp3")
        XCTAssertEqual(stream.upstream, "late")
        XCTAssertGreaterThanOrEqual(elapsed, 0.9)
        XCTAssertLessThan(elapsed, 2.0)
    }

    func testCompanionFindsOtherPlatformID() async throws {
        // QQ fails for this song; the NetEase catalog has the same
        // recording, so the NetEase channel resolves it.
        let track = PlaylistTrack(
            videoId: "t1", title: "晴天", artist: "周杰伦",
            durationSeconds: 269, source: .qq, catalogIDs: [.qq: "qq-1"])
        let companion = PlaylistTrack(
            videoId: "t1", title: "晴天", artist: "周杰伦",
            durationSeconds: 269, source: .qq,
            catalogIDs: [.qq: "qq-1", .netease: "ne-2"])
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .failure(.noResource)),
                FakeProvider(id: "gdstudio", platforms: [.netease], result: .success(Self.stream("https://example.com/gd.mp3", provider: "gdstudio"))),
            ],
            order: [
                MusicRoutes.Route(.qq, "vkeys"),
                MusicRoutes.Route(.netease, "gdstudio"),
            ],
            catalogs: [FakeCatalog(platform: .netease, tracks: [companion])]
        )
        let stream = try await resolver.select(
            trackIDs: track.allSongIDs, track: track, quality: .high, key: "").stream
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/gd.mp3")
    }

    func testCompanionSkipsOwnPlatformCatalog() async throws {
        // The bug (1.0.50): the companion lookup searched every
        // catalog and returned the first hit's ids at once, so the
        // QQ catalog usually answered first with the song itself
        // and the NetEase twin was never tried. Yingxia
        // `MusicCompanionFinder.find` only searches catalogs for
        // platforms the track has no id for, and merges across
        // them. The QQ twin here carries only the QQ id (the real
        // shape); the NetEase twin only the NetEase id. The
        // NetEase catalog answers 200 ms after the QQ one, so the
        // old first-hit code deterministically returned the QQ-only
        // ids and threw; the fixed code never asks the QQ catalog.
        let track = PlaylistTrack(
            videoId: "t1", title: "晴天", artist: "周杰伦",
            durationSeconds: 269, source: .qq, catalogIDs: [.qq: "qq-1"])
        let qqTwin = PlaylistTrack(
            videoId: "t1", title: "晴天", artist: "周杰伦",
            durationSeconds: 269, source: .qq, catalogIDs: [.qq: "qq-1"])
        let neTwin = PlaylistTrack(
            videoId: "t1", title: "晴天", artist: "周杰伦",
            durationSeconds: 269, source: .netease, catalogIDs: [.netease: "ne-2"])
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .failure(.noResource)),
                FakeProvider(id: "gdstudio", platforms: [.netease], result: .success(Self.stream("https://example.com/gd.mp3", provider: "gdstudio"))),
            ],
            order: [
                MusicRoutes.Route(.qq, "vkeys"),
                MusicRoutes.Route(.netease, "gdstudio"),
            ],
            catalogs: [
                FakeCatalog(platform: .qq, tracks: [qqTwin]),
                FakeCatalog(platform: .netease, tracks: [neTwin], delayNanoseconds: 200_000_000),
            ]
        )
        let stream = try await resolver.select(
            trackIDs: track.allSongIDs, track: track, quality: .high, key: "").stream
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/gd.mp3")
    }

    func testCompanionMergesAcrossCatalogs() async throws {
        // Matches merge across catalogs (Yingxia `find` merges
        // every missing catalog's hit): the NetEase twin's channel
        // fails, so the Kuwo twin's channel must still be tried.
        // The old first-hit code returned only one catalog's ids
        // and would have thrown after gdstudio failed. The NetEase
        // catalog answers first here, so the old code
        // deterministically returned only the NetEase id.
        let track = PlaylistTrack(
            videoId: "t1", title: "晴天", artist: "周杰伦",
            durationSeconds: 269, source: .qq, catalogIDs: [.qq: "qq-1"])
        let neTwin = PlaylistTrack(
            videoId: "t1", title: "晴天", artist: "周杰伦",
            durationSeconds: 269, source: .netease, catalogIDs: [.netease: "ne-2"])
        let kwTwin = PlaylistTrack(
            videoId: "t1", title: "晴天", artist: "周杰伦",
            durationSeconds: 269, source: .kuwo, catalogIDs: [.kuwo: "kw-3"])
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .failure(.noResource)),
                FakeProvider(id: "gdstudio", platforms: [.netease], result: .failure(.noResource)),
                FakeProvider(id: "nianxin", platforms: [.kuwo], result: .success(Self.stream("https://example.com/kw.mp3", provider: "nianxin"))),
            ],
            order: [
                MusicRoutes.Route(.qq, "vkeys"),
                MusicRoutes.Route(.netease, "gdstudio"),
                MusicRoutes.Route(.kuwo, "nianxin"),
            ],
            catalogs: [
                FakeCatalog(platform: .netease, tracks: [neTwin]),
                FakeCatalog(platform: .kuwo, tracks: [kwTwin], delayNanoseconds: 200_000_000),
            ]
        )
        let stream = try await resolver.select(
            trackIDs: track.allSongIDs, track: track, quality: .high, key: "").stream
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/kw.mp3")
    }

    func testVerifierVetoFailsTheRoute() async {
        // The channel answers a URL, the prober vetoes it: the
        // route fails with .noResource (the caller sees a missing
        // song, the health record sees a probe veto).
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .success(Self.stream("https://example.com/garbage", provider: "vkeys"))),
            ],
            order: [MusicRoutes.Route(.qq, "vkeys")],
            verifier: { _, _ in .noResource }
        )
        do {
            _ = try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "")
            XCTFail("a vetoed stream must throw")
        } catch let error as SourceError {
            XCTAssertEqual(error, .noResource)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    func testVerifierRateLimitedVeto() async throws {
        // A 429 veto is `.rateLimited`, not `.noResource` — the
        // channel is limiting, and the health record counts it.
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .success(Self.stream("https://example.com/ok.mp3", provider: "vkeys"))),
            ],
            order: [MusicRoutes.Route(.qq, "vkeys")],
            verifier: { _, _ in .rateLimited(until: nil) }
        )
        do {
            _ = try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "")
            XCTFail("a rate-limited stream must throw")
        } catch let error as SourceError {
            XCTAssertEqual(error, .rateLimited(until: nil))
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    func testVerifierPassLetsTheStreamThrough() async throws {
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .success(Self.stream("https://example.com/ok.mp3", provider: "vkeys"))),
            ],
            order: [MusicRoutes.Route(.qq, "vkeys")],
            verifier: { _, _ in nil }
        )
        let stream = try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "").stream
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/ok.mp3")
    }
}
