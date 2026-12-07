import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Source health (Yingxia `MusicSourceHealth`, adapted)
//
// Per-source health: whether each catalog platform and each
// channel last answered, how often it failed in a row, and how
// long it stays cooled down. Cooling follows Yingxia: 60 s,
// doubling on each consecutive counting failure, capped at
// 30 minutes. Only `countsAgainstChannel` errors (rate limit,
// upstream risk, auth, timeout, bad response) count — a song a
// channel simply lacks, a cancellation, or the device being
// offline never counts (see `SourceError.countsAgainstChannel`).
//
// Health is persisted (`source-health.json` in the module's data
// directory, same pattern as FavoritesStore) so a restart does
// not forget that a channel was just failing. A corrupt file
// reads as empty — the plugin never crashes over a health file.
//
// A "source" here is keyed by a plain string so catalogs,
// channels, LX sources and extensions share one store:
//   - catalog platform: "catalog:qq" / "catalog:netease" / ...
//   - channel: "channel:vkeys" / "channel:gdstudio" / ...
//   - LX source: "lx:<source id>"
//   - extension: "ext:<extension id>"

/// One source's health record.
public struct SourceHealthRecord: Codable, Sendable, Equatable {
    /// Last probe / resolve outcome: true = answered.
    public var lastOK: Bool?
    public var lastChecked: Date?
    public var consecutiveFailures: Int
    /// No new probe before this (cooling down).
    public var cooldownUntil: Date?

    public init(lastOK: Bool? = nil, lastChecked: Date? = nil, consecutiveFailures: Int = 0, cooldownUntil: Date? = nil) {
        self.lastOK = lastOK
        self.lastChecked = lastChecked
        self.consecutiveFailures = consecutiveFailures
        self.cooldownUntil = cooldownUntil
    }

    /// Whether a probe is due (never checked, or past cooldown).
    public func isProbeDue(now: Date = Date()) -> Bool {
        guard let until = cooldownUntil else { return true }
        return now >= until
    }

    /// Cooldown after `failures` consecutive counting failures:
    /// 60 s, doubling, capped at 30 min. Pure, covered by tests.
    public static func cooldown(forFailures failures: Int) -> TimeInterval {
        guard failures > 0 else { return 0 }
        let seconds = 60.0 * pow(2.0, Double(failures - 1))
        return min(seconds, 30 * 60)
    }
}

public struct SourceHealth: Codable, Sendable {
    public var records: [String: SourceHealthRecord]

    public init(records: [String: SourceHealthRecord] = [:]) {
        self.records = records
    }
}

public actor SourceHealthStore {
    public let directory: URL
    private var fileURL: URL { directory.appendingPathComponent("source-health.json") }

    public init(directory: URL) {
        self.directory = directory
    }

    public func load() -> SourceHealth {
        guard let data = try? Data(contentsOf: fileURL) else { return SourceHealth() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let health = try? decoder.decode(SourceHealth.self, from: data) else {
            return SourceHealth()
        }
        return health
    }

    public func record(for key: String) -> SourceHealthRecord {
        load().records[key] ?? SourceHealthRecord()
    }

    /// Record a success: clears the failure streak and the
    /// cooldown, stamps the check time.
    public func recordSuccess(_ key: String, now: Date = Date()) throws {
        var health = load()
        var record = health.records[key] ?? SourceHealthRecord()
        record.lastOK = true
        record.lastChecked = now
        record.consecutiveFailures = 0
        record.cooldownUntil = nil
        health.records[key] = record
        try save(health)
    }

    /// Record a failure. Only counting errors (see
    /// `SourceError.countsAgainstChannel`) raise the streak and
    /// set a cooldown; other errors only stamp the check time
    /// and mark the last outcome false.
    public func recordFailure(_ key: String, error: SourceError, now: Date = Date()) throws {
        var health = load()
        var record = health.records[key] ?? SourceHealthRecord()
        record.lastOK = false
        record.lastChecked = now
        if error.countsAgainstChannel {
            record.consecutiveFailures += 1
            record.cooldownUntil = now.addingTimeInterval(
                SourceHealthRecord.cooldown(forFailures: record.consecutiveFailures))
        }
        health.records[key] = record
        try save(health)
    }

    /// Record a probe outcome directly (the probe already decided
    /// ok / not-ok; a failed probe counts like a counting error).
    public func recordProbe(_ key: String, ok: Bool, now: Date = Date()) throws {
        if ok {
            try recordSuccess(key, now: now)
        } else {
            try recordFailure(key, error: .invalidResponse("probe failed"), now: now)
        }
    }

    private func save(_ health: SourceHealth) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(health)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - Probing

/// The outcome of one probe: did the source answer, and how
/// long did it take.
public struct HealthProbeResult: Sendable {
    public var ok: Bool
    public var latency: TimeInterval

    public init(ok: Bool, latency: TimeInterval) {
        self.ok = ok
        self.latency = latency
    }
}

public enum SourceHealthProbe {
    /// The probe query: an artist whose songs exist on all four
    /// catalogs. This is a health-check query, not user content —
    /// it never appears in a playlist.
    public static let probeQuery = "周杰伦"

    /// Probe a catalog: search the probe query, ok when it returns
    /// at least one track.
    public static func probeCatalog(
        _ catalog: any MusicCatalogSource, session: URLSession = .shared
    ) async -> HealthProbeResult {
        let start = Date()
        do {
            let tracks = try await catalog.search(probeQuery, page: 1)
            return HealthProbeResult(ok: !tracks.isEmpty, latency: Date().timeIntervalSince(start))
        } catch {
            return HealthProbeResult(ok: false, latency: Date().timeIntervalSince(start))
        }
    }

    /// Probe one channel provider: resolve a song ID the catalog
    /// just returned. Ok when the provider answers with a usable
    /// address. `songID`/`platform` come from a live catalog
    /// search, never from a hardcoded ID.
    public static func probeChannel(
        _ provider: any MusicStreamProvider, songID: String, platform: MusicPlatform,
        quality: MusicAudioQuality = .standard, key: String = ""
    ) async -> HealthProbeResult {
        let start = Date()
        do {
            let stream = try await provider.resolve(songID, platform: platform, quality: quality, key: key)
            let ok = stream.url.host != nil
            return HealthProbeResult(ok: ok, latency: Date().timeIntervalSince(start))
        } catch {
            return HealthProbeResult(ok: false, latency: Date().timeIntervalSince(start))
        }
    }
}
