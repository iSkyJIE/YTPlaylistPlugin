import Foundation
import XCTest
@testable import AlohaCore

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

    func testParallelWaveFirstSuccessWins() async throws {
        // The first wave runs in parallel: the first answer wins,
        // not the first route in order. GD is earlier in the order
        // but answers slowly; Xinghai answers fast and wins.
        // (The old serial test asserted order-wins; the parallel
        // wave deliberately replaces that with arrival-wins.)
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .failure(.noResource)),
                DelayedProvider(id: "gdstudio", platforms: [.netease], delayNanoseconds: 300_000_000, result: .success(Self.stream("https://example.com/gd.mp3", provider: "gdstudio"))),
                DelayedProvider(id: "xinghai", platforms: [.netease], delayNanoseconds: 50_000_000, result: .success(Self.stream("https://example.com/xh.mp3", provider: "xinghai"))),
            ],
            order: Self.order()
        )
        let stream = try await resolver.select(
            trackIDs: [.qq: "001", .netease: "123"],
            quality: .high, key: ""
        )
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/xh.mp3")
        XCTAssertEqual(stream.upstream, "xinghai")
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
        )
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
            trackIDs: track.allSongIDs, track: track, quality: .high, key: "")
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
        let first = try await resolver.select(trackIDs: [.netease: "123"], quality: .high, key: "")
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

    func testParallelFirstWaveFirstSuccessWinsFast() async throws {
        // Slow failure (2 s) vs fast success (0.05 s): the wave
        // returns the fast answer, it does not wait for the slow one.
        let resolver = SourceResolver(
            providers: [
                DelayedProvider(id: "slow", platforms: [.qq], delayNanoseconds: 2_000_000_000, result: .failure(.noResource)),
                DelayedProvider(id: "fast", platforms: [.qq], delayNanoseconds: 50_000_000, result: .success(Self.stream("https://example.com/fast.mp3", provider: "fast"))),
            ],
            order: [
                MusicRoutes.Route(.qq, "slow"),
                MusicRoutes.Route(.qq, "fast"),
            ]
        )
        let start = Date()
        let stream = try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "")
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/fast.mp3")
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
        let stream = try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "")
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
            trackIDs: track.allSongIDs, track: track, quality: .high, key: "")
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
            trackIDs: track.allSongIDs, track: track, quality: .high, key: "")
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
            trackIDs: track.allSongIDs, track: track, quality: .high, key: "")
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
        let stream = try await resolver.select(trackIDs: [.qq: "1"], quality: .high, key: "")
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/ok.mp3")
    }
}
