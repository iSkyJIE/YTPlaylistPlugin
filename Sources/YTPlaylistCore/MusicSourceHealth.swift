import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Source health (Yingxia `MusicSourceHealth`, adapted)
//
// Per-source health: whether each catalog platform and each
// channel last answered, how often it failed in a row, and how
// long it stays cooled down. Cooling follows Yingxia
// (`MusicSourceHealth.swift:80-91`): a single timeout / bad
// answer is only noted — the cooldown starts at the second
// consecutive counting failure — then 60 s, doubling on each
// further failure, capped at 30 minutes; `.upstreamRisk` cools
// at least 10 minutes. Only `countsAgainstChannel` errors (rate
// limit, upstream risk, auth, timeout, bad response) count — a
// song a channel simply lacks, a cancellation, or the device
// being offline never counts (see
// `SourceError.countsAgainstChannel`).
//
// Health is persisted (`source-health.json` in the module's data
// directory, same pattern as FavoritesStore) so a restart does
// not forget that a channel was just failing. A corrupt file
// reads as empty — the plugin never crashes over a health file.
//
// A "source" here is keyed by a plain string so catalogs,
// channels, LX sources and extensions share one store:
//   - catalog platform: "catalog:qq" / "catalog:netease" / ...
//   - resolve: "provider|platform|resolve" (Yingxia
//     `MusicHealth.key`, `MusicSourceHealth.swift:55` — the
//     resolver's keys, 1.0.103; the old flat "channel:<id>" /
//     "lx:<id>" / "ext:<id>" keys go stale in the persisted file
//     and are ignored)
//   - LX source: "lx:<source id>"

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

    /// Whether `key` is cooling down (Yingxia
    /// `MusicSourceHealth.failing`, `MusicSourceHealth.swift:93-99`).
    /// Used by the resolver to split ready routes from cooling
    /// ones — a cooling route is asked only when nothing ready
    /// could play the song.
    public func failing(_ key: String, now: Date = Date()) -> Bool {
        guard let until = load().records[key]?.cooldownUntil else { return false }
        return now < until
    }

    /// When the earliest route whose key starts with `prefix`
    /// may be asked again (Yingxia
    /// `MusicSourceHealth.coolingUntil`,
    /// `MusicSourceHealth.swift:101-106`). The resolver uses it
    /// for the "try again in …" wait (1.0.103, audit Area 7 G9).
    public func coolingUntil(prefix: String, now: Date = Date()) -> Date? {
        let records = load().records
        return records.keys
            .filter { $0.hasPrefix(prefix) }
            .compactMap { records[$0]?.cooldownUntil }
            .filter { $0 > now }
            .min()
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
    /// `SourceError.countsAgainstChannel`) raise the streak; a
    /// cooldown starts at the SECOND consecutive counting
    /// failure (Yingxia `MusicSourceHealth.swift:80-91`: a
    /// single timeout / bad answer is only noted, cooling
    /// starts at the second), and `.upstreamRisk` cools at
    /// least 10 minutes (Yingxia L28 `riskCooldown`), because
    /// retrying a risk-flagged upstream soon never helps.
    /// Other errors only stamp the check time and mark the
    /// last outcome false.
    public func recordFailure(_ key: String, error: SourceError, now: Date = Date()) throws {
        var health = load()
        var record = health.records[key] ?? SourceHealthRecord()
        record.lastOK = false
        record.lastChecked = now
        if error.countsAgainstChannel {
            record.consecutiveFailures += 1
            if record.consecutiveFailures >= 2 {
                var seconds = SourceHealthRecord.cooldown(forFailures: record.consecutiveFailures)
                if error == .upstreamRisk {
                    seconds = max(seconds, 10 * 60)
                }
                record.cooldownUntil = now.addingTimeInterval(seconds)
            }
        }
        // A rate limit carries its own "ask again at" (Yingxia
        // `MusicSourceHealth.swift:80-91`): the cooldown is at
        // least the server's `until`, and at least 60 s even on
        // the first failure — a 429 is a fact, not a streak.
        if case .rateLimited(let until) = error {
            let limit = max(until ?? now.addingTimeInterval(SourceHealthRecord.cooldown(forFailures: max(record.consecutiveFailures, 1))), now.addingTimeInterval(60))
            record.cooldownUntil = max(record.cooldownUntil ?? .distantPast, limit)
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

// NOTE (1.0.42): the `SourceHealthProbe` helper that used to live here is deleted. It was
// invented — Yingxia has no health probe (`MusicSourceHealth` is purely record-based) — and
// nothing in the plugin called it: no UI, no call sites. Health is recorded from real
// resolves and searches only (see `recordSuccess` / `recordFailure` above).
