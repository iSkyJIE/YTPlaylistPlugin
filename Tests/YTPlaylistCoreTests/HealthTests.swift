import XCTest
@testable import AlohaCore

// Source health (Phase 4): cooldown math, record persistence,
// probe outcomes. No network — the probe itself is live-gated
// elsewhere (its inputs are pure here).

final class HealthTests: XCTestCase {

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    func testCooldownMath() {
        XCTAssertEqual(SourceHealthRecord.cooldown(forFailures: 0), 0)
        XCTAssertEqual(SourceHealthRecord.cooldown(forFailures: 1), 60)
        XCTAssertEqual(SourceHealthRecord.cooldown(forFailures: 2), 120)
        XCTAssertEqual(SourceHealthRecord.cooldown(forFailures: 3), 240)
        // Capped at 30 minutes.
        XCTAssertEqual(SourceHealthRecord.cooldown(forFailures: 100), 1800)
    }

    func testProbeDue() {
        // Due means "no cooldown in force": a fresh record has
        // none, so it is due; only a future cooldown holds a
        // probe back. The last outcome does not matter — a source
        // that answered fine is still re-probed on demand.
        var record = SourceHealthRecord()
        XCTAssertTrue(record.isProbeDue())
        record.lastOK = true
        record.lastChecked = Date()
        XCTAssertTrue(record.isProbeDue())
        record.consecutiveFailures = 1
        record.cooldownUntil = Date().addingTimeInterval(3600)
        XCTAssertFalse(record.isProbeDue())
        record.cooldownUntil = Date().addingTimeInterval(-1)
        XCTAssertTrue(record.isProbeDue())
    }

    func testSuccessAndFailureRoundTrip() async throws {
        let store = SourceHealthStore(directory: tempDir())
        try await store.recordSuccess("catalog:qq")
        var record = await store.record(for: "catalog:qq")
        XCTAssertEqual(record.lastOK, true)
        XCTAssertEqual(record.consecutiveFailures, 0)
        XCTAssertNil(record.cooldownUntil)
        // A first counting failure raises the streak but only
        // notes it — Yingxia cools from the second consecutive
        // failure (`MusicSourceHealth.swift:80-91`).
        try await store.recordFailure("catalog:qq", error: .invalidResponse("bad"))
        record = await store.record(for: "catalog:qq")
        XCTAssertEqual(record.lastOK, false)
        XCTAssertEqual(record.consecutiveFailures, 1)
        XCTAssertNil(record.cooldownUntil)
        // The second consecutive counting failure sets a cooldown.
        try await store.recordFailure("catalog:qq", error: .timeout)
        record = await store.record(for: "catalog:qq")
        XCTAssertEqual(record.consecutiveFailures, 2)
        XCTAssertNotNil(record.cooldownUntil)
        // A non-counting failure (network) stamps the time only.
        try await store.recordFailure("catalog:qq", error: .network("offline"))
        record = await store.record(for: "catalog:qq")
        XCTAssertEqual(record.consecutiveFailures, 2)
    }

    func testUpstreamRiskCooldownAtLeastTenMinutes() async throws {
        // Yingxia `MusicSourceHealth.swift:28`: `riskCooldown`
        // is 10 minutes minimum, even though the doubling ladder
        // would give 60 s for the second failure.
        let store = SourceHealthStore(directory: tempDir())
        let now = Date()
        try await store.recordFailure("channel:vkeys", error: .timeout, now: now)
        try await store.recordFailure("channel:vkeys", error: .upstreamRisk, now: now)
        let record = await store.record(for: "channel:vkeys")
        let cooldown = record.cooldownUntil?.timeIntervalSince(now) ?? 0
        XCTAssertGreaterThanOrEqual(cooldown, 10 * 60 - 1)
    }

    func testRecordProbe() async throws {
        let store = SourceHealthStore(directory: tempDir())
        try await store.recordProbe("channel:vkeys", ok: true)
        let okRecord = await store.record(for: "channel:vkeys")
        XCTAssertEqual(okRecord.lastOK, true)
        try await store.recordProbe("channel:vkeys", ok: false)
        let record = await store.record(for: "channel:vkeys")
        XCTAssertEqual(record.lastOK, false)
        XCTAssertEqual(record.consecutiveFailures, 1)
    }

    func testPersistenceAcrossInstances() async throws {
        let dir = tempDir()
        let first = SourceHealthStore(directory: dir)
        try await first.recordSuccess("catalog:netease")
        let second = SourceHealthStore(directory: dir)
        let neRecord = await second.record(for: "catalog:netease")
        XCTAssertEqual(neRecord.lastOK, true)
        let qqRecord = await second.record(for: "catalog:qq")
        XCTAssertNil(qqRecord.lastOK)
    }

    func testCorruptHealthFileReadsEmpty() async {
        let dir = tempDir()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? "garbage".write(to: dir.appendingPathComponent("source-health.json"), atomically: true, encoding: .utf8)
        let store = SourceHealthStore(directory: dir)
        let health = await store.load()
        XCTAssertTrue(health.records.isEmpty)
    }
}
