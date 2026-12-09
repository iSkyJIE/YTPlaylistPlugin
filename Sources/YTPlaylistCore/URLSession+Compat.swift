import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - URLSession compatibility
//
// The async `URLSession.data(for:)` / `data(from:)` convenience methods do
// not exist in swift-corelibs-foundation on Linux, so the core uses this
// small wrapper everywhere instead of the async convenience methods. The
// callback-based `dataTask(with:completionHandler:)` exists on both Apple
// platforms and Linux. Same behaviour, same errors.

extension URLSession {
    /// Fetch a request, returning (Data, URLResponse). Equivalent to the
    /// async `data(for:)` method where that method exists.
    ///
    /// Cancellation (1.0.70): the data task is cancelled when the
    /// awaiting task is cancelled. Without this, a cancelled
    /// parallel wave (1.0.68's first-wins `cancelAll`) waited for
    /// the request's own timeout before the group could exit, so
    /// every song waited for the slowest route. The task is
    /// created inside the continuation closure, so the handler
    /// reaches it through a box — the handler may fire before the
    /// task exists (an already-cancelled task), so the box buffers
    /// the cancel and applies it when the task is set. The task is
    /// resumed before it is stored, so a cancel that lands in
    /// between still aborts a running task (whose completion
    /// handler then resumes the continuation with the error).
    func fetchData(for request: URLRequest) async throws -> (Data, URLResponse) {
        final class TaskBox: @unchecked Sendable {
            let gate = NSLock()
            var task: URLSessionTask?
            var cancelled = false
            func setTask(_ task: URLSessionTask) {
                gate.lock()
                self.task = task
                let wasCancelled = cancelled
                gate.unlock()
                if wasCancelled { task.cancel() }
            }
            func cancel() {
                gate.lock()
                cancelled = true
                let task = self.task
                gate.unlock()
                task?.cancel()
            }
        }
        let box = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = dataTask(with: request) { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let data, let response else {
                        continuation.resume(throwing: PlaylistError.networkFailure("No response"))
                        return
                    }
                    continuation.resume(returning: (data, response))
                }
                task.resume()
                box.setTask(task)
            }
        } onCancel: {
            box.cancel()
        }
    }

    /// Fetch a URL, returning (Data, URLResponse). Equivalent to the async
    /// `data(from:)` method where that method exists.
    func fetchData(from url: URL) async throws -> (Data, URLResponse) {
        try await fetchData(for: URLRequest(url: url))
    }
}
