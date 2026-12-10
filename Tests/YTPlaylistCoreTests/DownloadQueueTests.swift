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
        var finished: [String] = []
        private var continuations: [String: CheckedContinuation<DownloadTransferResult, Error>] = [:]
        private var reports: [String: (Int64, Int64?) -> Void] = [:]
        private var results: [String: Result<DownloadTransferResult, Error>] = [:]

        func transfer(_ item: PendingDownload, report: @escaping (Int64, Int64?) -> Void) async throws -> DownloadTransferResult {
            started.append(item.id)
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
            _ = try await store.save(track: item.track, from: result.fileURL,
                                     fileExtension: DownloadsStore.fileExtension(forMimeType: result.mimeType))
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
        // Resume re-queues all three from the start: the two free
        // slots start at once, the third waits queued.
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

    func testPauseAllDeletesHLSFolder() async throws {
        let directory = tempDirectory()
        let fake = FakeTransfer()
        let queue = makeQueue(directory: directory, fake: fake)
        let folder = try hlsFolder("a", in: directory)
        queue.enqueue(track("a"))
        await waitFor { await fake.startedCount() == 1 }
        queue.pauseAll()
        XCTAssertEqual(queue.pending.first?.status, .paused)
        // Pause drops the partial download: the folder goes, so a
        // resume restarts the song from byte 0 (the 1.0.76 rule).
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }
}
