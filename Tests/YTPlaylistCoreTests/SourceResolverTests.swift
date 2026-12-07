import Foundation
import XCTest
@testable import YTPlaylistCore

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

    func testChainOrderFirstSuccessWins() async throws {
        let resolver = SourceResolver(
            providers: [
                FakeProvider(id: "vkeys", platforms: [.qq], result: .failure(.noResource)),
                FakeProvider(id: "gdstudio", platforms: [.netease], result: .success(Self.stream("https://example.com/gd.mp3", provider: "gdstudio"))),
                FakeProvider(id: "xinghai", platforms: [.netease], result: .success(Self.stream("https://example.com/xh.mp3", provider: "xinghai"))),
            ],
            order: Self.order()
        )
        let stream = try await resolver.select(
            trackIDs: [.qq: "001", .netease: "123"],
            quality: .high, key: ""
        )
        XCTAssertEqual(stream.url.absoluteString, "https://example.com/gd.mp3")
        XCTAssertEqual(stream.upstream, "gdstudio")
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
}
