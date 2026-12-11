import Foundation
import Observation

// MARK: - Download queue (Yingxia `MusicDownloadLibrary`, queue half)
//
// The songs on their way to the cache: each song's state, its bytes
// so far, and the queue that fetches them two at a time. Ported from
// Yingxia's `MusicDownloadLibrary`
// (`Sources/TVCore/MusicDownloads.swift:88-101, 164-189, 195-227, 310-346, 364-392`)
// — the finished songs live in `DownloadsStore` (the completed half),
// this class holds only the pending ones, as Yingxia's `pending`
// (`MusicDownloads.swift:166`) filters `items` for `isPending`.
//
// A finished song leaves this queue: `onFinished` adopts its file
// into the store, and the queue drops the item — Yingxia keeps it as
// `completed` in the same list, Aloha keeps completed songs in the
// store's index instead (1.0.9), so the two halves never overlap.
//
// Resume is a continuation (1.0.80): pausing keeps the partial
// file (or the HLS folder) and the resolved address, and resuming
// fetches only what is missing — Yingxia `Transfer` resume
// (`MusicDownloads.swift:164-172, 179-184`; `DownloadTransfer.swift:3-4`
// — a stopped download reads its plan back and fetches only what is
// missing). Cancelling still deletes the partial file; pausing does
// not. An expired link is resolved again instead of failing the
// song (`TransferError.expired`, `DownloadTransfer.swift:63`).

// MARK: - Transfer

/// What a finished transfer hands back: the streamed file and the
/// response's MIME type, so the finisher can save it under the right
/// extension (1.0.71). An HLS transfer hands back the song's folder
/// instead — `fileURL` is the folder and `media` is the playable
/// playlist inside it (`"index.m3u8"`), Yingxia `Transfer.finish`
/// (`Sources/TVCore/DownloadTransfer.swift:850-854`) returning the
/// playable path inside the folder (1.0.79). The queue must NOT
/// delete that folder after `onFinished`: it is the saved song, not
/// a temp file.
public struct DownloadTransferResult: Sendable {
    public let fileURL: URL
    public let mimeType: String?
    public let media: String?

    public init(fileURL: URL, mimeType: String?, media: String? = nil) {
        self.fileURL = fileURL
        self.mimeType = mimeType
        self.media = media
    }
}

/// Fetches one pending song's bytes into a file, reporting
/// `(received, expected)` as they land (expected nil when the
/// response does not say how big the file is). An HLS song fetches
/// its playlist + segments into a folder instead (1.0.79) and hands
/// that folder back with `media` set — the queue then keeps the
/// folder (see `DownloadTransferResult`). The queue owns the state
/// machine; the plugin layer owns the fetching, because only it can
/// resolve a track to a direct audio URL or an HLS playlist
/// (`PlayerViewModel.downloadSource`). The transfer must throw
/// `CancellationError` (or just end) when its task is cancelled —
/// pausing and cancelling stop the transfer that way.
public typealias DownloadTransfer = (
    PendingDownload,
    @escaping (Int64, Int64?) -> Void
) async throws -> DownloadTransferResult

/// Adopts a transferred file into the finished store — the queue
/// calls this before dropping the item. Throws when the file cannot
/// be saved; the item then fails instead of vanishing.
public typealias DownloadFinished = (
    PendingDownload,
    DownloadTransferResult
) async throws -> Void

/// The address a run resolved, kept across a pause or a relaunch so
/// a resume asks the same address again instead of resolving a new
/// one — Yingxia `TransferPlan.urls` / `headers` / `kind`
/// (`Sources/TVCore/DownloadTransfer.swift:38-43`), saved beside the
/// media as `plan.json` (`:3-4`). A fresh resolve replaces it; an
/// expired link clears it so the next run resolves again. A
/// re-resolve can return a different URL, and resuming a byte prefix
/// against a different file would corrupt it — Yingxia avoids this by
/// reusing the stored plan URLs. Optional with a default, so old
/// pending JSON decodes with `decodeIfPresent`.
public struct DownloadSourceRef: Codable, Hashable, Sendable {
    public var url: String
    public var headers: [String: String]
    public var isHLS: Bool

    public init(url: String, headers: [String: String], isHLS: Bool) {
        self.url = url
        self.headers = headers
        self.isHLS = isHLS
    }
}

/// One song on its way to the cache — Yingxia `MusicDownload`
/// (`Sources/TVCore/MusicDownloads.swift:11-62`), pending half only:
/// no `completed` status, no saved file, no lyrics or cover (those
/// are audit item 9, a later version).
public struct PendingDownload: Identifiable, Codable, Hashable, Sendable {

    /// Yingxia `DownloadItem.Status`
    /// (`MusicDownloads.swift:15`, shared with the episode queue):
    /// queued, downloading, finishing, paused, failed — completed
    /// songs are not pending items and never appear here.
    public enum Status: String, Codable, Sendable {
        case queued
        case downloading
        case finishing
        case paused
        case failed
    }

    public let track: PlaylistTrack
    public let created: Date
    public internal(set) var status: Status = .queued
    /// Why it failed, shown in the row — Yingxia stores
    /// `error.localizedDescription` (`MusicDownloads.swift:443`).
    public internal(set) var failure: String?
    /// Bytes written so far.
    public internal(set) var received: Int64 = 0
    /// Bytes the response promised, nil when it did not say.
    public internal(set) var expected: Int64?
    /// The address the last run resolved (see `DownloadSourceRef`).
    /// Nil until a run resolves, and cleared when the link expires.
    public var source: DownloadSourceRef? = nil
    /// The localized playlist text the last HLS run wrote — Yingxia
    /// `TransferPlan.playlist` (`DownloadTransfer.swift:43`) — so
    /// a renewal can tell whether the fresh playlist is the same
    /// media: equal keeps the parts already down, different starts
    /// over (`renew`, `:212-230`). Nil for file downloads.
    public var hlsPlaylist: String? = nil
    /// What the last resolve won — Yingxia `MusicDownload.candidate`
    /// (`MusicDownloads.swift:15`), recorded at download time
    /// (`resolve`, `:247`) so the finisher can store it with the
    /// song. Nil until a run resolves; a renewal replaces it.
    public var candidate: DownloadCandidate? = nil
    /// The probe the last resolve won (1.0.104, wave 2, G18):
    /// the finisher records it with the song alongside the
    /// candidate, so local play knows the format, duration and
    /// completeness without probing again. Nil until a run
    /// resolves; a renewal replaces it.
    public var probe: MusicProbeResult? = nil

    public init(track: PlaylistTrack, created: Date) {
        self.track = track
        self.created = created
    }

    public var id: String { track.id }

    /// 0...1 by bytes; 0 until the size is known — Yingxia
    /// `MusicDownload.fraction` (`MusicDownloads.swift:46-54`).
    public var fraction: Double {
        guard let expected, expected > 0 else { return 0 }
        return min(1, Double(received) / Double(expected))
    }

    /// Running right now — Yingxia `MusicDownload.isActive`
    /// (`MusicDownloads.swift:56`).
    public var isActive: Bool { status == .downloading || status == .finishing }
}

/// The per-run byte counts, read by the 1-second ticker — Yingxia
/// `DownloadMeter` (the episode queue's meter, read in
/// `MusicDownloadLibrary.tick`, `MusicDownloads.swift:518-536`).
/// A class so the progress callback can update it through the
/// `running` dictionary without a copy.
private final class DownloadMeter {
    var received: Int64 = 0
    var expected: Int64?
}

/// The pending-download queue — Yingxia `MusicDownloadLibrary`
/// (`Sources/TVCore/MusicDownloads.swift:88-101, 164-189, 195-227, 310-346, 364-392`),
/// pending half only. The queue is `@MainActor` like Yingxia's
/// library, and `@Observable` like `MusicBrowseModel` (1.0.74), so
/// the downloads view reads `pending` directly and the Linux tests
/// drive the same state machine.
@MainActor @Observable public final class DownloadQueue {

    /// A song is one file, so a couple at a time is enough to keep
    /// the connection busy — Yingxia `MusicDownloadLibrary.simultaneous`
    /// (`MusicDownloads.swift:50`).
    public static let simultaneous = 2

    /// The songs on their way, in queue order.
    public private(set) var pending: [PendingDownload] = []

    /// Songs on their way that are paused, and none running or
    /// waiting: Resume All rather than Pause All — Yingxia
    /// `MusicDownloadLibrary.isPaused` (`MusicDownloads.swift:185-189`).
    public var isPaused: Bool {
        pending.contains { $0.status == .paused } && !pending.contains { $0.status == .queued || $0.isActive }
    }

    /// Called after a structural change to `pending` (enqueue,
    /// retry, pause, resume, remove, finish, fail) — not on the
    /// 1-second progress ticks. The player uses it to keep its
    /// `isDownloading` flag in step.
    public var onPendingChange: (() -> Void)?

    /// Called each time a download starts running. The iOS app uses
    /// it to keep downloads going in the background — Yingxia
    /// `MusicDownloadLibrary.onStart` (`MusicDownloads.swift:64-65`).
    /// Set by the player, which starts a background task in it.
    public var onStart: (@MainActor () -> Void)?

    /// Remembers the address a run resolved, so a pause or a
    /// relaunch resumes against the same address — Yingxia
    /// `TransferPlan`, saved as `plan.json`
    /// (`DownloadTransfer.swift:3-4`).
    public func setSource(_ source: DownloadSourceRef, for id: String) {
        update(id) { $0.source = source }
        save()
    }

    /// Remembers what the last resolve won, so the finisher can
    /// store it with the song — Yingxia `resolve`
    /// (`MusicDownloads.swift:247`). A renewal replaces it.
    public func setCandidate(_ candidate: DownloadCandidate, for id: String) {
        update(id) { $0.candidate = candidate }
        save()
    }

    /// Remembers the probe the last resolve won, so the
    /// finisher can record it with the song alongside the
    /// candidate (1.0.104, wave 2, G18). A renewal replaces it.
    public func setProbe(_ probe: MusicProbeResult, for id: String) {
        update(id) { $0.probe = probe }
        save()
    }

    /// Forgets the resolved address: the link expired, so the next
    /// run resolves again (Yingxia `TransferError.expired`,
    /// `DownloadTransfer.swift:63`).
    public func clearSource(for id: String) {
        update(id) { $0.source = nil }
        save()
    }

    /// Remembers the localized playlist the last HLS run wrote, so
    /// a renewal can tell whether the fresh playlist is the same
    /// media — Yingxia `TransferPlan.playlist`
    /// (`DownloadTransfer.swift:43`) and `renew` (`:212-230`).
    public func setHLSPlaylist(_ text: String?, for id: String) {
        update(id) { $0.hlsPlaylist = text }
        save()
    }

    /// The directory holding the finished files and the pending
    /// index — the same directory the `DownloadsStore` owns.
    public let directory: URL

    /// The pending index file, beside the store's `downloads.json`.
    private var pendingURL: URL { directory.appendingPathComponent("downloads-pending.json") }

    private let transfer: DownloadTransfer
    private let onFinished: DownloadFinished

    private var running: [String: (run: UUID, task: Task<Void, Never>, meter: DownloadMeter)] = [:]
    private var ticker: Task<Void, Never>?
    private var savedAt = Date.distantPast

    /// Reads the pending index (a download interrupted by a
    /// relaunch comes back queued) and resumes whatever is queued
    /// — Yingxia's `init` ends in `schedule()`
    /// (`MusicDownloads.swift:154`).
    public init(directory: URL, transfer: @escaping DownloadTransfer, onFinished: @escaping DownloadFinished) {
        self.directory = directory
        self.transfer = transfer
        self.onFinished = onFinished
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
        schedule()
    }

    public func item(id: String) -> PendingDownload? { pending.first { $0.id == id } }

    /// Queues the songs not saved yet, in order; failed and paused
    /// ones are tried again — Yingxia `MusicDownloadLibrary.download`
    /// (`MusicDownloads.swift:199-227`, minus the collection
    /// bookkeeping, which is audit item 4).
    public func enqueue(_ track: PlaylistTrack) {
        if let existing = item(id: track.id) {
            if existing.status == .failed || existing.status == .paused {
                update(existing.id) { $0.status = .queued; $0.failure = nil }
            }
            // Already queued, downloading or finishing: on its way.
        } else {
            pending.append(PendingDownload(track: track, created: Date()))
        }
        save(); schedule(); notifyChange()
    }

    /// Puts a failed download back in the queue — Yingxia
    /// `MusicDownloadLibrary.retry` (`MusicDownloads.swift:232-240`).
    public func retry(_ id: String) {
        guard let item = item(id: id), item.status == .failed || item.status == .paused else { return }
        update(id) { $0.status = .queued; $0.failure = nil }
        save(); schedule(); notifyChange()
    }

    /// Puts every failed song back in the queue — Yingxia
    /// `MusicDownloadLibrary.retryFailed` (`MusicDownloads.swift:329-335`).
    public func retryFailed() {
        for item in pending where item.status == .failed {
            update(item.id) { $0.status = .queued; $0.failure = nil }
        }
        save(); schedule(); notifyChange()
    }

    /// Stops every song on its way and keeps it paused, also after
    /// a relaunch, until `resumeAll()` — Yingxia
    /// `MusicDownloadLibrary.pauseAll` (`MusicDownloads.swift:164-172`).
    /// The partial file (or the HLS folder) stays: resume fetches
    /// only what is missing. Only cancelling (`remove`) deletes the
    /// partial file. The meter is flushed into the item first, so
    /// the saved byte count is the real one.
    public func pauseAll() {
        tick()
        for item in pending where item.status == .queued || item.isActive {
            stop(item.id)
            update(item.id) { $0.status = .paused }
        }
        save(); schedule(); notifyChange()
    }

    /// Puts paused songs back in the queue; they continue from where
    /// they stopped — Yingxia `MusicDownloadLibrary.resumeAll`
    /// (`MusicDownloads.swift:179-184`): "they continue from where
    /// they stopped."
    public func resumeAll() {
        for item in pending where item.status == .paused {
            update(item.id) { $0.status = .queued }
        }
        save(); schedule(); notifyChange()
    }

    /// Stops running downloads without failing them, for when the
    /// app goes to the background: they continue from where they
    /// were on `wake()` — Yingxia `suspend`/`wake`
    /// (`MusicDownloads.swift:185-193`). Paused songs stay paused;
    /// queued ones stay queued. The partial files stay, like
    /// `pauseAll`.
    public func suspend() {
        tick()
        for id in Array(running.keys) {
            stop(id)
            update(id) { $0.status = .queued }
        }
        save()
    }

    /// Restarts whatever `suspend()` stopped — Yingxia `wake`
    /// (`MusicDownloads.swift:191`).
    public func wake() { schedule() }

    /// Stops and deletes songs, saved or not — Yingxia
    /// `MusicDownloadLibrary.remove` (`MusicDownloads.swift:245-279`,
    /// minus the collections and the shared-cover bookkeeping,
    /// which belong to audit items 4 and 9). An HLS song's folder
    /// goes too (1.0.79).
    public func remove(_ ids: [String]) {
        for id in ids {
            stop(id)
            try? FileManager.default.removeItem(at: partURL(for: id))
            try? FileManager.default.removeItem(at: folderURL(for: id))
        }
        pending.removeAll { ids.contains($0.id) }
        save(); schedule(); notifyChange()
    }

    /// Starts queued songs while fewer than `simultaneous` are
    /// running, and runs a 1-second ticker while any are — Yingxia
    /// `MusicDownloadLibrary.schedule` (`MusicDownloads.swift:364-392`).
    private func schedule() {
        for item in pending where item.status == .queued {
            guard running.count < Self.simultaneous else { break }
            start(item.id)
        }
        if running.isEmpty { ticker?.cancel(); ticker = nil }
        else if ticker == nil {
            ticker = Task { [weak self] in
                while let self, !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    self.tick()
                }
            }
        }
    }

    private func start(_ id: String) {
        let run = UUID(), meter = DownloadMeter()
        // The meter starts where the last run stopped: the bytes
        // already on disk — Yingxia `Transfer.begin`
        // (`DownloadTransfer.swift:247-268`) resets the meter to
        // what is on disk (`saved`). The transfer itself stats the
        // part file as ground truth for its Range offset and reports
        // the resume point first, so the meter converges either way.
        // The update runs before the item is read: the transfer
        // must see the seeded byte count, not the pre-update one.
        update(id) { $0.status = .downloading; $0.failure = nil; $0.received = self.diskBytes(for: id) }
        guard let item = item(id: id) else { return }
        save()
        // The transfer reports into this run's meter; the ticker
        // copies it into the item once a second (Yingxia `tick`).
        // A stale run's reports — after a pause or a cancel — are
        // dropped by the run check.
        let report: (Int64, Int64?) -> Void = { [weak self] received, expected in
            guard let self, self.running[id]?.run == run else { return }
            self.running[id]?.meter.received = received
            self.running[id]?.meter.expected = expected
        }
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.transfer(item, report)
                // The transfer's file is the queue's temp file: the
                // store adopts it (a copy) in `onFinished`, so it is
                // deleted here whether the adoption worked or not.
                // An HLS result is the exception: its `fileURL` is
                // the song's folder, adopted in place by
                // `onFinished` (`media` set) — deleting it would
                // delete the saved song (1.0.79).
                defer { if result.media == nil { try? FileManager.default.removeItem(at: result.fileURL) } }
                guard self.running[id]?.run == run else { return }
                do {
                    try await self.onFinished(item, result)
                } catch {
                    if Task.isCancelled { return }
                    self.fail(id, run: run, error: error)
                    return
                }
                self.finish(id, run: run)
            } catch {
                // A cancelled transfer is a pause or a removal, not
                // a failure — Yingxia `start`
                // (`MusicDownloads.swift:439`).
                if Task.isCancelled || error is CancellationError { return }
                self.fail(id, run: run, error: error)
            }
        }
        running[id] = (run, task, meter)
        // A download just started running: the iOS app uses this
        // hook to keep downloads going in the background — Yingxia
        // `onStart` (`MusicDownloads.swift:64-65`, called at `:237`).
        onStart?()
    }

    /// Bytes already on disk for this item — the `.part` file for a
    /// file download, the files inside the folder for an HLS
    /// download — so a resumed transfer starts its meter where the
    /// last run stopped, as Yingxia `Transfer.begin`
    /// (`DownloadTransfer.swift:247-268`) resets the meter to what
    /// is on disk. Directories inside the folder contribute nothing.
    private func diskBytes(for id: String) -> Int64 {
        var total: Int64 = 0
        if let size = try? FileManager.default.attributesOfItem(atPath: partURL(for: id).path)[.size] as? NSNumber {
            total += size.int64Value
        }
        let folder = folderURL(for: id)
        if let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey]) {
            for case let file as URL in enumerator {
                guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey]),
                      values.isDirectory != true, let size = values.fileSize else { continue }
                total += Int64(size)
            }
        }
        return total
    }

    /// Drops a finished song from the queue — the store already
    /// holds it by now (`onFinished` ran first). The run check
    /// keeps a late finish from a superseded run out — Yingxia
    /// `finish` (`MusicDownloads.swift:494-506`).
    private func finish(_ id: String, run: UUID) {
        guard running[id]?.run == run else { return }
        tick()
        running[id] = nil
        pending.removeAll { $0.id == id }
        save(); schedule(); notifyChange()
    }

    /// Marks a song failed, with the failure text the row shows —
    /// Yingxia `start` (`MusicDownloads.swift:443`):
    /// `$0.failure = error.localizedDescription`.
    private func fail(_ id: String, run: UUID, error: Error) {
        guard running[id]?.run == run else { return }
        tick()
        running[id] = nil
        update(id) { $0.status = .failed; $0.failure = error.localizedDescription }
        save(); schedule(); notifyChange()
    }

    private func stop(_ id: String) {
        running[id]?.task.cancel()
        running[id] = nil
    }

    /// Copies the running meters into the items, and saves the
    /// index when it has been more than 5 seconds — Yingxia `tick`
    /// (`MusicDownloads.swift:518-536`).
    func tick() {
        for (id, entry) in running {
            let received = entry.meter.received
            let expected = entry.meter.expected
            update(id) { item in
                item.received = received
                if let expected { item.expected = expected }
            }
        }
        if Date().timeIntervalSince(savedAt) > 5 { save() }
    }

    private func update(_ id: String, _ change: (inout PendingDownload) -> Void) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        change(&pending[index])
    }

    private func notifyChange() { onPendingChange?() }

    // MARK: - Files

    /// The in-progress file for a download: the track id made
    /// file-safe (the same rule as `DownloadsStore.fileName`) plus
    /// `.part`. Not an audio extension, so the store's `refresh()`
    /// never lists it as an orphan. Pure, so `nonisolated` — the
    /// queue is `@MainActor`, but this touches no actor state.
    public nonisolated static func partURL(for trackID: String, in directory: URL) -> URL {
        directory.appendingPathComponent(stem(for: trackID) + ".part")
    }

    func partURL(for id: String) -> URL { Self.partURL(for: id, in: directory) }

    /// The folder an HLS song downloads into (1.0.79): the same
    /// safe stem as the `.part` file, without the suffix — the
    /// store records it as the song's `fileName`, so the folder
    /// name and the index entry agree. Pure, so `nonisolated`.
    public nonisolated static func folderURL(for trackID: String, in directory: URL) -> URL {
        directory.appendingPathComponent(stem(for: trackID))
    }

    func folderURL(for id: String) -> URL { Self.folderURL(for: id, in: directory) }

    /// A track id made file-safe: the same rule as
    /// `DownloadsStore.fileName`'s stem.
    private nonisolated static func stem(for trackID: String) -> String {
        let safe = trackID.map { ch -> Character in
            if ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == "." { return ch }
            return "_"
        }
        let stemmed = String(safe).trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        return stemmed.isEmpty ? "track" : stemmed
    }

    // MARK: - Persistence

    /// A download interrupted by a relaunch comes back queued; a
    /// finished song never appears here (it lives in the store).
    /// Yingxia `load` (`MusicDownloads.swift:341`): an active
    /// item goes back to queued, a completed one is kept only when
    /// its file is still there.
    private func load() {
        guard let data = try? Data(contentsOf: pendingURL),
              let decoded = try? JSONDecoder().decode([PendingDownload].self, from: data) else { return }
        pending = decoded.map { item in
            var item = item
            if item.isActive { item.status = .queued }
            return item
        }
    }

    private func save() {
        savedAt = Date()
        guard let data = try? JSONEncoder().encode(pending) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: pendingURL, options: .atomic)
    }
}
