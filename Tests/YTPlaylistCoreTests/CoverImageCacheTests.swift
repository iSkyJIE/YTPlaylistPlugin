import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import AlohaCore

// The cover image cache (1.0.87): memory + disk + one shared
// download per URL, after Yingxia `PosterLoader`
// (`App/GlassKit.swift:2668`). Fake fetchers never touch the
// network; the tests pin the new contract (the old code had no
// cache at all, so they do not compile against old code — there
// is no old behaviour to fail against), and the test file header
// says so. (`await` is never written inside an XCTAssert
// autoclosure: every awaited value is bound to a local first.)
final class CoverImageCacheTests: XCTestCase {

    /// An actor, not a locked class: the fetch runs in async
    /// contexts, where `NSLock` is unavailable, and a closure
    /// literal over the actor is `@Sendable` where a bare method
    /// reference (`fetcher.fetch`) is not.
    private actor CountingFetcher {
        private(set) var calls = 0
        private var result: Result<Data, Error>
        private var delay: Duration = .zero

        init(result: Result<Data, Error>) { self.result = result }

        func setResult(_ result: Result<Data, Error>) { self.result = result }
        func setDelay(_ delay: Duration) { self.delay = delay }

        func fetch(_ url: URL) async throws -> Data {
            calls += 1
            if delay > .zero { try await Task.sleep(for: delay) }
            return try result.get()
        }
    }

    private struct FetchFailed: Error {}

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func remove(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    private func cover(_ byte: UInt8, count: Int) -> Data { Data(repeating: byte, count: count) }

    /// A second fetch of the same cover does not hit the network.
    func testMemoryHitAvoidsSecondFetch() async {
        let dir = tempDir()
        defer { remove(dir) }
        let fetcher = CountingFetcher(result: .success(cover(1, count: 60)))
        let cache = CoverImageCache(directory: dir, fetcher: { url in try await fetcher.fetch(url) })
        let url = URL(string: "https://example.com/a.jpg")!
        let first = await cache.data(for: url)
        let second = await cache.data(for: url)
        XCTAssertEqual(first, cover(1, count: 60))
        XCTAssertEqual(second, cover(1, count: 60))
        let fetcherCalls = await fetcher.calls
        XCTAssertEqual(fetcherCalls, 1)
    }

    /// (1.0.115) `peek` reads the memory layer synchronously —
    /// nil before the cover is fetched, the bytes after, with no
    /// await and no second fetch (Yingxia `PosterLoader.cached`,
    /// `App/GlassKit.swift:1445` at 903fe33).
    func testPeekReadsMemorySynchronously() async {
        let dir = tempDir()
        defer { remove(dir) }
        let fetcher = CountingFetcher(result: .success(cover(7, count: 60)))
        let cache = CoverImageCache(directory: dir, fetcher: { url in try await fetcher.fetch(url) })
        let url = URL(string: "https://example.com/peek.jpg")!
        XCTAssertNil(cache.peek(for: url))
        let fetched = await cache.data(for: url)
        XCTAssertEqual(fetched, cover(7, count: 60))
        XCTAssertEqual(cache.peek(for: url), cover(7, count: 60))
        let fetcherCalls = await fetcher.calls
        XCTAssertEqual(fetcherCalls, 1)
    }

    /// A cover fetched once survives a new cache instance through
    /// the disk layer — no second download.
    func testDiskHitAcrossInstances() async {
        let dir = tempDir()
        defer { remove(dir) }
        let fetcher = CountingFetcher(result: .success(cover(2, count: 60)))
        let first = CoverImageCache(directory: dir, fetcher: { url in try await fetcher.fetch(url) })
        let url = URL(string: "https://example.com/b.jpg")!
        let firstData = await first.data(for: url)
        XCTAssertEqual(firstData, cover(2, count: 60))
        let fetcherCalls = await fetcher.calls
        XCTAssertEqual(fetcherCalls, 1)
        let failing = CountingFetcher(result: .failure(FetchFailed()))
        let second = CoverImageCache(directory: dir, fetcher: { url in try await failing.fetch(url) })
        let secondData = await second.data(for: url)
        XCTAssertEqual(secondData, cover(2, count: 60))
        let failingCalls = await failing.calls
        XCTAssertEqual(failingCalls, 0)
    }

    /// Two concurrent requests for one cover share one download.
    func testConcurrentSameURLSharesOneDownload() async {
        let dir = tempDir()
        defer { remove(dir) }
        let fetcher = CountingFetcher(result: .success(cover(3, count: 60)))
        await fetcher.setDelay(.milliseconds(100))
        let cache = CoverImageCache(directory: dir, fetcher: { url in try await fetcher.fetch(url) })
        let url = URL(string: "https://example.com/c.jpg")!
        async let one = cache.data(for: url)
        async let two = cache.data(for: url)
        let (first, second) = await (one, two)
        XCTAssertEqual(first, cover(3, count: 60))
        XCTAssertEqual(second, cover(3, count: 60))
        let fetcherCalls = await fetcher.calls
        XCTAssertEqual(fetcherCalls, 1)
    }

    /// A failed fetch returns nil and is not cached: the next
    /// call tries the network again.
    func testFailureReturnsNilAndIsNotCached() async {
        let dir = tempDir()
        defer { remove(dir) }
        let fetcher = CountingFetcher(result: .failure(FetchFailed()))
        let cache = CoverImageCache(directory: dir, fetcher: { url in try await fetcher.fetch(url) })
        let url = URL(string: "https://example.com/d.jpg")!
        let first = await cache.data(for: url)
        let second = await cache.data(for: url)
        XCTAssertNil(first)
        XCTAssertNil(second)
        let fetcherCalls = await fetcher.calls
        XCTAssertEqual(fetcherCalls, 2)
    }

    /// An empty answer is not a cover: nil, and not cached.
    func testEmptyDataNotCached() async {
        let dir = tempDir()
        defer { remove(dir) }
        let fetcher = CountingFetcher(result: .success(Data()))
        let cache = CoverImageCache(directory: dir, fetcher: { url in try await fetcher.fetch(url) })
        let url = URL(string: "https://example.com/e.jpg")!
        let first = await cache.data(for: url)
        let second = await cache.data(for: url)
        XCTAssertNil(first)
        XCTAssertNil(second)
        let fetcherCalls = await fetcher.calls
        XCTAssertEqual(fetcherCalls, 2)
    }

    /// A disk entry past the 30-day TTL is dropped and re-fetched.
    func testDiskEntryExpiresAfterTTL() async {
        let dir = tempDir()
        defer { remove(dir) }
        let start = Date()
        let firstFetcher = CountingFetcher(result: .success(cover(4, count: 60)))
        let first = CoverImageCache(directory: dir, fetcher: { url in try await firstFetcher.fetch(url) }, now: { start })
        let url = URL(string: "https://example.com/f.jpg")!
        let firstData = await first.data(for: url)
        XCTAssertEqual(firstData, cover(4, count: 60))
        let late = start.addingTimeInterval(CoverImageCache.diskTTL + 1)
        let secondFetcher = CountingFetcher(result: .success(cover(5, count: 60)))
        let second = CoverImageCache(directory: dir, fetcher: { url in try await secondFetcher.fetch(url) }, now: { late })
        let secondData = await second.data(for: url)
        XCTAssertEqual(secondData, cover(5, count: 60))
        let secondFetcherCalls = await secondFetcher.calls
        XCTAssertEqual(secondFetcherCalls, 1)
    }

    /// Over the disk cap, the oldest file is evicted first.
    func testDiskCapEvictsOldest() async {
        let dir = tempDir()
        defer { remove(dir) }
        let fetcher = CountingFetcher(result: .success(cover(6, count: 60)))
        let cache = CoverImageCache(directory: dir, fetcher: { url in try await fetcher.fetch(url) }, diskByteLimit: 100)
        let one = URL(string: "https://example.com/g1.jpg")!
        let two = URL(string: "https://example.com/g2.jpg")!
        let firstData = await cache.data(for: one)
        let secondData = await cache.data(for: two)
        XCTAssertEqual(firstData, cover(6, count: 60))
        XCTAssertEqual(secondData, cover(6, count: 60))
        // A new instance has an empty memory: the first cover must
        // come from disk, and it is gone; the second is still there.
        let failing = CountingFetcher(result: .failure(FetchFailed()))
        let fresh = CoverImageCache(directory: dir, fetcher: { url in try await failing.fetch(url) }, diskByteLimit: 100)
        let cachedOne = await fresh.cachedData(for: one)
        let cachedTwo = await fresh.cachedData(for: two)
        XCTAssertNil(cachedOne)
        XCTAssertEqual(cachedTwo, cover(6, count: 60))
    }

    /// Over the memory cap, the least-recently-used entry leaves
    /// the memory (the disk still holds it, so the count is read
    /// through the test-only memory count, not a re-fetch).
    func testMemoryCapEvictsLeastRecentlyUsed() async {
        let dir = tempDir()
        defer { remove(dir) }
        let fetcher = CountingFetcher(result: .success(cover(7, count: 60)))
        let cache = CoverImageCache(directory: dir, fetcher: { url in try await fetcher.fetch(url) }, memoryByteLimit: 100)
        let one = URL(string: "https://example.com/h1.jpg")!
        let two = URL(string: "https://example.com/h2.jpg")!
        let firstData = await cache.data(for: one)
        let secondData = await cache.data(for: two)
        XCTAssertEqual(firstData, cover(7, count: 60))
        XCTAssertEqual(secondData, cover(7, count: 60))
        let entryCount = await cache.memoryEntryCount
        XCTAssertEqual(entryCount, 1)
        // The survivor is the newer one: reading the older one
        // again pulls it from disk, not the network.
        let callsBefore = await fetcher.calls
        let reread = await cache.data(for: one)
        XCTAssertEqual(reread, cover(7, count: 60))
        let fetcherCalls = await fetcher.calls
        XCTAssertEqual(fetcherCalls, callsBefore)
    }
}
