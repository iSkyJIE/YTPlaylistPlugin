import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Cover image cache (Yingxia `PosterLoader`, `App/GlassKit.swift:2668`)
//
// Yingxia's order, ported as far as this plugin's surfaces need:
// memory (`NSCache`, count 96 / 48 MB, `App/GlassKit.swift:2679`) ->
// disk (`MediaCache` artwork, 30-day TTL, `:2835`) -> saved file
// (`MusicDownloadLibrary.artworkFile`, `:2787`) -> network with a
// mobile Safari User-Agent (`:2693-2694`, `:2799-2803`). A rebuilt
// row draws its cover in its first frame from the memory hit
// (`PosterImage.shown`, `:2912`) instead of the placeholder until
// the load answers.
//
// What this port keeps, and what it leaves out (stated, not
// invented):
// - Memory + disk + network are all here, keyed by the cover URL's
//   SHA-256 (Core already ships pure-Swift SHA-256, as `MD5.swift`
//   before it). The disk TTL is Yingxia's 30 days; the disk cap
//   (200 MB, oldest first) is an Aloha choice — no `MediaCache`
//   cap was found in the 36053c0 checkout.
// - The "saved file" step is skipped for these covers: browse and
//   playlist-shelf covers are catalog artwork, never saved songs,
//   and a downloaded song's cover already lives in the downloads
//   store's shared `Artwork` directory (`DownloadsStore.artworkFile`,
//   `MusicDownloads.swift:317-320`), which `SavedCoverImage` reads
//   on the saved-song surfaces. Re-checking it here would only
//   duplicate that view's job.
// - No pixel downscaling: Yingxia decodes at `standardPixels` 720
//   (`:2686`); these cards draw at 148pt, and `UIImage(data:)`
//   decodes the whole file — small enough at these sizes that the
//   extra CGImage thumbnail step is not worth the platform split
//   (Core builds on Linux, where CoreGraphics does not exist).
// - Concurrent requests for one URL share one download (`pending`,
//   `:2761`), and a failed cover is retried once by the view, not
//   here (`PosterImage`, `:2946-2964`).

public actor CoverImageCache {
    /// Yingxia `PosterLoader` (`App/GlassKit.swift:2679`).
    public static let memoryCountLimit = 96
    public static let memoryByteLimit = 48 * 1024 * 1024
    /// Yingxia's disk TTL (`App/GlassKit.swift:2835`).
    public static let diskTTL: TimeInterval = 30 * 86400
    /// Aloha choice (no Yingxia source found for the MediaCache cap):
    /// the disk folder never grows past this; the oldest files go first.
    public static let diskByteLimit = 200 * 1024 * 1024

    public typealias Fetcher = @Sendable (URL) async throws -> Data

    private let directory: URL
    private let fetch: Fetcher
    private let now: @Sendable () -> Date
    private let memoryByteLimit: Int
    private let diskByteLimit: Int

    private struct MemoryEntry {
        var data: Data
        var lastAccess: Date
    }

    private var memory: [String: MemoryEntry] = [:]
    private var memoryBytes = 0
    private var pending: [String: Task<Data, Error>] = [:]

    public static let shared = CoverImageCache()

    public init(
        directory: URL? = nil,
        fetcher: Fetcher? = nil,
        memoryByteLimit: Int? = nil,
        diskByteLimit: Int? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        if let directory {
            self.directory = directory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directory = caches.appendingPathComponent("AlohaCoverCache", isDirectory: true)
        }
        // A static-function reference is not an `@Sendable`
        // closure literal, so the fallback is wrapped: the
        // literal captures nothing and is `@Sendable`.
        self.fetch = fetcher ?? { url in try await Self.defaultFetch(url) }
        self.memoryByteLimit = memoryByteLimit ?? Self.memoryByteLimit
        self.diskByteLimit = diskByteLimit ?? Self.diskByteLimit
        self.now = now
    }

    /// Yingxia's mobile Safari User-Agent (`App/GlassKit.swift:2693-2694`):
    /// some image hosts' firewalls answer 403 to a short desktop one.
    public static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    public static func defaultFetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue(mobileUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.fetchData(for: request)
        return data
    }

    /// Memory entries, for tests only: the disk layer would mask a
    /// memory eviction (a miss there still hits the disk).
    var memoryEntryCount: Int { memory.count }

    /// The cached bytes for `url` without touching the network:
    /// memory first, then disk (dropping expired files). Nil when
    /// nothing is cached. The view reads the full `data(for:)` for
    /// its first frame instead (Yingxia `PosterImage.shown`,
    /// `App/GlassKit.swift:2912` — a synchronous memory read the
    /// actor cannot offer); this is the no-network half of it.
    public func cachedData(for url: URL) -> Data? {
        let key = Self.key(url)
        if let entry = memory[key] {
            memory[key]?.lastAccess = now()
            return entry.data
        }
        let file = fileURL(forKey: key)
        guard let data = try? Data(contentsOf: file), isFresh(file) else {
            if FileManager.default.fileExists(atPath: file.path) {
                try? FileManager.default.removeItem(at: file)
            }
            return nil
        }
        storeInMemory(key: key, data: data)
        return data
    }

    /// The cover bytes for `url`: cache first, one shared download
    /// on a miss (Yingxia `PosterLoader.load`,
    /// `App/GlassKit.swift:2751-2857`). Nil when the cover cannot
    /// be fetched — the caller shows its placeholder.
    public func data(for url: URL) async -> Data? {
        if let cached = cachedData(for: url) { return cached }
        let key = Self.key(url)
        if let task = pending[key] { return try? await task.value }
        let fetcher = fetch
        let task = Task<Data, Error> { try await fetcher(url) }
        pending[key] = task
        do {
            let data = try await task.value
            pending[key] = nil
            guard !data.isEmpty else { return nil }
            storeInMemory(key: key, data: data)
            storeOnDisk(key: key, data: data)
            return data
        } catch {
            pending[key] = nil
            return nil
        }
    }

    private static func key(_ url: URL) -> String { SHA256.hex(url.absoluteString) }

    private func fileURL(forKey key: String) -> URL {
        directory.appendingPathComponent(key, isDirectory: false)
    }

    private func isFresh(_ file: URL) -> Bool {
        guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
              let modified = values.contentModificationDate else { return false }
        return now().timeIntervalSince(modified) < Self.diskTTL
    }

    private func storeInMemory(key: String, data: Data) {
        if let old = memory[key] { memoryBytes -= old.data.count }
        memory[key] = MemoryEntry(data: data, lastAccess: now())
        memoryBytes += data.count
        while memory.count > Self.memoryCountLimit || memoryBytes > memoryByteLimit {
            guard let oldest = memory.min(by: { $0.value.lastAccess < $1.value.lastAccess }) else { break }
            memoryBytes -= oldest.value.data.count
            memory.removeValue(forKey: oldest.key)
        }
    }

    private func storeOnDisk(key: String, data: Data) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: fileURL(forKey: key), options: .atomic)
        pruneDisk()
    }

    private func pruneDisk() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
        ) else { return }
        var total = 0
        var dated: [(URL, Date, Int)] = []
        for file in files {
            guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let modified = values.contentModificationDate,
                  let size = values.fileSize
            else { continue }
            // Expired entries go first, whatever the size.
            if now().timeIntervalSince(modified) >= Self.diskTTL {
                try? fm.removeItem(at: file)
                continue
            }
            total += size
            dated.append((file, modified, size))
        }
        guard total > diskByteLimit else { return }
        for (file, _, size) in dated.sorted(by: { $0.1 < $1.1 }) {
            try? fm.removeItem(at: file)
            total -= size
            if total <= diskByteLimit { break }
        }
    }
}
