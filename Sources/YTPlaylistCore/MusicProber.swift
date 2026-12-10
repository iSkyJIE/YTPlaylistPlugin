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
    /// Yingxia reads up to 256 KiB; 16 KiB covers the container
    /// headers the sniffer needs without paying for a quarter
    /// megabyte on every resolve.
    public static let probeBytes = 16384
    /// A probe that takes longer than this passes through
    /// (Yingxia's 3 s).
    public static let probeTimeout: TimeInterval = 3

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

    /// Probe one resolved address. Returns the veto error, or
    /// nil when the stream may be used (pass-through included).
    /// Never throws. Status mapping is Yingxia's
    /// (`MusicResolution.swift:8-80`): 403/404/410 → the
    /// channel has no audio for this song (`.noResource`, does
    /// not count against the channel); 429 → `.rateLimited`
    /// (counts, and cools the channel); other 4xx/5xx → a
    /// definite refusal (`.noResource`); 200/206 with bytes that
    /// are none of the known containers → `.noResource`.
    /// A short preview still passes — the probe sniffs format,
    /// not duration/completeness (that is the remaining gap).
    public static func probe(
        _ url: URL, headers: [String: String] = [:], session: URLSession = .shared
    ) async -> SourceError? {
        // Playlists are text by design — nothing to sniff.
        if url.pathExtension.lowercased() == "m3u8" { return nil }
        var request = URLRequest(url: url, timeoutInterval: probeTimeout)
        request.setValue("bytes=0-\(probeBytes - 1)", forHTTPHeaderField: "Range")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        do {
            let (data, response) = try await session.fetchData(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            switch http.statusCode {
            case 200, 206: break
            case 403, 404, 410: return .noResource
            case 429: return .rateLimited(until: nil)
            case 400...: return .noResource
            default: return nil
            }
            let bytes = [UInt8](data.prefix(probeBytes))
            // Too few bytes to judge: pass through.
            guard bytes.count >= 4 else { return nil }
            return sniff(bytes) == nil ? .noResource : nil
        } catch {
            return nil // Network failure: pass through, never veto.
        }
    }

    /// Probe one resolved address. Returns true when the stream
    /// may be used (pass-through included), false only on positive
    /// evidence of garbage. Never throws.
    public static func verify(
        _ url: URL, headers: [String: String] = [:], session: URLSession = .shared
    ) async -> Bool {
        await probe(url, headers: headers, session: session) == nil
    }

    // MARK: - Download content classification (1.0.89)
    //
    // What a resolved download address IS, from its content —
    // not its URL string. Yingxia `Transfer.prepare`
    // (`Sources/TVCore/DownloadTransfer.swift:152-179`, baseline
    // 36053c0) fetches the first 64 KB (`range: 0...65_535,
    // limit: 65_536`, `:161`) and decides there: `#EXTM3U` →
    // HLS (`isPlaylist`, `:163`, `:461-463`); MIME `text/html`
    // or `application/json` → `.notMedia` (`:173`). Aloha used
    // to decide by the URL string only (`.m3u8` in the URL), so
    // a signed QQ/NetEase/LX address whose CONTENT is a
    // playlist was saved as a `.m4a` "audio" file — a few KB of
    // playlist text that mounts and fake-plays (Jack
    // 2026-12-09 21:52 HST: cached non-YouTube songs show
    // playing with no sound; YouTube cached songs play fine,
    // because their classification comes from the InnerTube
    // response enum, not the URL). The URL string is no longer
    // consulted for this decision at all.
    //
    // These pure classifiers are the one part of the reverted
    // 1.0.88 carried over unchanged in shape: they have no side
    // effects and are covered by tests. What 1.0.88 did WITH
    // them (a shared mount across all three playback tails, a
    // startup sweep deleting files, re-sniffing stored
    // addresses, the resume placeholder and the strip's
    // first-frame init) is deliberately NOT carried over —
    // see BUILD_LOG 1.0.89.

    /// What a download head is.
    public enum DownloadHeadKind: Sendable, Equatable {
        /// Real audio: download as one file.
        case file
        /// An HLS playlist: download as a folder.
        case hls
        /// An error page, not media: fail the download.
        case notMedia
    }

    /// Classify a download response's first bytes and MIME type
    /// (1.0.89) — a straight port of Yingxia
    /// `Transfer.prepare` (`Sources/TVCore/DownloadTransfer.swift:152-179`, fresh pull of 36053c0):
    /// the playlist check comes first (`:163`) and ignores the
    /// MIME entirely — a signed playlist address can carry any
    /// MIME, and `#EXTM3U` is unambiguous; then the MIME rule
    /// (`:173`) — `text/html` or `application/json` is not
    /// media; anything else is a file, whose extension comes
    /// from `fileExtension(base, mime: mime, head: head)`
    /// (`:177`, sniffing the head at `:468-479`, "The first
    /// bytes win over the name"). `prepare` has NO text-head
    /// rule and NO empty-head rule, so this function has
    /// neither: an empty answer falls through to `.file`, and
    /// an error page with a missing or wrong MIME is saved as
    /// a file — the saved-file probe at playback time
    /// (`classifySavedFileHead`) refuses it instead, so it can
    /// never fake-play. Deliberately narrower than the
    /// reverted 1.0.88, which sniffed the head before the MIME
    /// check and vetoed text heads here; both extras had no
    /// `prepare` source and are gone.
    public static func classifyDownloadHead(_ head: Data, mimeType: String?) -> DownloadHeadKind {
        if HLSPlaylist.isPlaylist(head) { return .hls }
        let mime = (mimeType ?? "").split(separator: ";").first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
        if mime.hasPrefix("text/html") || mime.hasPrefix("application/json") { return .notMedia }
        return .file
    }

    // MARK: - Saved-file content probe (1.0.89)
    //
    // What a cached single file's first bytes say it is. The
    // local-play backstop (`DownloadsStore.localFileURL`) uses
    // this. Only POSITIVE evidence of non-audio refuses a
    // mount: playlist text, an HTML/JSON error page, plain
    // text, or an empty file. A binary the sniffer cannot
    // place (`.unknown`) is KEPT and still mounts — a good
    // file in an exotic container must never be refused on a
    // guess, and the local branch's watchdog / status KVO
    // (1.0.86, armed for local items in 1.0.89) fails it loudly
    // if it really is dead. An HLS song's media IS a playlist
    // by design, so HLS entries (`media != nil`) are never
    // probed at all. Refusing a mount NEVER deletes the file:
    // Yingxia has no such mechanism — `localSelection`
    // (`Sources/TVCore/MusicDownloads.swift:299-306`) only
    // refuses to select a song without a recorded
    // candidate+probe, and `forgetMissing` (`:157-162`) only
    // forgets entries whose file is GONE. A dead file stays
    // listed until the user deletes it or re-downloads over
    // it (the probe makes `localFileURL` return nil, so the
    // re-download is no longer skipped as "already cached");
    // the tap just plays it over the network instead.

    /// What a saved single file's head is.
    public enum SavedFileKind: Sendable, Equatable {
        /// A known audio container.
        case audio(AudioContainer)
        /// `#EXTM3U` text saved as an audio file.
        case playlist
        /// HTML / JSON / plain text, or an empty file.
        case notMedia
        /// Binary, none of the known containers: kept, still
        /// mounts.
        case unknown
    }

    /// Classify a saved single file's first bytes (1.0.89).
    /// Pure, covered by tests. Empty head means an empty file.
    public static func classifySavedFileHead(_ head: Data) -> SavedFileKind {
        let bytes = [UInt8](head)
        guard !bytes.isEmpty else { return .notMedia }
        if HLSPlaylist.isPlaylist(head) { return .playlist }
        if let container = sniff(bytes) { return .audio(container) }
        if isTextHead(bytes) { return .notMedia }
        return .unknown
    }

    /// True when the bytes are printable ASCII text (after an
    /// optional UTF-8 BOM): HTML error pages, JSON error
    /// bodies, plain-text messages. Audio data is binary — a
    /// real audio file's first bytes always contain
    /// non-printable bytes, or a known container magic checked
    /// first. Non-ASCII text (a UTF-8 error page) is NOT
    /// text by this rule: it falls through to `.unknown` and
    /// is kept, never deleted. At least 8 bytes are needed:
    /// "all printable" on a 2-byte sample proves nothing
    /// (random binary passes it ~14% of the time), and every
    /// real dead file — playlist text, an HTML error page, a
    /// JSON error body — is far longer than 8 bytes. Shorter
    /// heads are `.unknown` and kept.
    private static func isTextHead(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 8 else { return false }
        var start = bytes.startIndex
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { start = 3 }
        guard start < bytes.endIndex else { return false }
        for byte in bytes[start...] {
            if byte == 0x09 || byte == 0x0A || byte == 0x0D || (byte >= 0x20 && byte < 0x7F) { continue }
            return false
        }
        return true
    }
}
