import Foundation

// MARK: - Download resume decisions (Yingxia `Transfer`, byte-range half)
//
// What a ranged fetch answered, and what the transfer does about it.
// Ported from Yingxia's `Transfer.get` / `Receiver.accept`
// (`Sources/TVCore/DownloadTransfer.swift:362-404`): a file is fetched
// in ranges, and a stopped download reads its plan back and fetches
// only what is missing (`TransferPlan`, `:3-4` — "saved beside it as
// `plan.json`: a stopped download reads it back and fetches only what
// is missing"). Aloha fetches one sequential range instead of
// Yingxia's 4 MB chunks on 4 connections (`:98`, `:100`) — the same
// resume semantics, one range; the `.part` file on disk is the plan,
// its size the resume point, and the resolved address is stored in
// the queue item (`DownloadSourceRef`) instead of `plan.json`.
//
// This file is pure logic, so the Linux tests drive it directly;
// the actual fetching lives in the plugin target (`PlayerViewModel`),
// which SwiftPM cannot build.

/// What a ranged fetch answered, and what the transfer does about it.
public enum DownloadRangeDecision: Equatable, Sendable {
    /// Fetch the rest: the server answered the range (206), or the
    /// plain request answered whole (200 with no range asked).
    case proceed
    /// Start the file over: the server ignored the range (a 200 to a
    /// range request), or the range is no longer satisfiable (416) —
    /// Yingxia `TransferError.rangeLost`
    /// (`DownloadTransfer.swift:80`: "The server stopped allowing
    /// caching to resume. Retry to start again.").
    case restart
    /// The link expired: resolve the track again and try the new
    /// address — Yingxia `TransferError.expired` (`:63`).
    case expired(Int)
    /// Any other HTTP failure.
    case http(Int)

    /// The statuses that mean the link expired — Yingxia `expired`
    /// (`DownloadTransfer.swift:63`, `:400`): "links from most
    /// sources expire, so the episode is resolved again." The one
    /// list; `PlaylistError.isExpiredLink` reads it too.
    public static let expiredStatuses: Set<Int> = [401, 403, 404, 410]

    /// Decide from a response status — Yingxia `Receiver.accept`
    /// (`DownloadTransfer.swift:388-404`): 206 continues the range;
    /// a 200 to a range request cannot be resumed (`rangeLost`);
    /// 401/403/404/410 is `expired`; anything else is `http`.
    /// A 416 to a range request restarts from the beginning (the
    /// part on disk is for a file the server no longer serves at
    /// that offset); a 416 to a plain request is just an HTTP
    /// failure, since nothing was asked to resume.
    public static func decide(statusCode: Int, requestedRange: Bool) -> DownloadRangeDecision {
        switch statusCode {
        case 206:
            return .proceed
        case 401, 403, 404, 410:
            return .expired(statusCode)
        case 416:
            return requestedRange ? .restart : .http(statusCode)
        case 200..<300:
            return requestedRange ? .restart : .proceed
        default:
            return .http(statusCode)
        }
    }

    /// The full length from `Content-Range: bytes <start>-<end>/<total>`
    /// — Yingxia `Transfer.total` (`DownloadTransfer.swift:465`).
    public static func total(fromContentRange value: String?) -> Int64? {
        guard let value, let last = value.split(separator: "/").last else { return nil }
        return Int64(last)
    }

    /// The range start from `Content-Range: bytes <start>-<end>/<total>`,
    /// so the transfer can check the server resumed where the part
    /// file ends. Nil for `bytes */<total>` and anything unparsable.
    public static func start(fromContentRange value: String?) -> Int64? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("bytes ") else { return nil }
        let rest = trimmed.dropFirst("bytes ".count)
        guard let dash = rest.firstIndex(of: "-") else { return nil }
        return Int64(rest[..<dash])
    }
}
