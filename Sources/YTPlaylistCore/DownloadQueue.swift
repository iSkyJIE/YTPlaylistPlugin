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
// Resume is a restart, not a continuation (1.0.76): pausing stops
// the transfer and drops the partial file, and resuming re-queues
// the song from byte 0. Yingxia continues from where it stopped
// (`Transfer` resume, `MusicDownloads.swift:364-392`); byte-range
// resume is audit item 8, a later version — this version does not
// pretend otherwise.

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

/// One song on its way to the cache — Yingxia `MusicDownload`
/// (`Sources/TVCore/MusicDownloads.swift:11-62`), pending half only:
/// no `completed` status, no saved file, no lyrics or cover (those
/// are audit item 9, a later version).
public struct PendingDownload: Identifiable, Codable, Hashable, Sendable {

    /// Yingxia `DownloadItem.Status`
    /// (`MusicDownloads.swift:17`, shared with the episode queue):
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
    /// (`MusicDownloads.swift:94`).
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
    /// `MusicDownloadLibrary.pauseAll` (`MusicDownloads.swift:312-324`).
    /// The partial file is dropped: resume restarts the song from
    /// byte 0 (see the file header — byte-range resume is audit
    /// item 8, not this version). An HLS song's folder goes with
    /// it: its parts are the partial download.
    public func pauseAll() {
        for item in pending where item.status == .queued || item.isActive {
            stop(item.id)
            try? FileManager.default.removeItem(at: partURL(for: item.id))
            try? FileManager.default.removeItem(at: folderURL(for: item.id))
            update(item.id) { $0.status = .paused }
        }
        save(); schedule(); notifyChange()
    }

    /// Puts paused songs back in the queue; they start again from
    /// the beginning — Yingxia `MusicDownloadLibrary.resumeAll`
    /// (`MusicDownloads.swift:340-346`). (Yingxia continues from
    /// where they stopped; Aloha restarts — see the file header.)
    public func resumeAll() {
        for item in pending where item.status == .paused {
            update(item.id) { $0.status = .queued }
        }
        save(); schedule(); notifyChange()
    }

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
        guard let item = item(id: id) else { return }
        let run = UUID(), meter = DownloadMeter()
        update(id) { $0.status = .downloading; $0.failure = nil }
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
    /// Yingxia `load` (`MusicDownloads.swift:674-692`): an active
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
