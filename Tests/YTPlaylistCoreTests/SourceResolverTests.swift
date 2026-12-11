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

    func testBestOfFoundEarlierRouteWinsDespiteAnsweringLater() async throws {
        // (1.0.103) The 1.0.85 order-grace is gone: Yingxia has
        // no first-success, so the fast-bad-URL root cause is
        // rejected by the probe instead of held by a grace.
        // Best-of-found decides — complete first, then the
        // wanted kind, then format, then arrival: GD is earlier
        // in the order but answers slowly (0.3 s) with a complete
        // probe, Xinghai answers fast (0.05 s) with an unsettled
        // one, so GD's stream wins even though Xinghai answered
        // first. The elapsed lower bound proves the wave waited:
        // arrival-wins would have returned Xinghai at ~0.05 s.
        let resolver = SourceResolver(
            providers: [
                DelayedProvider(id: "gdstudio", platforms: [.netease], delayNanoseconds: 300_000_000, result: .success(Self.stream("https://example.com/gd.mp3", provider: "gdstudio"))),
                DelayedProvider(id: "xinghai", platforms: [.netease], delayNanoseconds: 50_000_000, result: .success(Self.stream("https://example.com/xh.mp3", provider: "xinghai"))),
            ],
            order: [
                MusicRoutes.Route(.netease, "gdstudio"),
                MusicRoutes.Route(.netease, "xinghai"),
            ],
            prober: { stream, _ in
                if stream.url.absoluteString.contains("gd.mp3") {
                    return MusicProbeResult(
                        format: MusicAudioFormat(codec: .mp3, bitrate: 320),
                        duration: 269, completeness: .complete, evidence: [.header])
                }
                return MusicProbeResult(
                    format: MusicAudioFormat(codec: .mp3, bitrate: 320),
                    duration: nil, completeness: .unknown, evidence: [.header])
            }
        )
        let start = Date()
        let stream = try await resolver.select(
            trackIDs: [.netease: "123"],
            quality: .high, key: ""
        ).stream
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/gd.mp3")
        XCTAssertEqual(stream.upstream, "gdstudio")
        XCTAssertGreaterThanOrEqual(elapsed, 0.25)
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

    func testNoRouteAttemptedThrowsNoResource() async {
        // (1.0.103) Yingxia-exact (`MusicResolution.swift:374-379`):
        // `.noChannels` only when no provider exists at all; when
        // providers exist but none has an ID for the song, it is
        // `.noResource` — the player skips the ID-less track
        // instead of stopping the queue.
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
            XCTFail("expected noResource")
        } catch {
            XCTAssertEqual(error as? SourceError, .noResource)
        }
    }

    func testNoProvidersThrowsNoChannels() async {
        let resolver = SourceResolver(providers: [], order: Self.order())
        do {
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

    func testRateLimitedChannelFallsThroughToNextChannel() async throws {
        // (1.0.127) Jack: switching songs showed "请求太频繁，正在
        // 试下一个通道。" but no source switch was visible. The
        // selection itself does move on — a rate-limited first
        // channel falls through to the next one in the same
        // selection; the lie was the player's error line during
        // the budget wait after every channel had been tried.
        // Pin the fall-through so it cannot regress.
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "gdstudio", platforms: [.netease], result: .failure(.rateLimited(until: nil))),
                FakeProvider(id: "xinghai", platforms: [.netease], result: .success(Self.stream("https://example.com/xh.mp3", provider: "xinghai"))),
            ],
            order: [
                MusicRoutes.Route(.netease, "gdstudio"),
                MusicRoutes.Route(.netease, "xinghai"),
            ]
        )
        let resolved = try await resolver.select(
            trackIDs: [.netease: "123"], quality: .high, key: ""
        )
        XCTAssertEqual(resolved.stream.upstream, "xinghai")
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

    func testLXWaveChargesSharedBudgetOnce() async throws {
        // (1.0.129) Jack: switching songs fast showed the
        // rate-limit message and playback stopped. The LX wave
        // races every source, and each attempt used to draw from
        // the shared "lx" budget — sixteen sources spent the
        // 60-per-5-minutes budget in about four switches.
        // Yingxia asks its sources in turn, so one song costs
        // one or two lookups; the wave now charges once.
        // Eight sources, budget 10: five selections all play
        // (5 charged). Per-source charging would spend 40 and
        // refuse the second selection outright.
        let ids = (0..<8).map { "lx:s\($0)" }
        let resolver = SourceResolver(
            providers: ids.map {
                FakeProvider(id: $0, platforms: [.qq], result: .success(Self.stream("https://example.com/\($0).mp3", provider: $0)))
            },
            order: ids.map { MusicRoutes.Route(.qq, $0) },
            budgets: ["lx": 10],
            routes: MusicRoutes(order: ids.map { MusicRoutes.Route(.qq, $0) }, primaries: 0)
        )
        for _ in 0..<5 {
            let resolved = try await resolver.select(trackIDs: [.qq: "001"], quality: .high, key: "")
            XCTAssertTrue(resolved.stream.upstream?.hasPrefix("lx:") == true)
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
        // (1.0.103) Slow failure (0.5 s) vs fast success (0.05 s):
        // both are in the one wave of two primaries, so the wave
        // drains at 0.5 s and the fast success is returned then —
        // the wave does not wait out the 15 s deadline for it.
        // The elapsed lower bound proves the wave waited for the
        // slow route: arrival-wins would have returned at ~0.05 s.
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
        // (1.0.103) Primaries run two at a time, so the tail route
        // — past the old first-2 window — still wins fast: waves
        // (r1, r2) then (r3, tail), 0.4 s each, under 1 s total.
        // A serial fallback chain would have needed ~1.6 s here.
        var providers: [any MusicStreamProvider] = []
        var order: [MusicRoutes.Route] = []
        for i in 1...3 {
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

    /// A canned prober for the wave tests: every stream reads as
    /// the given format, complete — so a wanted-complete stream
    /// ends its wave at once (1.0.103).
    private static func completeProber(codec: MusicCodec = .mp3, bitrate: Int? = 320) -> MusicStreamProbe {
        { _, _ in
            MusicProbeResult(
                format: MusicAudioFormat(codec: codec, bitrate: bitrate),
                duration: 269, completeness: .complete, evidence: [.header])
        }
    }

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
        // (1.0.70/1.0.103) A fast channel wins at 0.05 s, but a
        // hanging route (a fetch that never answers — the shape
        // of a cold LX load or a stuck channel) is in the same
        // wave. Without a probe the wave would drain until the
        // hanging route's per-route timeout; with a complete
        // probe the fast win is the wanted kind and ends the wave
        // at once, so the losers end at once and the selection
        // returns in well under 1 s.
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
            ],
            prober: Self.completeProber()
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
        // (1.0.73/1.0.103) The 1.0.70 shape, still broken: a fast
        // channel wins at 0.05 s, but a cold LX load — an
        // unstructured task + await task.value, the shape of
        // JSCSourceRuntime.load — is in the same wave. With the
        // 1.0.73 forwarding in load and a complete probe on the
        // fast win, the loser ends at once and select returns in
        // well under 1 s. The cold provider below mirrors the
        // fixed shape; written in the old shape (plain await
        // task.value) this test takes ~5 s and fails the 2 s
        // watchdog — verified by running it that way first.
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
            ],
            prober: Self.completeProber()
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

    // MARK: - 1.0.103: best-of-found (the 1.0.85 grace is gone)

    func testOrderGatedWinnerEarlyFailureUsesLateSuccess() async throws {
        // (1.0.103) The early route fails fast (0.05 s) and the
        // late route succeeds (0.3 s): the wave drains at 0.3 s
        // and the late success is used — a later success is never
        // starved by an earlier failure.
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
        // (1.0.103) The earliest route wins first (0.05 s) with a
        // complete probe while a later route is still hanging:
        // the wanted-complete stream ends the wave at once — the
        // selection does not wait for the hanging route. Without
        // a probe the wave would drain until the late route's
        // per-route timeout.
        let resolver = SourceResolver(
            providers: [
                DelayedProvider(id: "early", platforms: [.qq], delayNanoseconds: 50_000_000, result: .success(Self.stream("https://example.com/early.mp3", provider: "early"))),
                DelayedProvider(id: "late", platforms: [.qq], delayNanoseconds: 2_000_000_000, result: .failure(.noResource)),
            ],
            order: [
                MusicRoutes.Route(.qq, "early"),
                MusicRoutes.Route(.qq, "late"),
            ],
            prober: Self.completeProber()
        )
        let start = Date()
        let stream = try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "").stream
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/early.mp3")
        XCTAssertEqual(stream.upstream, "early")
        XCTAssertLessThan(elapsed, 1.0)
    }

    func testOrderGatedWinnerHeldSuccessReturnsAtGraceExpiry() async throws {
        // (1.0.103) The early route hangs (30 s) and the late
        // route succeeds fast (0.05 s) with a complete probe: the
        // wanted-complete stream ends the wave at once — there is
        // no 1 s grace to wait out any more, and the hanging
        // route's sleep is cancelled when the wave returns (the
        // suite does not wait out its 30 s).
        let resolver = SourceResolver(
            providers: [
                DelayedProvider(id: "hang", platforms: [.qq], delayNanoseconds: 30_000_000_000, result: .failure(.noResource)),
                DelayedProvider(id: "late", platforms: [.qq], delayNanoseconds: 50_000_000, result: .success(Self.stream("https://example.com/late.mp3", provider: "late"))),
            ],
            order: [
                MusicRoutes.Route(.qq, "hang"),
                MusicRoutes.Route(.qq, "late"),
            ],
            prober: Self.completeProber()
        )
        let start = Date()
        let result = await Self.race(
            { try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "") },
            timeout: 3
        )
        guard let result else {
            XCTFail("select did not return within 3 s after the fast win")
            return
        }
        let stream = try result.get().stream
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/late.mp3")
        XCTAssertEqual(stream.upstream, "late")
        XCTAssertLessThan(elapsed, 1.0)
    }

    func testCompanionFindsOtherPlatformID() async throws {
        // QQ fails for this song; the NetEase catalog has the same
        // recording, so the NetEase channel resolves it. The twin
        // is a NetEase catalog entry: it carries only the NetEase
        // id (its own source), as a catalog result does.
        let track = PlaylistTrack(
            videoId: "t1", title: "晴天", artist: "周杰伦",
            durationSeconds: 269, source: .qq, catalogIDs: [.qq: "qq-1"])
        let companion = PlaylistTrack(
            videoId: "t1", title: "晴天", artist: "周杰伦",
            durationSeconds: 269, source: .netease,
            catalogIDs: [.netease: "ne-2"])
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

    // MARK: - 1.0.103: probe, cooling, cache, budget, LX group, companion

    /// A provider that counts how often it was asked (the
    /// cooling and cache tests pin "never asked", not just the
    /// winning stream).
    final class CountingProvider: MusicStreamProvider, @unchecked Sendable {
        let id: String
        let platforms: Set<MusicPlatform>
        let result: Result<ResolvedSourceStream, SourceError>
        private let lock = NSLock()
        private var _calls = 0
        var calls: Int { lock.withLock { _calls } }
        init(id: String, platforms: Set<MusicPlatform>, result: Result<ResolvedSourceStream, SourceError>) {
            self.id = id
            self.platforms = platforms
            self.result = result
        }
        func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality, key: String) async throws -> ResolvedSourceStream {
            lock.withLock { _calls += 1 }
            return try result.get()
        }
    }

    /// A catalog that records the query it was asked (the
    /// companion test pins title + FIRST artist only).
    final class QueryCapturingCatalog: MusicCatalogSource, @unchecked Sendable {
        let platform: MusicPlatform
        let tracks: [PlaylistTrack]
        private let lock = NSLock()
        private var _seenQuery: String?
        var seenQuery: String? { lock.withLock { _seenQuery } }
        init(platform: MusicPlatform, tracks: [PlaylistTrack]) {
            self.platform = platform
            self.tracks = tracks
        }
        func search(_ query: String, page: Int) async throws -> [PlaylistTrack] {
            lock.withLock { _seenQuery = query }
            return tracks
        }
    }

    func testPerRouteTimeout() async {
        // (1.0.103, G1) Each route gets its own timeout,
        // `min(8, remaining)`: with a 3 s budget the hanging
        // route fails at ~3 s with `.timeout` — not after the
        // 30 s its own sleep would need, and not as a generic
        // network error.
        let resolver = SourceResolver(
            providers: [
                DelayedProvider(id: "hang", platforms: [.qq], delayNanoseconds: 30_000_000_000, result: .failure(.noResource)),
            ],
            order: [MusicRoutes.Route(.qq, "hang")],
            selectionTimeout: 3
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
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertGreaterThanOrEqual(elapsed, 2.5)
        XCTAssertLessThan(elapsed, 6.0)
    }

    func testProbePreviewRejected() async {
        // (1.0.103, G2) A stream the probe reads as a 30 s
        // preview of a 269 s song fails the route with
        // `.preview` — it never plays as the song.
        let track = PlaylistTrack(
            videoId: "t1", title: "晴天", artist: "周杰伦",
            durationSeconds: 269, source: .qq, catalogIDs: [.qq: "qq-1"])
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .success(Self.stream("https://example.com/preview.mp3", provider: "vkeys"))),
            ],
            order: [MusicRoutes.Route(.qq, "vkeys")],
            prober: { _, _ in
                MusicProbeResult(
                    format: MusicAudioFormat(codec: .mp3, bitrate: 128),
                    duration: 30, completeness: .preview, evidence: [.header])
            }
        )
        do {
            _ = try await resolver.select(trackIDs: track.allSongIDs, track: track, quality: .high, key: "")
            XCTFail("a preview stream must throw")
        } catch let error as SourceError {
            XCTAssertEqual(error, .preview(30))
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    func testProbeDifferentRecordingRejected() async {
        // (1.0.103, G2/G20) A stream the probe reads as 400 s
        // for a 269 s song is a different recording, not the
        // song — it fails the route with `.differentRecording`.
        let track = PlaylistTrack(
            videoId: "t1", title: "晴天", artist: "周杰伦",
            durationSeconds: 269, source: .qq, catalogIDs: [.qq: "qq-1"])
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .success(Self.stream("https://example.com/long.mp3", provider: "vkeys"))),
            ],
            order: [MusicRoutes.Route(.qq, "vkeys")],
            prober: { _, _ in
                MusicProbeResult(
                    format: MusicAudioFormat(codec: .mp3, bitrate: 320),
                    duration: 400, completeness: .complete, evidence: [.header])
            }
        )
        do {
            _ = try await resolver.select(trackIDs: track.allSongIDs, track: track, quality: .high, key: "")
            XCTFail("a different recording must throw")
        } catch let error as SourceError {
            XCTAssertEqual(error, .differentRecording(400))
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    func testLosslessOnlyRejectsLossyProbe() async {
        // (1.0.103, G21) Under lossless-only, a stream the probe
        // reads as MP3 is not lossless — the lossless gate reads
        // the probe, not the provider's claim — so the selection
        // throws `.notLossless`.
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .success(Self.stream("https://example.com/lossy.mp3", provider: "vkeys"))),
            ],
            order: [MusicRoutes.Route(.qq, "vkeys")],
            prober: Self.completeProber()
        )
        do {
            _ = try await resolver.select(
                trackIDs: [.qq: "1"], preference: .losslessOnly, key: "")
            XCTFail("a lossy stream must not satisfy lossless-only")
        } catch let error as SourceError {
            XCTAssertEqual(error, .notLossless)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    func testLosslessOnlyAcceptsFlacProbe() async throws {
        // (1.0.103, G21) The same gate the other way: a stream
        // the probe reads as FLAC plays, and the resolved source
        // carries the probe.
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .success(Self.stream("https://example.com/song.flac", provider: "vkeys"))),
            ],
            order: [MusicRoutes.Route(.qq, "vkeys")],
            prober: Self.completeProber(codec: .flac, bitrate: nil)
        )
        let resolved = try await resolver.select(
            trackIDs: [.qq: "1"], preference: .losslessOnly, key: "")
        XCTAssertEqual(resolved.stream.url.absoluteString, "https://example.com/song.flac")
        XCTAssertEqual(resolved.probe?.format.codec, .flac)
        XCTAssertEqual(resolved.probe?.completeness, .complete)
    }

    func testHighPrefersLossyOverLossless() async throws {
        // (1.0.103, G2) For a lossy preference, a lossy stream
        // beats a lossless one even when the lossless channel
        // answers first: the FLAC stream (0.05 s) is not the
        // wanted kind, so it does not end the wave; the MP3
        // stream (0.3 s) is, and wins.
        let resolver = SourceResolver(
            providers: [
                DelayedProvider(id: "flac", platforms: [.qq], delayNanoseconds: 50_000_000, result: .success(Self.stream("https://example.com/song.flac", provider: "flac"))),
                DelayedProvider(id: "mp3", platforms: [.qq], delayNanoseconds: 300_000_000, result: .success(Self.stream("https://example.com/song.mp3", provider: "mp3"))),
            ],
            order: [
                MusicRoutes.Route(.qq, "flac"),
                MusicRoutes.Route(.qq, "mp3"),
            ],
            prober: { stream, _ in
                if stream.url.absoluteString.contains(".flac") {
                    return MusicProbeResult(
                        format: MusicAudioFormat(codec: .flac, sampleRate: 44100, bitDepth: 16),
                        duration: 269, completeness: .complete, evidence: [.header])
                }
                return MusicProbeResult(
                    format: MusicAudioFormat(codec: .mp3, bitrate: 320),
                    duration: 269, completeness: .complete, evidence: [.header])
            }
        )
        let start = Date()
        let stream = try await resolver.select(
            trackIDs: [.qq: "1"], preference: .high, key: "").stream
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/song.mp3")
        XCTAssertEqual(stream.upstream, "mp3")
        XCTAssertGreaterThanOrEqual(elapsed, 0.25)
        XCTAssertLessThan(elapsed, 1.0)
    }

    func testCoolingRouteNotAskedWhenReadyOneAnswers() async throws {
        // (1.0.103, G4/G9) Health is read, not just written: a
        // cooling route goes last, and once a ready route has
        // answered it is not asked at all. GD cooled down (two
        // consecutive counting failures); Xinghai is ready and
        // answers — GD's call count stays zero.
        let store = SourceHealthStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let key = "gdstudio|\(MusicPlatform.netease.rawValue)|resolve"
        try await store.recordFailure(key, error: .timeout)
        try await store.recordFailure(key, error: .timeout)
        let isFailing = await store.failing(key)
        XCTAssertTrue(isFailing)
        let cooling = CountingProvider(
            id: "gdstudio", platforms: [.netease],
            result: .success(Self.stream("https://example.com/gd.mp3", provider: "gdstudio")))
        let resolver = SourceResolver(
            providers: [
                cooling,
                FakeProvider(id: "xinghai", platforms: [.netease], result: .success(Self.stream("https://example.com/xh.mp3", provider: "xinghai"))),
            ],
            order: [
                MusicRoutes.Route(.netease, "gdstudio"),
                MusicRoutes.Route(.netease, "xinghai"),
            ],
            health: store
        )
        let stream = try await resolver.select(trackIDs: [.netease: "123"], quality: .high, key: "").stream
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/xh.mp3")
        XCTAssertEqual(cooling.calls, 0, "the cooling route was asked even though a ready route answered")
    }

    func testCacheKeyPerQuality() async throws {
        // (1.0.103, G3) Each quality gets its own cached address:
        // a second select at the same quality reuses the cache
        // (the provider is not asked again); a select at another
        // quality asks again.
        let provider = CountingProvider(
            id: "vkeys", platforms: [.qq],
            result: .success(Self.stream("https://example.com/qq.mp3", provider: "vkeys")))
        let resolver = SourceResolver(
            providers: [provider],
            order: [MusicRoutes.Route(.qq, "vkeys")],
            prober: Self.completeProber()
        )
        let cache = MusicStreamCache()
        let first = try await resolver.select(trackIDs: [.qq: "1"], preference: .high, key: "", cache: cache)
        XCTAssertEqual(first.stream.url.absoluteString, "https://example.com/qq.mp3")
        XCTAssertEqual(provider.calls, 1)
        let second = try await resolver.select(trackIDs: [.qq: "1"], preference: .high, key: "", cache: cache)
        XCTAssertEqual(second.stream.url.absoluteString, "https://example.com/qq.mp3")
        XCTAssertEqual(provider.calls, 1, "the same-quality re-select asked the provider again")
        _ = try await resolver.select(trackIDs: [.qq: "1"], preference: .standard, key: "", cache: cache)
        XCTAssertEqual(provider.calls, 2, "another quality must not reuse the high-quality address")
    }

    func testBudgetWait() {
        // (1.0.103, G9) Yingxia `MusicQueue.budgetWait`: a
        // channel that gave no time is asked again after half a
        // minute; a channel that gave a time is asked a second
        // after it; two waits used up, or a wait over 90 s, means
        // no waiting.
        let now = Date()
        XCTAssertEqual(SourceResolver.budgetWait(after: nil, retries: 0, now: now) ?? -1, 31, accuracy: 0.001)
        XCTAssertEqual(SourceResolver.budgetWait(after: now.addingTimeInterval(10), retries: 0, now: now) ?? -1, 11, accuracy: 0.001)
        XCTAssertEqual(SourceResolver.budgetWait(after: now.addingTimeInterval(1), retries: 1, now: now) ?? -1, 2, accuracy: 0.001)
        XCTAssertNil(SourceResolver.budgetWait(after: nil, retries: 2, now: now))
        XCTAssertNil(SourceResolver.budgetWait(after: now.addingTimeInterval(120), retries: 0, now: now))
    }

    func testSoonestLimitAndSummary() {
        // (1.0.103, G9) The rate limit that ends first wins; the
        // summary ranks network above rate-limited above the
        // rest, in Yingxia's order.
        let soon = Date().addingTimeInterval(30)
        let later = Date().addingTimeInterval(120)
        XCTAssertEqual(
            SourceResolver.soonestLimit([.rateLimited(until: later), .rateLimited(until: soon)]),
            .rateLimited(until: soon))
        XCTAssertNil(SourceResolver.soonestLimit([.noResource]))
        XCTAssertEqual(
            SourceResolver.summary([.noResource, .rateLimited(until: nil)], budgetSpent: false),
            .rateLimited(until: nil))
        XCTAssertEqual(
            SourceResolver.summary([.timeout, .network("down")], budgetSpent: false),
            .network("down"))
        XCTAssertEqual(
            SourceResolver.summary([.preview(30), .timeout], budgetSpent: false),
            .preview(30))
    }

    func testLXGroupWave() async throws {
        // (1.0.103, G4/G8 — ADAPTATION) LX routes race together
        // even when they are not primaries (Jack 2026-12-09
        // 08:41 HST, "parallel, fastest wins"): the subscription
        // channel fails fast, then the whole consecutive LX run
        // is one wave — the LX source that hangs 30 s does not
        // serialize behind the one that answers in 0.05 s, so
        // the selection returns in well under 1 s.
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .failure(.noResource)),
                DelayedProvider(id: "lx:slow", platforms: [.qq], delayNanoseconds: 30_000_000_000, result: .failure(.noResource)),
                DelayedProvider(id: "lx:fast", platforms: [.qq], delayNanoseconds: 50_000_000, result: .success(Self.stream("https://example.com/lx.mp3", provider: "lx:fast"))),
            ],
            order: [
                MusicRoutes.Route(.qq, "vkeys"),
                MusicRoutes.Route(.qq, "lx:slow"),
                MusicRoutes.Route(.qq, "lx:fast"),
            ],
            routes: MusicRoutes(order: [
                MusicRoutes.Route(.qq, "vkeys"),
                MusicRoutes.Route(.qq, "lx:slow"),
                MusicRoutes.Route(.qq, "lx:fast"),
            ], primaries: 1),
            prober: Self.completeProber()
        )
        let start = Date()
        let result = await Self.race(
            { try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "") },
            timeout: 3
        )
        guard let result else {
            XCTFail("select did not return within 3 s — the LX run serialized behind the hanging source")
            return
        }
        let stream = try result.get().stream
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/lx.mp3")
        XCTAssertEqual(stream.upstream, "lx:fast")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }

    func testCompanionFirstArtistQuery() async throws {
        // (1.0.103, G19) The companion lookup asks title + FIRST
        // artist only: the full artist string ("周杰伦, 林俊杰")
        // searches nothing on any catalog. The NetEase twin is
        // found and its channel plays the song.
        let track = PlaylistTrack(
            videoId: "t1", title: "晴天", artist: "周杰伦, 林俊杰",
            durationSeconds: 269, source: .qq, catalogIDs: [.qq: "qq-1"])
        let neTwin = PlaylistTrack(
            videoId: "t1", title: "晴天", artist: "周杰伦",
            durationSeconds: 269, source: .netease, catalogIDs: [.netease: "ne-2"])
        let catalog = QueryCapturingCatalog(platform: .netease, tracks: [neTwin])
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .failure(.noResource)),
                FakeProvider(id: "gdstudio", platforms: [.netease], result: .success(Self.stream("https://example.com/gd.mp3", provider: "gdstudio"))),
            ],
            order: [
                MusicRoutes.Route(.qq, "vkeys"),
                MusicRoutes.Route(.netease, "gdstudio"),
            ],
            catalogs: [catalog]
        )
        let stream = try await resolver.select(
            trackIDs: track.allSongIDs, track: track, quality: .high, key: "").stream
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/gd.mp3")
        XCTAssertEqual(catalog.seenQuery, "晴天 周杰伦")
    }

    // MARK: - Recovery + prepared-next (1.0.104, wave 2)

    func testCandidateConversionsRoundTripAndDirectHasNoRoute() {
        let route = MusicCandidate(route: MusicRoutes.Route(.qq, "vkeys"), songID: "1")
        XCTAssertEqual(route.downloadCandidate,
                       DownloadCandidate(platform: .qq, songID: "1", provider: "vkeys"))
        XCTAssertEqual(route.downloadCandidate.musicCandidate, route)
        // A direct download records no platform: no route to ask again.
        XCTAssertNil(DownloadCandidate(platform: nil, songID: "v", provider: "youtube").musicCandidate)
    }

    func testRecoveryRefreshThenSwitchThenGiveUp() {
        var recovery = MusicRecovery()
        let a = MusicCandidate(route: MusicRoutes.Route(.qq, "vkeys"), songID: "1")
        let b = MusicCandidate(route: MusicRoutes.Route(.netease, "gdstudio"), songID: "1")
        // First failure refreshes the same channel.
        XCTAssertEqual(recovery.next(failed: a, untried: [b]), .refresh(a))
        XCTAssertEqual(recovery.resolvesLeft, 1)
        // The refresh failed too: switch to the untried channel.
        XCTAssertEqual(recovery.next(failed: a, untried: [b]), .switchTo(b))
        XCTAssertEqual(recovery.resolvesLeft, 0)
        // Nothing left: give up.
        XCTAssertEqual(recovery.next(failed: b, untried: []), .giveUp)
    }

    func testRecoveryGivesUpWithNoUntried() {
        var recovery = MusicRecovery()
        let a = MusicCandidate(route: MusicRoutes.Route(.qq, "vkeys"), songID: "1")
        XCTAssertEqual(recovery.next(failed: a, untried: []), .refresh(a))
        XCTAssertEqual(recovery.next(failed: a, untried: []), .giveUp)
    }

    func testPreparedSelectionDueAndUsable() {
        XCTAssertTrue(MusicPreparedSelection.isDue(position: 240, duration: 260))
        XCTAssertFalse(MusicPreparedSelection.isDue(position: 100, duration: 260))
        XCTAssertFalse(MusicPreparedSelection.isDue(position: 240, duration: nil))
        let source = ResolvedSource(
            stream: Self.stream("https://example.com/a.mp3", provider: "vkeys"),
            candidate: DownloadCandidate(platform: .qq, songID: "1", provider: "vkeys"))
        let prepared = MusicPreparedSelection(trackID: "1", source: source, media: nil, cache: nil)
        XCTAssertTrue(prepared.usable(for: "1"))
        XCTAssertFalse(prepared.usable(for: "2"))
        // An expiring stream stops being usable 30 s before its end.
        let expiring = ResolvedSourceStream(
            url: URL(string: "https://example.com/a.mp3")!, upstream: "vkeys",
            expiresAt: Date().addingTimeInterval(20))
        let expiringSource = ResolvedSource(
            stream: expiring, candidate: DownloadCandidate(platform: .qq, songID: "1", provider: "vkeys"))
        XCTAssertFalse(MusicPreparedSelection(trackID: "1", source: expiringSource, media: nil, cache: nil).usable(for: "1"))
        // Older than the 120 s lifetime: unusable.
        let stale = MusicPreparedSelection(trackID: "1", source: source, media: nil, cache: nil,
                                           preparedAt: Date().addingTimeInterval(-121))
        XCTAssertFalse(stale.usable(for: "1"))
    }

    func testRefreshResolvesOneCandidate() async throws {
        let candidate = MusicCandidate(route: MusicRoutes.Route(.qq, "vkeys"), songID: "1")
        let lossless = SourceResolver(
            providers: [FakeProvider(id: "vkeys", platforms: [.qq],
                                     result: .success(Self.stream("https://example.com/a.flac", provider: "vkeys")))],
            order: [MusicRoutes.Route(.qq, "vkeys")],
            prober: { _, _ in MusicProbeResult(
                format: MusicAudioFormat(codec: .flac, sampleRate: 44100, bitDepth: 16),
                duration: 200, completeness: .complete, evidence: [.header]) }
        )
        let refreshed = try await lossless.refresh(
            candidate: candidate, track: nil, preference: .losslessPreferred, key: "")
        XCTAssertEqual(refreshed.stream.url.absoluteString, "https://example.com/a.flac")
        XCTAssertEqual(refreshed.probe?.format.codec, .flac)
        XCTAssertEqual(refreshed.probe?.duration, 200)
        XCTAssertTrue(refreshed.untried.isEmpty)
        XCTAssertFalse(refreshed.degraded, "a lossless probe under a lossless preference is not degraded")
        // The attempt is recorded for the Channels sheet.
        let attempts = await lossless.lastResolveAttempts()
        XCTAssertEqual(attempts.count, 1)
        XCTAssertEqual(attempts.first?.provider, "vkeys")
        // The same stream under a lossy probe is degraded — unless
        // the preference did not ask for lossless.
        let lossy = SourceResolver(
            providers: [FakeProvider(id: "vkeys", platforms: [.qq],
                                     result: .success(Self.stream("https://example.com/a.mp3", provider: "vkeys")))],
            order: [MusicRoutes.Route(.qq, "vkeys")],
            prober: { _, _ in MusicProbeResult(
                format: MusicAudioFormat(codec: .mp3, bitrate: 320),
                duration: 200, completeness: .complete, evidence: [.header]) }
        )
        let lossyRefreshed = try await lossy.refresh(
            candidate: candidate, track: nil, preference: .losslessPreferred, key: "")
        XCTAssertTrue(lossyRefreshed.degraded)
        let lossyLoose = try await lossy.refresh(
            candidate: candidate, track: nil, preference: .high, key: "")
        XCTAssertFalse(lossyLoose.degraded, "a lossy preference never marks degraded")
    }
}
