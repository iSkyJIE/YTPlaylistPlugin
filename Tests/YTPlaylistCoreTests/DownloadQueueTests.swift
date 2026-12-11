import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import AlohaCore

// The downloads queue (1.0.76): two songs at a time, per-song
// progress, pause / resume / retry / cancel — Yingxia
// `MusicDownloadLibrary`'s queue half. The fake transfer never
// touches the network: it blocks on continuations the test releases,
// or answers from a per-song result table. These tests pin the new
// contract; there is no old queue to fail against.

@MainActor
final class DownloadQueueTests: XCTestCase {

    private struct FakeError: Error, LocalizedError {
        var errorDescription: String? { "Fake failure" }
    }

    /// A controllable transfer: blocks until the test releases it,
    /// answers from a result table, or reports progress on demand.
    private actor FakeTransfer {
        var started: [String] = []
        /// The byte count each started transfer saw — what the queue
        /// seeded from disk (1.0.80 resume: a resumed transfer
        /// starts at the part file's size).
        var startedReceived: [(id: String, received: Int64)] = []
        var finished: [String] = []
        private var continuations: [String: CheckedContinuation<DownloadTransferResult, Error>] = [:]
        private var reports: [String: (Int64, Int64?) -> Void] = [:]
        private var results: [String: Result<DownloadTransferResult, Error>] = [:]

        func transfer(_ item: PendingDownload, report: @escaping (Int64, Int64?) -> Void) async throws -> DownloadTransferResult {
            started.append(item.id)
            startedReceived.append((item.id, item.received))
            reports[item.id] = report
            if let result = results[item.id] { return try result.get() }
            // A cancelled transfer resumes with CancellationError
            // instead of leaking its continuation (the real
            // transfer ends the same way when its bytes loop is
            // cancelled).
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { cont in
                    continuations[item.id] = cont
                }
            } onCancel: {
                Task { await self.cancelContinuation(for: item.id) }
            }
        }

        func cancelContinuation(for id: String) {
            continuations.removeValue(forKey: id)?.resume(throwing: CancellationError())
        }

        func setResult(_ result: Result<DownloadTransferResult, Error>, for id: String) {
            results[id] = result
        }

        func release(_ id: String, with result: DownloadTransferResult) {
            continuations.removeValue(forKey: id)?.resume(returning: result)
        }

        func fail(_ id: String, with error: Error) {
            continuations.removeValue(forKey: id)?.resume(throwing: error)
        }

        func report(_ id: String, received: Int64, expected: Int64?) {
            reports[id]?(received, expected)
        }

        func noteFinished(_ id: String) {
            finished.append(id)
        }

        func startedIDs() -> [String] { started }
        func startedReceived(for id: String) -> [Int64] { startedReceived.filter { $0.id == id }.map(\.received) }
        func finishedIDs() -> [String] { finished }
        func startedCount() -> Int { started.count }
    }

    private func tempDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadQueueTests-\(UUID().uuidString)")
    }

    private func track(_ id: String) -> PlaylistTrack {
        PlaylistTrack(videoId: id, title: "Song \(id)", artist: "Artist",
                      durationSeconds: 180, source: .qq)
    }

    private func resultFile(_ name: String, bytes: [UInt8] = [1, 2, 3]) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadQueueTests-result-\(UUID().uuidString)-\(name)")
        try Data(bytes).write(to: url)
        return url
    }

    private func makeQueue(directory: URL, fake: FakeTransfer) -> DownloadQueue {
        DownloadQueue(directory: directory, transfer: { item, report in
            try await fake.transfer(item, report: report)
        }, onFinished: { item, _ in
            await fake.noteFinished(item.id)
        })
    }

    /// Polls until the condition holds (the queue starts transfers
    /// in tasks, so state lands a hop after the call).
    private func waitFor(_ condition: @escaping () async -> Bool, timeout: TimeInterval = 2) async {
        let deadline = Date().addingTimeInterval(timeout)
        while await condition() == false {
            if Date() > deadline { XCTFail("Timed out waiting for condition"); return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testEnqueueCreatesQueuedItem() async {
        let fake = FakeTransfer()
        let queue = makeQueue(directory: tempDirectory(), fake: fake)
        queue.enqueue(track("a"))
        XCTAssertEqual(queue.pending.count, 1)
        // A free slot starts the transfer at once (enqueue +
        // schedule are synchronous), so the first song is already
        // downloading; the queued state shows on the song past
        // the two slots.
        XCTAssertEqual(queue.pending.first?.status, .downloading)
        XCTAssertEqual(queue.pending.first?.fraction, 0)
        XCTAssertFalse(queue.isPaused)
        queue.enqueue(track("b"))
        queue.enqueue(track("c"))
        XCTAssertEqual(queue.pending.first { $0.id == "c" }?.status, .queued)
    }

    func testEnqueueDeduplicatesRunningItem() async {
        let fake = FakeTransfer()
        let queue = makeQueue(directory: tempDirectory(), fake: fake)
        queue.enqueue(track("a"))
        queue.enqueue(track("a"))
        await waitFor { await fake.startedCount() == 1 }
        XCTAssertEqual(queue.pending.count, 1)
        let started = await fake.startedIDs()
        XCTAssertEqual(started, ["a"])
    }

    func testTwoRunAtOnceThirdWaits() async {
        let fake = FakeTransfer()
        let queue = makeQueue(directory: tempDirectory(), fake: fake)
        queue.enqueue(track("a"))
        queue.enqueue(track("b"))
        queue.enqueue(track("c"))
        await waitFor { await fake.startedCount() == 2 }
        let started = await fake.startedIDs()
        XCTAssertEqual(started, ["a", "b"])
        XCTAssertEqual(queue.pending.first { $0.id == "c" }?.status, .queued)
        let file = try! resultFile("a.m4a")
        await fake.release("a", with: DownloadTransferResult(fileURL: file, mimeType: "audio/mp4"))
        await waitFor { await fake.startedCount() == 3 }
        let startedAfterRelease = await fake.startedIDs()
        XCTAssertEqual(startedAfterRelease, ["a", "b", "c"])
    }

    func testSuccessfulTransferLeavesQueueAndCallsOnFinished() async throws {
        let fake = FakeTransfer()
        let queue = makeQueue(directory: tempDirectory(), fake: fake)
        let file = try resultFile("a.m4a")
        await fake.setResult(.success(DownloadTransferResult(fileURL: file, mimeType: "audio/mp4")), for: "a")
        queue.enqueue(track("a"))
        await waitFor { queue.pending.isEmpty }
        let finished = await fake.finishedIDs()
        XCTAssertEqual(finished, ["a"])
        // The queue deletes the transfer's temp file after adoption.
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testSuccessfulTransferAdoptsIntoRealStore() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let fake = FakeTransfer()
        let queue = DownloadQueue(directory: directory, transfer: { item, report in
            try await fake.transfer(item, report: report)
        }, onFinished: { item, result in
            // (1.0.90) Mirrors the real finisher: the head is
            // sniffed once at finish time and the probe recorded.
            let data = (try? Data(contentsOf: result.fileURL)) ?? Data()
            let head = Data(data.prefix(65536))
            let ext = DownloadsStore.fileExtension(url: result.fileURL, mimeType: result.mimeType, head: head)
            let probe = DownloadProbe(container: MusicProber.sniff([UInt8](head)), isHLS: false, byteLength: Int64(data.count))
            _ = try await store.save(track: item.track, from: result.fileURL,
                                     fileExtension: ext, candidate: item.candidate, probe: probe)
        })
        let file = try resultFile("a.m4a", bytes: [1, 2, 3, 4])
        await fake.setResult(.success(DownloadTransferResult(fileURL: file, mimeType: "audio/mp4")), for: "a")
        queue.enqueue(track("a"))
        await waitFor { queue.pending.isEmpty }
        XCTAssertEqual(store.tracks.count, 1)
        XCTAssertEqual(store.tracks.first?.title, "Song a")
        XCTAssertEqual(store.tracks.first?.size, 4)
        XCTAssertEqual(store.tracks.first?.fileName, "a.m4a")
    }

    func testFailedTransferMarksFailedWithMessage() async {
        let fake = FakeTransfer()
        let queue = makeQueue(directory: tempDirectory(), fake: fake)
        await fake.setResult(.failure(FakeError()), for: "a")
        queue.enqueue(track("a"))
        await waitFor { queue.pending.first?.status == .failed }
        XCTAssertEqual(queue.pending.first?.failure, "Fake failure")
        XCTAssertEqual(queue.pending.count, 1)
        let finished = await fake.finishedIDs()
        XCTAssertTrue(finished.isEmpty)
    }

    func testRetryFailedRequeues() async throws {
        let fake = FakeTransfer()
        let queue = makeQueue(directory: tempDirectory(), fake: fake)
        await fake.setResult(.failure(FakeError()), for: "a")
        queue.enqueue(track("a"))
        await waitFor { queue.pending.first?.status == .failed }
        let file = try resultFile("a.m4a")
        await fake.setResult(.success(DownloadTransferResult(fileURL: file, mimeType: "audio/mp4")), for: "a")
        queue.retry("a")
        // The retry clears the failure and restarts the song at
        // once (a free slot starts it synchronously), so it is
        // downloading, not sitting queued.
        XCTAssertNil(queue.pending.first?.failure)
        XCTAssertEqual(queue.pending.first?.status, .downloading)
        await waitFor { queue.pending.isEmpty }
        let finished = await fake.finishedIDs()
        XCTAssertEqual(finished, ["a"])
    }

    func testRetryAllRetriesOnlyFailed() async throws {
        let fake = FakeTransfer()
        let queue = makeQueue(directory: tempDirectory(), fake: fake)
        await fake.setResult(.failure(FakeError()), for: "a")
        await fake.setResult(.success(DownloadTransferResult(fileURL: try resultFile("b.m4a"), mimeType: "audio/mp4")), for: "b")
        await fake.setResult(.failure(FakeError()), for: "c")
        queue.enqueue(track("a"))
        queue.enqueue(track("b"))
        queue.enqueue(track("c"))
        await waitFor { queue.pending.filter { $0.status == .failed }.count == 2 }
        await fake.setResult(.success(DownloadTransferResult(fileURL: try resultFile("a.m4a"), mimeType: "audio/mp4")), for: "a")
        await fake.setResult(.success(DownloadTransferResult(fileURL: try resultFile("c.m4a"), mimeType: "audio/mp4")), for: "c")
        queue.retryFailed()
        await waitFor { queue.pending.isEmpty }
        let finished = await fake.finishedIDs()
        XCTAssertEqual(Set(finished), ["a", "b", "c"])
    }

    func testPauseAllPausesRunningAndQueued() async {
        let fake = FakeTransfer()
        let queue = makeQueue(directory: tempDirectory(), fake: fake)
        queue.enqueue(track("a"))
        queue.enqueue(track("b"))
        queue.enqueue(track("c"))
        await waitFor { await fake.startedCount() == 2 }
        queue.pauseAll()
        XCTAssertTrue(queue.pending.allSatisfy { $0.status == .paused })
        XCTAssertTrue(queue.isPaused)
        // The cancelled transfers never fail their items.
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(queue.pending.allSatisfy { $0.status == .paused })
        // Resume re-queues all three: the two free slots start at
        // once, the third waits queued. Nothing was on disk, so
        // they start from byte 0.
        queue.resumeAll()
        XCTAssertEqual(queue.pending.first { $0.id == "a" }?.status, .downloading)
        XCTAssertEqual(queue.pending.first { $0.id == "b" }?.status, .downloading)
        XCTAssertEqual(queue.pending.first { $0.id == "c" }?.status, .queued)
        XCTAssertFalse(queue.isPaused)
        await waitFor { await fake.startedCount() == 4 }
    }

    func testRemoveCancelsRunningItemAndDeletesPartFile() async {
        let directory = tempDirectory()
        let fake = FakeTransfer()
        let queue = makeQueue(directory: directory, fake: fake)
        queue.enqueue(track("a"))
        queue.enqueue(track("b"))
        queue.enqueue(track("c"))
        await waitFor { await fake.startedCount() == 2 }
        let started = await fake.startedIDs()
        XCTAssertEqual(started, ["a", "b"])
        // A partial file left behind by the transfer.
        let part = DownloadQueue.partURL(for: "a", in: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data([9, 9]).write(to: part)
        queue.remove(["a"])
        XCTAssertEqual(queue.pending.map(\.id), ["b", "c"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.path))
        // The freed slot starts the queued song.
        await waitFor { await fake.startedCount() == 3 }
        let startedAfterRemove = await fake.startedIDs()
        XCTAssertEqual(startedAfterRemove, ["a", "b", "c"])
    }

    func testTickCopiesMeterIntoItem() async {
        let fake = FakeTransfer()
        let queue = makeQueue(directory: tempDirectory(), fake: fake)
        queue.enqueue(track("a"))
        await waitFor { await fake.startedCount() == 1 }
        await fake.report("a", received: 500, expected: 1000)
        queue.tick()
        XCTAssertEqual(queue.pending.first?.received, 500)
        XCTAssertEqual(queue.pending.first?.expected, 1000)
        XCTAssertEqual(queue.pending.first?.fraction, 0.5)
    }

    func testInterruptedDownloadComesBackQueued() async throws {
        let directory = tempDirectory()
        let fake1 = FakeTransfer()
        let queue1 = makeQueue(directory: directory, fake: fake1)
        queue1.enqueue(track("a"))
        await waitFor { await fake1.started.count == 1 }
        XCTAssertEqual(queue1.pending.first?.status, .downloading)
        // A relaunch: the in-progress item is queued again, not
        // failed, and the new queue picks it up.
        let fake2 = FakeTransfer()
        let file = try resultFile("a.m4a")
        await fake2.setResult(.success(DownloadTransferResult(fileURL: file, mimeType: "audio/mp4")), for: "a")
        let queue2 = makeQueue(directory: directory, fake: fake2)
        await waitFor { queue2.pending.isEmpty }
        let finished = await fake2.finishedIDs()
        XCTAssertEqual(finished, ["a"])
    }

    func testPausedItemSurvivesReload() async {
        let directory = tempDirectory()
        let fake1 = FakeTransfer()
        let queue1 = makeQueue(directory: directory, fake: fake1)
        queue1.enqueue(track("a"))
        await waitFor { await fake1.started.count == 1 }
        queue1.pauseAll()
        XCTAssertEqual(queue1.pending.first?.status, .paused)
        // A relaunch: the paused item stays paused and is not
        // started on its own.
        let fake2 = FakeTransfer()
        let queue2 = makeQueue(directory: directory, fake: fake2)
        XCTAssertEqual(queue2.pending.first?.status, .paused)
        try? await Task.sleep(for: .milliseconds(100))
        let started = await fake2.startedIDs()
        XCTAssertTrue(started.isEmpty)
    }

    func testIsPausedNeedsNoQueuedOrActive() async {
        let fake = FakeTransfer()
        let queue = makeQueue(directory: tempDirectory(), fake: fake)
        queue.enqueue(track("a"))
        queue.pauseAll()
        XCTAssertTrue(queue.isPaused)
        queue.enqueue(track("b"))
        XCTAssertFalse(queue.isPaused)
        queue.remove(["b"])
        XCTAssertTrue(queue.isPaused)
    }

    // MARK: - 1.0.79 HLS results

    // An HLS transfer hands back the song's folder (`media` set),
    // not a temp file — the queue keeps it, and removing the song
    // removes the folder. These pin the new contract (they build
    // an HLS result, so old code does not compile); they are not
    // old-code-fails / new-code-passes runtime regressions.

    /// A finished HLS folder, as the transfer leaves it.
    private func hlsFolder(_ id: String, in directory: URL) throws -> URL {
        let folder = DownloadQueue.folderURL(for: id, in: directory)
        let parts = folder.appendingPathComponent("parts", isDirectory: true)
        try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
        try Data("#EXTM3U\n".utf8).write(to: folder.appendingPathComponent("index.m3u8"))
        try Data([0x47]).write(to: parts.appendingPathComponent("00000.ts"))
        return folder
    }

    func testHLSResultKeepsFolder() async throws {
        let directory = tempDirectory()
        let fake = FakeTransfer()
        let queue = makeQueue(directory: directory, fake: fake)
        let folder = try hlsFolder("a", in: directory)
        await fake.setResult(.success(DownloadTransferResult(
            fileURL: folder, mimeType: nil, media: "index.m3u8")), for: "a")
        queue.enqueue(track("a"))
        await waitFor { queue.pending.isEmpty }
        let finished = await fake.finishedIDs()
        XCTAssertEqual(finished, ["a"])
        // The queue's temp-file cleanup must NOT delete the folder:
        // it is the saved song now.
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("index.m3u8").path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("parts/00000.ts").path))
    }

    func testRemoveDeletesHLSFolder() async throws {
        let directory = tempDirectory()
        let fake = FakeTransfer()
        let queue = makeQueue(directory: directory, fake: fake)
        let folder = try hlsFolder("a", in: directory)
        queue.enqueue(track("a"))
        await waitFor { await fake.startedCount() == 1 }
        queue.remove(["a"])
        XCTAssertTrue(queue.pending.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        // The cancelled transfer never fails its item.
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(queue.pending.isEmpty)
    }

    func testPauseAllKeepsHLSFolder() async throws {
        let directory = tempDirectory()
        let fake = FakeTransfer()
        let queue = makeQueue(directory: directory, fake: fake)
        let folder = try hlsFolder("a", in: directory)
        queue.enqueue(track("a"))
        await waitFor { await fake.startedCount() == 1 }
        queue.pauseAll()
        XCTAssertEqual(queue.pending.first?.status, .paused)
        // Pause keeps the partial download (1.0.80): the folder and
        // its parts stay, so a resume fetches only what is missing.
        // This replaces the 1.0.76 test that asserted the folder was
        // deleted — that was the old restart behavior, removed here
        // by design. Only cancelling (`remove`) deletes the folder.
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("parts/00000.ts").path))
        // Resume re-starts the transfer, which sees the folder's
        // bytes as already down: "#EXTM3U\n" (8) + one segment (1).
        // Both starts see 9: the folder existed before the first
        // start too, so the first run already seeds from disk.
        queue.resumeAll()
        await waitFor { await fake.startedCount() == 2 }
        let received = await fake.startedReceived(for: "a")
        XCTAssertEqual(received, [9, 9])
    }

    // MARK: - 1.0.80 resume / renewal / background

    // Pause keeps the partial file and resume continues from it;
    // suspend/wake stop and restart running downloads without
    // failing them; `onStart` fires when a download starts; the
    // resolved address and the HLS playlist survive a relaunch.
    // These pin the new contract (they call new queue APIs, so old
    // code does not compile) — except `testPauseKeepsPartFile...`,
    // which fails on the old code: pause deleted the part file.

    func testPauseKeepsPartFileAndResumeContinuesFromIt() async throws {
        let directory = tempDirectory()
        let fake = FakeTransfer()
        let queue = makeQueue(directory: directory, fake: fake)
        queue.enqueue(track("a"))
        await waitFor { await fake.startedCount() == 1 }
        // A partial file left behind by the transfer: 100 bytes down.
        let part = DownloadQueue.partURL(for: "a", in: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 0, count: 100).write(to: part)
        queue.pauseAll()
        XCTAssertEqual(queue.pending.first?.status, .paused)
        // Pause keeps the partial file (1.0.80): on 1.0.76 it was
        // deleted, so the resumed transfer started at byte 0.
        XCTAssertTrue(FileManager.default.fileExists(atPath: part.path))
        queue.resumeAll()
        await waitFor { await fake.startedCount() == 2 }
        let received = await fake.startedReceived(for: "a")
        XCTAssertEqual(received, [0, 100])
    }

    func testSuspendQueuesRunningAndWakeRestarts() async {
        let fake = FakeTransfer()
        let queue = makeQueue(directory: tempDirectory(), fake: fake)
        queue.enqueue(track("a"))
        await waitFor { await fake.startedCount() == 1 }
        queue.suspend()
        XCTAssertEqual(queue.pending.first?.status, .queued)
        // The cancelled transfer never fails its item, and nothing
        // restarts on its own: only `wake()` does.
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(queue.pending.first?.status, .queued)
        let started = await fake.startedCount()
        XCTAssertEqual(started, 1)
        queue.wake()
        await waitFor { await fake.startedCount() == 2 }
    }

    func testOnStartCalledWhenDownloadStarts() async {
        let fake = FakeTransfer()
        let queue = makeQueue(directory: tempDirectory(), fake: fake)
        let counter = OnStartCounter()
        queue.onStart = { counter.value += 1 }
        queue.enqueue(track("a"))
        await waitFor { await fake.startedCount() == 1 }
        XCTAssertEqual(counter.value, 1)
        // A second song starts its own run — `onStart` fires per start.
        queue.enqueue(track("b"))
        await waitFor { await fake.startedCount() == 2 }
        XCTAssertEqual(counter.value, 2)
    }

    func testSourceAndHLSPlaylistPersistAcrossRelaunch() async {
        let directory = tempDirectory()
        let fake = FakeTransfer()
        var queue: DownloadQueue? = makeQueue(directory: directory, fake: fake)
        queue?.enqueue(track("a"))
        await waitFor { await fake.startedCount() == 1 }
        let ref = DownloadSourceRef(
            url: "https://example.invalid/audio.m4a",
            headers: ["Range": "bytes=0-"], isHLS: false)
        queue?.setSource(ref, for: "a")
        queue?.setHLSPlaylist("#EXTM3U\n#EXT-X-VERSION:3\n", for: "a")
        // Pause first so the running transfer ends cleanly; the
        // source and playlist stay on the paused item.
        queue?.pauseAll()
        queue = nil
        let queue2 = makeQueue(directory: directory, fake: fake)
        let reloaded = queue2.item(id: "a")
        XCTAssertEqual(reloaded?.source, ref)
        XCTAssertEqual(reloaded?.hlsPlaylist, "#EXTM3U\n#EXT-X-VERSION:3\n")
        XCTAssertEqual(reloaded?.status, .paused)
    }
    func testSetProbePersistsAcrossRelaunch() async {
        let directory = tempDirectory()
        let fake = FakeTransfer()
        var queue: DownloadQueue? = makeQueue(directory: directory, fake: fake)
        queue?.enqueue(track("a"))
        await waitFor { await fake.startedCount() == 1 }
        let probe = MusicProbeResult(
            format: MusicAudioFormat(codec: .flac, sampleRate: 44100, bitDepth: 16),
            duration: 200, completeness: .complete, evidence: [.header])
        queue?.setProbe(probe, for: "a")
        XCTAssertEqual(queue?.item(id: "a")?.probe, probe)
        queue?.pauseAll()
        queue = nil
        let queue2 = makeQueue(directory: directory, fake: fake)
        XCTAssertEqual(queue2.item(id: "a")?.probe, probe)
    }

}

/// A plain box for `onStart` counts — the queue calls `onStart` on
/// the main actor, and the test reads it there too.
private final class OnStartCounter {
    var value = 0
}

