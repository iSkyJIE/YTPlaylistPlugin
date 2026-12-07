import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Media resolution (HLS-first audio + video)
//
// One player call returns everything a track needs: the audio source,
// the HLS master URL for the video player, a progressive audio URL
// (audio fallback), and the true length. The audio source is HLS-first
// by design:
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
//   * Video is the SAME HLS master: it carries H.264 video variants
//     (144p-1080p) plus AAC audio, so AVPlayer plays the master URL
//     directly with adaptive quality — one URL, no muxing. 1.0.2/1.0.3
//     combined a video-only itag (134/135/136) with itag-140 audio in
//     an AVMutableComposition; 1.0.4 deleted that path (see
//     VERIFICATION.md §12) after verifying live that the master
//     carries video.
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
/// HLS master URL (the video player plays it directly — it carries
/// H.264 video variants plus AAC audio), progressive audio URL (the
/// audio fallback when the HLS master is missing or unreadable), and
/// the true length from `videoDetails.lengthSeconds`.
public struct ResolvedMedia: Sendable {
    public let audio: AudioSource
    public let progressiveAudioURL: URL?
    public let hlsMasterURL: URL?
    public let trueDurationSeconds: Double?

    public init(audio: AudioSource, progressiveAudioURL: URL?, hlsMasterURL: URL?, trueDurationSeconds: Double?) {
        self.audio = audio
        self.progressiveAudioURL = progressiveAudioURL
        self.hlsMasterURL = hlsMasterURL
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
    /// both marked DEFAULT=YES. With `preferHighQuality` (the
    /// default, and the `auto` / `high` quality settings), prefer
    /// the DEFAULT=YES rendition with the highest itag number in its
    /// URI (the LC-AAC one); with the `standard` quality setting,
    /// prefer the lowest itag (the HE-AAC one, lightest on data).
    /// Then any DEFAULT=YES audio line; then the first audio line.
    /// Returns `nil` when the master has no audio rendition at all.
    static func parseHLSMaster(_ text: String, baseURL: URL, preferHighQuality: Bool = true) -> URL? {
        var candidates: [(uri: String, isDefault: Bool, itag: Int)] = []
        for line in text.components(separatedBy: .newlines) {
            guard line.hasPrefix("#EXT-X-MEDIA:") else { continue }
            let attrs = parseHLSAttributes(String(line.dropFirst("#EXT-X-MEDIA:".count)))
            guard attrs["TYPE"] == "AUDIO",
                  let uri = attrs["URI"], !uri.isEmpty else { continue }
            candidates.append((uri, attrs["DEFAULT"] == "YES", itagNumber(in: uri) ?? 0))
        }
        let defaults = candidates.filter { $0.isDefault }
        let pick: (uri: String, isDefault: Bool, itag: Int)?
        if preferHighQuality {
            pick = defaults.max(by: { $0.itag < $1.itag }) ?? candidates.first
        } else {
            pick = defaults.min(by: { $0.itag < $1.itag }) ?? candidates.first
        }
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

    /// `videoDetails.lengthSeconds`, as a string or a number.
    static func lengthSeconds(in root: [String: Any]) -> Double? {
        let raw = (root["videoDetails"] as? [String: Any])?["lengthSeconds"]
        if let text = raw as? String { return Double(text) }
        if let number = raw as? NSNumber { return number.doubleValue }
        return nil
    }
}
