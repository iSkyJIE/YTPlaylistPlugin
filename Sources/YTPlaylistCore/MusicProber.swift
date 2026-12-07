import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Stream prober (Yingxia `MusicProber`, adapted)
//
// Before the player trusts a resolved address, the resolver may
// ask the prober to read its first bytes (HTTP Range) and sniff
// the container. A channel that answers with an HTML error page
// or a JSON error body instead of audio is caught here, before
// AVPlayer sits on a dead item — the resolver then tries the
// next route instead of failing the track.
//
// The probe only ever VETOES on positive evidence of garbage:
// a 4xx/5xx status, or 200/206 with enough bytes that are none
// of the known audio containers. Any network failure, timeout,
// or too-short answer is a pass-through (the stream stands) —
// a flaky network must never make a good stream look bad.
// Playlist URLs (.m3u8) are skipped: a playlist's first bytes
// are text, not audio, and AVPlayer handles them itself.

public enum AudioContainer: String, Sendable {
    case mp3
    case flac
    case mp4
    case ogg
    case wav
}

public enum MusicProber {
    /// How many bytes a probe reads (Range: bytes=0-N).
    public static let probeBytes = 1024
    /// A probe that takes longer than this passes through.
    public static let probeTimeout: TimeInterval = 4

    /// Sniff the container from leading bytes. Pure, covered by
    /// tests. MP3: ID3 tag or an MPEG frame sync (0xFF 0xFB/0xF3/
    /// 0xF2); FLAC: "fLaC"; MP4/M4A: "ftyp" at offset 4; Ogg:
    /// "OggS"; WAV: "RIFF" + "WAVE" at offset 8. Anything else —
    /// including an angle bracket (HTML) or a brace (JSON) at the
    /// start — is nil.
    public static func sniff(_ bytes: [UInt8]) -> AudioContainer? {
        guard !bytes.isEmpty else { return nil }
        if bytes.count >= 3, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            return .mp3 // ID3
        }
        if bytes.count >= 2, bytes[0] == 0xFF, (bytes[1] & 0xE0) == 0xE0 {
            return .mp3 // MPEG frame sync
        }
        if bytes.count >= 4, bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 {
            return .flac // "fLaC"
        }
        if bytes.count >= 8, bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 {
            return .mp4 // "ftyp" at offset 4
        }
        if bytes.count >= 4, bytes[0] == 0x4F, bytes[1] == 0x67, bytes[2] == 0x67, bytes[3] == 0x53 {
            return .ogg // "OggS"
        }
        if bytes.count >= 12, bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x41, bytes[10] == 0x56, bytes[11] == 0x45 {
            return .wav // "RIFF....WAVE"
        }
        return nil
    }

    /// Probe one resolved address. Returns true when the stream
    /// may be used (pass-through included), false only on positive
    /// evidence of garbage. Never throws.
    public static func verify(
        _ url: URL, headers: [String: String] = [:], session: URLSession = .shared
    ) async -> Bool {
        // Playlists are text by design — nothing to sniff.
        if url.pathExtension.lowercased() == "m3u8" { return true }
        var request = URLRequest(url: url, timeoutInterval: probeTimeout)
        request.setValue("bytes=0-\(probeBytes - 1)", forHTTPHeaderField: "Range")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        do {
            let (data, response) = try await session.fetchData(for: request)
            guard let http = response as? HTTPURLResponse else { return true }
            switch http.statusCode {
            case 200, 206: break
            case 400...: return false // A definite refusal.
            default: return true
            }
            let bytes = [UInt8](data.prefix(probeBytes))
            // Too few bytes to judge: pass through.
            guard bytes.count >= 4 else { return true }
            return sniff(bytes) != nil
        } catch {
            return true // Network failure: pass through, never veto.
        }
    }
}
