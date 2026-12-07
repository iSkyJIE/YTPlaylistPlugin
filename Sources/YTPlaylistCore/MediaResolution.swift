import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Media resolution (HLS-first audio + video)
//
// One player call returns everything a track needs: the audio source,
// a progressive audio URL for the video composition, a video URL, and
// the true length. The audio source is HLS-first by design:
//
//   * The player response carries an HLS master playlist URL
//     (`streamingData.hlsManifestUrl`). Its default audio media
//     playlist is the audio source: AVPlayer handles HLS natively and
//     reports the correct duration.
//   * The progressive itag-140 DASH file is only the fallback. Those
//     files often have an empty `stts` atom, so AVPlayer reports about
//     twice the real duration and plays silence in the second half
//     (FreeTube iOS, CLAUDE.md §7; Spotube reports the same doubling
//     for fragmented MP4 on AVPlayer). When the fallback wins, the
//     player layer clamps the timeline to the known true duration
//     (see PlaybackTimeline) instead of trusting the item.
//   * Video is a separate adaptive format (itag 134/135/136, video
//     only). There is no muxed progressive format in these responses
//     (the `formats` array is empty), so video + audio are combined
//     in an AVMutableComposition at expand time, never by picking a
//     single URL.
//
// The HLS / progressive URLs are signed and expire in ~6 hours and
// are bound to the resolving IP: they are resolved fresh at play time
// and held only in memory, never persisted (same rule as the audio
// URLs always had).

/// Which audio the player actually plays for one video.
public enum AudioSource: Sendable {
    /// An HLS audio media playlist (the default audio rendition of the
    /// HLS master). AVPlayer plays it natively with the true duration.
    case hls(URL)
    /// A progressive DASH audio file (itag 140 AAC first, 139 fallback).
    /// Only used when the HLS master is missing or unreadable; the
    /// player layer clamps its timeline (see PlaybackTimeline).
    case progressive(URL, itag: Int)

    public var url: URL {
        switch self {
        case .hls(let url): return url
        case .progressive(let url, _): return url
        }
    }

    public var isHLS: Bool {
        if case .hls = self { return true }
        return false
    }

    /// Short label for the play log ("HLS" / "itag 140").
    public var label: String {
        switch self {
        case .hls: return "HLS"
        case .progressive(_, let itag): return "itag \(itag)"
        }
    }
}

/// Everything one player call resolves for a video: audio source,
/// progressive audio URL (for the video composition — an HLS playlist
/// cannot go into a composition), video URL, and the true length from
/// `videoDetails.lengthSeconds`.
public struct ResolvedMedia: Sendable {
    public let audio: AudioSource
    public let progressiveAudioURL: URL?
    public let videoURL: URL?
    public let trueDurationSeconds: Double?

    public init(audio: AudioSource, progressiveAudioURL: URL?, videoURL: URL?, trueDurationSeconds: Double?) {
        self.audio = audio
        self.progressiveAudioURL = progressiveAudioURL
        self.videoURL = videoURL
        self.trueDurationSeconds = trueDurationSeconds
    }
}

extension InnerTubeClient {

    // MARK: - HLS master parsing (pure, covered by tests)

    /// Pick the default audio media playlist out of an HLS master
    /// playlist (`#EXTM3U` text), resolved against the master URL.
    ///
    /// YouTube's master lists two audio renditions (HE-AAC ~50 kbps
    /// and LC-AAC ~131 kbps, the itag-139 / itag-140 equivalents),
    /// both marked DEFAULT=YES. Prefer the DEFAULT=YES rendition
    /// with the highest itag number in its URI (the LC-AAC one);
    /// then any DEFAULT=YES audio line; then the first audio line.
    /// Returns `nil` when the master has no audio rendition at all.
    static func parseHLSMaster(_ text: String, baseURL: URL) -> URL? {
        var candidates: [(uri: String, isDefault: Bool, itag: Int)] = []
        for line in text.components(separatedBy: .newlines) {
            guard line.hasPrefix("#EXT-X-MEDIA:") else { continue }
            let attrs = parseHLSAttributes(String(line.dropFirst("#EXT-X-MEDIA:".count)))
            guard attrs["TYPE"] == "AUDIO",
                  let uri = attrs["URI"], !uri.isEmpty else { continue }
            candidates.append((uri, attrs["DEFAULT"] == "YES", itagNumber(in: uri) ?? 0))
        }
        let pick = candidates.filter { $0.isDefault }.max(by: { $0.itag < $1.itag }) ?? candidates.first
        guard let uri = pick?.uri else { return nil }
        return URL(string: uri, relativeTo: baseURL)?.absoluteURL ?? URL(string: uri)
    }

    /// `KEY=VALUE` pairs of one HLS tag line, splitting on commas
    /// outside quoted strings (a URI may itself contain commas).
    static func parseHLSAttributes(_ text: String) -> [String: String] {
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        for ch in text {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch == "," && !inQuotes {
                parts.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { parts.append(current) }
        var result: [String: String] = [:]
        for part in parts {
            guard let eq = part.firstIndex(of: "=") else { continue }
            var value = String(part[part.index(after: eq)...])
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            }
            result[String(part[..<eq])] = value
        }
        return result
    }

    /// The itag number in a media URI path (`/itag/234/`), if any.
    static func itagNumber(in uri: String) -> Int? {
        guard let range = uri.range(of: "/itag/") else { return nil }
        let rest = uri[range.upperBound...]
        let digits = rest.prefix(while: { $0.isNumber })
        return Int(digits)
    }

    // MARK: - Format selection (pure, covered by tests)

    /// Progressive audio: itag 140 first (AAC, AVPlayer-playable),
    /// 139 as fallback. Never 251 (Opus/WebM). Entries without a
    /// direct `url` carry a signatureCipher and are skipped, never
    /// deciphered.
    static func selectProgressiveAudioURL(from formats: [[String: Any]]) -> (url: URL, itag: Int)? {
        for wanted in [140, 139] {
            for format in formats where (format["itag"] as? Int) == wanted {
                if let urlString = format["url"] as? String,
                   let url = URL(string: urlString) {
                    return (url, wanted)
                }
            }
        }
        return nil
    }

    /// Video-only adaptive format for the expanded player: itag 134
    /// (360p H.264) first, then 135 (480p), then 136 (720p). Direct
    /// `url` only; signature-ciphered entries are skipped.
    static func selectVideoFormatURL(from formats: [[String: Any]]) -> URL? {
        for wanted in [134, 135, 136] {
            for format in formats where (format["itag"] as? Int) == wanted {
                if let urlString = format["url"] as? String,
                   let url = URL(string: urlString) {
                    return url
                }
            }
        }
        return nil
    }

    /// `videoDetails.lengthSeconds`, as a string or a number.
    static func lengthSeconds(in root: [String: Any]) -> Double? {
        let raw = (root["videoDetails"] as? [String: Any])?["lengthSeconds"]
        if let text = raw as? String { return Double(text) }
        if let number = raw as? NSNumber { return number.doubleValue }
        return nil
    }
}
