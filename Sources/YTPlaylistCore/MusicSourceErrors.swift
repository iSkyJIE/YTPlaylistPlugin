import Foundation

// MARK: - Source errors (Yingxia `MusicProviderError`)
//
// What can go wrong resolving a sourced track (search catalog or
// audio channel). The cases and their meaning follow Yingxia's
// provider-error taxonomy; the code here is written fresh. Only
// `countsAgainstChannel` errors are a channel's own fault (they feed
// the health/budget logic in Phase 3); a song a channel simply lacks,
// the user cancelling, or the device being offline never count.

public enum SourceError: Error, LocalizedError, Equatable, Sendable {
    /// The channel has no audio for this song (or the catalog has no
    /// such song). The resolver moves on to the next channel.
    case noResource
    /// The service is rate-limiting; `until` is when it may be asked
    /// again, when known.
    case rateLimited(until: Date?)
    /// The upstream service flagged the request (risk control on the
    /// provider's account); retrying soon will not help.
    case upstreamRisk
    /// A key is missing or rejected (HYW without its key).
    case authRequired
    /// The request timed out.
    case timeout
    /// The service answered, but not in a shape the parser knows
    /// (includes non-2xx HTTP, carried in `detail`).
    case invalidResponse(String)
    /// The request itself failed (no connection, DNS, TLS).
    case network(String)
    /// The work was cancelled.
    case cancelled
    /// No channel was available to ask at all (all disabled, or the
    /// subscription listing is empty).
    case noChannels
    /// Channels were asked and none could play the song — the LX
    /// Music sources had nothing for it (Yingxia
    /// `NoSourceCouldPlay`, `Sources/TVCore/MusicDownloads.swift:242-262`,
    /// #5175). Distinct from `.noChannels`: there *were* channels
    /// to ask, they just had nothing. Thrown by the download
    /// resolve (1.0.100), not by the resolver itself.
    case noSourceCouldPlay
    /// The stream's audio, read by the prober, is clearly shorter
    /// than the recording: a 30 or 60 second sample (Yingxia
    /// `MusicProviderError.preview`). Loses to a complete stream;
    /// never wins (audit Area 7 G2, 1.0.103).
    case preview(Double)
    /// The address plays a different recording of the same song
    /// (Yingxia `MusicProviderError.differentRecording`).
    case differentRecording(Double)
    /// Nothing at this quality is lossless, and the selection
    /// asked for lossless only (Yingxia
    /// `MusicProviderError.notLossless`).
    case notLossless
    /// The audio's format could not be read, or no player can
    /// play it (Yingxia `MusicProviderError.unsupportedFormat`).
    case unsupportedFormat(String)

    /// Whether this failure is the channel's own fault and should
    /// count against its health (Phase 3 cooling). A missing song,
    /// a cancellation, or the device being offline never counts.
    public var countsAgainstChannel: Bool {
        switch self {
        case .rateLimited, .upstreamRisk, .authRequired, .timeout, .invalidResponse:
            return true
        case .noResource, .network, .cancelled, .noChannels, .noSourceCouldPlay,
             .preview, .differentRecording, .notLossless, .unsupportedFormat:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .noResource: return "No audio for this song from this source"
        case .rateLimited(let until):
            if let until { return "Rate limited until \(until)" }
            return "Rate limited"
        case .upstreamRisk: return "Upstream risk control"
        case .authRequired: return "A key is required for this source"
        case .timeout: return "Request timed out"
        case .invalidResponse(let detail): return "Unexpected response: \(detail)"
        case .network(let detail): return "Network failure: \(detail)"
        case .cancelled: return "Cancelled"
        case .noChannels: return "No music source is available"
        case .noSourceCouldPlay: return "No LX Music source could play it."
        case .preview: return "Only a preview of this song is available"
        case .differentRecording: return "A different recording of this song"
        case .notLossless: return "No lossless audio for this song"
        case .unsupportedFormat(let detail): return "Unsupported audio format: \(detail)"
        }
    }

    /// Localization key used by the plugin UI (`source.error.*`).
    public var localizationKey: String {
        switch self {
        case .noResource: return "source.error.noResource"
        case .rateLimited: return "source.error.rateLimited"
        case .upstreamRisk: return "source.error.upstreamRisk"
        case .authRequired: return "source.error.authRequired"
        case .timeout: return "source.error.timeout"
        case .invalidResponse: return "source.error.invalidResponse"
        case .network: return "source.error.network"
        case .cancelled: return "source.error.cancelled"
        case .noChannels: return "source.error.noChannels"
        case .noSourceCouldPlay: return "source.error.noSourceCouldPlay"
        case .preview: return "source.error.preview"
        case .differentRecording: return "source.error.differentRecording"
        case .notLossless: return "source.error.notLossless"
        case .unsupportedFormat: return "source.error.unsupportedFormat"
        }
    }
}

// MARK: - JSON helpers (shared by the catalog and channel parsers)
//
// The core parses API JSON with JSONSerialization (as InnerTubeClient
// does), so these small accessors keep the parsers readable. Values
// arrive as either strings or numbers depending on the service, so
// `string` accepts both.

extension Dictionary where Key == String, Value == Any {
    /// String value, or a number rendered as a string (song IDs arrive
    /// as either, depending on the service).
    public func jsonString(_ key: String) -> String? {
        switch self[key] {
        case let text as String: return text
        case let number as NSNumber: return number.stringValue
        default: return nil
        }
    }

    public func jsonInt(_ key: String) -> Int? {
        switch self[key] {
        case let number as NSNumber: return number.intValue
        case let text as String: return Int(text)
        default: return nil
        }
    }

    public func jsonDouble(_ key: String) -> Double? {
        switch self[key] {
        case let number as NSNumber: return number.doubleValue
        case let text as String: return Double(text)
        default: return nil
        }
    }

    public func jsonDict(_ key: String) -> [String: Any]? {
        self[key] as? [String: Any]
    }

    public func jsonArray(_ key: String) -> [[String: Any]]? {
        self[key] as? [[String: Any]]
    }
}

/// Strip HTML tags (`<em>` highlights and friends) from a title.
/// Small and allocation-light: scan once, drop `<...>` runs.
public func plainText(_ text: String) -> String {
    var out = ""
    out.reserveCapacity(text.count)
    var inTag = false
    for ch in text {
        if ch == "<" { inTag = true; continue }
        if ch == ">" { inTag = false; continue }
        if !inTag { out.append(ch) }
    }
    return out
}
