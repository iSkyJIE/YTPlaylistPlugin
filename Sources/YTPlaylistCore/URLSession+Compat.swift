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
    func fetchData(for request: URLRequest) async throws -> (Data, URLResponse) {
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
        }
    }

    /// Fetch a URL, returning (Data, URLResponse). Equivalent to the async
    /// `data(from:)` method where that method exists.
    func fetchData(from url: URL) async throws -> (Data, URLResponse) {
        try await fetchData(for: URLRequest(url: url))
    }
}
