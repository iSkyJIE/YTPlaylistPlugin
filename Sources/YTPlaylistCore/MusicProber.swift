import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Timeout race (Yingxia `MusicHTTP.withTimeout`)
//
// Runs `body`, throwing `URLError(.timedOut)` when it takes
// longer than `seconds`. The resolver (per-route timeout) and the
// prober (header read + decoder) share this one race so a slow
// route or a hung read cannot eat the selection budget. A
// cancelled outer task ends the race at once (the 1.0.70/1.0.73
// lesson: the loser is cancelled, never awaited).

public enum MusicTimeout {
    public static func withTimeout<T: Sendable>(
        _ seconds: TimeInterval, _ body: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw URLError(.timedOut)
            }
            guard let value = try await group.next() else { throw URLError(.timedOut) }
            group.cancelAll()
            return value
        }
    }
}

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

public enum AudioContainer: String, Codable, Sendable {
    case mp3
    case flac
    case mp4
    case ogg
    case wav
    /// ADTS-framed AAC — Yingxia `Transfer.fileExtension`
    /// (`Sources/TVCore/DownloadTransfer.swift:477`, 36053c0):
    /// `0xFF, byte & 0xF6 == 0xF0`, checked BEFORE the MPEG
    /// sync below (`:478`), or ADTS AAC is misread as MP3.
    case aac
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
    /// 0xF2); AAC: an ADTS sync (0xFF 0xF1/0xF9), checked BEFORE
    /// the MPEG sync — Yingxia `Transfer.fileExtension`
    /// (`DownloadTransfer.swift:477-478`, 36053c0) splits ADTS
    /// AAC (`byte & 0xF6 == 0xF0`) from MPEG MP3 (`byte & 0xE0
    /// == 0xE0`), ADTS first; FLAC: "fLaC"; MP4/M4A: "ftyp" at
    /// offset 4; Ogg: "OggS"; WAV: "RIFF" + "WAVE" at offset 8.
    /// Anything else — including an angle bracket (HTML) or a
    /// brace (JSON) at the start — is nil.
    public static func sniff(_ bytes: [UInt8]) -> AudioContainer? {
        guard !bytes.isEmpty else { return nil }
        if bytes.count >= 3, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            return .mp3 // ID3
        }
        if bytes.count >= 2, bytes[0] == 0xFF, (bytes[1] & 0xF6) == 0xF0 {
            return .aac // ADTS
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

    // MARK: - Detailed probe (1.0.103, audit Area 7 G2/G21)
    //
    // Yingxia `MusicProber.probe` (`Sources/TVCore/MusicResolution.swift:8-80`,
    // HEAD 1e1ac37), ported: read the first 256 KiB by Range,
    // parse the format and the duration from the header, and ask
    // the platform decoder (the `inspector`, when one is set)
    // when the header leaves the codec or duration open. The
    // result — codec, sample rate, bit depth, bitrate, duration,
    // completeness — is what the resolver's `playable()` and
    // `better()` decide on, so a preview or a mislabelled lossy
    // stream can no longer win a selection.
    //
    // Differences from Yingxia, both deliberate and documented:
    // - HLS: Yingxia's channels never return playlist URLs, so
    //   its probe has no playlist case — a playlist's text would
    //   fail the sniff as an unrecognised header. Aloha's channels
    //   DO return `.m3u8` addresses (the veto probe above skips
    //   them for the same reason), so a playlist returns an
    //   unknown-codec, unknown-completeness probe instead of
    //   failing: it plays (unknown length is not a preview), ranks
    //   below every complete stream, and fails the lossless-only
    //   gate (an HLS rendition is lossy AAC). The `#EXTM3U` check
    //   is the download classifier's (`classifyDownloadHead`)
    //   rule, reused here.
    // - The decoder inspector is injectable (`Inspector`): Core
    //   cannot import AVFoundation on Linux, so the plugin target
    //   supplies it (`MusicProbeInspector`, a port of Yingxia's
    //   `AVFoundationMusicInspector.inspect`); with no inspector
    //   the probe is header-only, exactly as Yingxia's is when
    //   its inspector is nil.
    // - A network failure or a timeout while reading the header
    //   FAILS the route (`.network` / `.timeout`), as Yingxia's
    //   does — the old veto probe's pass-through is gone for the
    //   detailed path: an unverified address must not win a
    //   selection (the 1.0.84 fast-bad-URL root cause).

    /// The platform decoder's view of a stream: whether it can
    /// play it, its codec, sample rate, bit depth and duration
    /// (Yingxia `MusicProber.Inspector`).
    public typealias Inspector = @Sendable (ResolvedSourceStream) async throws -> MusicProbeResult

    /// How many bytes a detailed probe reads (Range: bytes=0-N).
    /// Yingxia reads up to 256 KiB (`MusicProber.byteLimit`).
    public static let probeByteLimit = 256 * 1024

    /// Probe one resolved stream in full. Throws the route's
    /// failure: `.noResource` for 403/404/410 or another 4xx/5xx,
    /// `.rateLimited(until:)` for 429 (with the server's
    /// Retry-After when it sent one), `.unsupportedFormat` when
    /// the header names no audio, `.network` / `.timeout` when
    /// the header could not be read at all.
    public static func probeStream(
        _ stream: ResolvedSourceStream, expected: Double?,
        session: URLSession = .shared, inspector: Inspector? = nil
    ) async throws -> MusicProbeResult {
        // Playlists are text by design — nothing to sniff, and
        // AVPlayer handles them itself (see the note above).
        if stream.url.pathExtension.lowercased() == "m3u8" {
            return MusicProbeResult(
                format: MusicAudioFormat(codec: .unknown), duration: nil,
                completeness: .unknown, evidence: [.header])
        }
        let start = Date()
        var request = URLRequest(url: stream.url, timeoutInterval: probeTimeout)
        request.setValue("bytes=0-\(probeByteLimit - 1)", forHTTPHeaderField: "Range")
        for (name, value) in stream.headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await MusicTimeout.withTimeout(probeTimeout) {
                try await session.fetchData(for: request)
            }
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                throw SourceError.cancelled
            }
            if (error as? URLError)?.code == .timedOut {
                throw SourceError.timeout
            }
            throw SourceError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw SourceError.invalidResponse("audio: no HTTP response")
        }
        switch http.statusCode {
        case 200, 206: break
        case 403, 404, 410: throw SourceError.noResource
        case 429: throw SourceError.rateLimited(until: retryAfter(http))
        default: throw SourceError.invalidResponse("audio HTTP \(http.statusCode)")
        }
        // A playlist served under a signed address with no
        // `.m3u8` in it: the body is playlist text, not audio.
        if HLSPlaylist.isPlaylist(data.prefix(64)) {
            return MusicProbeResult(
                format: MusicAudioFormat(codec: .unknown), duration: nil,
                completeness: .unknown, evidence: [.header])
        }
        let total = Self.totalLength(http)
        var result = Self.sniff(data, totalLength: total)
        let settled = result.map { $0.format.codec != .unknown && $0.duration != nil } ?? false
        if !settled, let inspector {
            let left = probeTimeout - Date().timeIntervalSince(start)
            if left > 0.3, let deep = try? await MusicTimeout.withTimeout(left, { try await inspector(stream) }) {
                if var header = result {
                    if header.format.codec == .unknown { header.format = deep.format }
                    header.format.sampleRate = header.format.sampleRate ?? deep.format.sampleRate
                    header.format.bitDepth = header.format.bitDepth ?? deep.format.bitDepth
                    header.duration = header.duration ?? deep.duration
                    header.evidence.formUnion(deep.evidence)
                    result = header
                } else {
                    result = deep
                }
            }
        }
        guard var result, result.format.codec != .unknown else {
            throw SourceError.unsupportedFormat("unrecognized audio header")
        }
        result.byteLength = total
        result.completeness = Self.completeness(duration: result.duration, expected: expected)
        return result
    }

    /// Complete when the audio is as long as the recording
    /// (within `max(3 s, 2%)`), a preview when clearly shorter.
    /// With either length unknown it stays unknown: a short song
    /// is not a preview (Yingxia `MusicProber.completeness`,
    /// `MusicResolution.swift:62-66`).
    public static func completeness(duration: Double?, expected: Double?) -> MusicCompleteness {
        guard let duration, duration > 0, let expected, expected > 0 else { return .unknown }
        return duration < expected - MusicMatching.durationTolerance(expected) ? .preview : .complete
    }

    /// Bytes in the whole file, from Content-Range or
    /// Content-Length (Yingxia `MusicProber.totalLength`,
    /// `MusicResolution.swift:68-73`).
    static func totalLength(_ response: HTTPURLResponse) -> Int? {
        if let range = response.value(forHTTPHeaderField: "Content-Range"),
           let slash = range.lastIndex(of: "/"),
           let total = Int(range[range.index(after: slash)...]) {
            return total
        }
        if response.statusCode == 200,
           let length = response.value(forHTTPHeaderField: "Content-Length"),
           let total = Int(length) {
            return total
        }
        return nil
    }

    /// When a 429 says the channel may be asked again: the
    /// Retry-After header in seconds, or an HTTP date (Yingxia
    /// `MusicHTTPResponse.retryAfter`, read by the probe's 429
    /// mapping, `MusicResolution.swift:29`).
    static func retryAfter(_ response: HTTPURLResponse) -> Date? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let seconds = TimeInterval(raw) {
            return Date().addingTimeInterval(seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: raw)
    }

    // MARK: - Header sniffing (detailed)

    /// The format, and the duration when the header holds it,
    /// from a file's first bytes (Yingxia `MusicProber.sniff`,
    /// `MusicResolution.swift:76-96`).
    public static func sniff(_ data: Data, totalLength: Int?) -> MusicProbeResult? {
        let bytes = [UInt8](data)
        var offset = 0
        // ID3v2 tags precede FLAC and MP3 audio: "ID3", version,
        // flags, then a syncsafe size.
        if bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            let size = Int(bytes[6] & 0x7F) << 21 | Int(bytes[7] & 0x7F) << 14 | Int(bytes[8] & 0x7F) << 7 | Int(bytes[9] & 0x7F)
            offset = 10 + size + (bytes[5] & 0x10 != 0 ? 10 : 0)
        }
        guard bytes.count >= offset + 4 else { return nil }
        if bytes[offset..<offset + 4] == [0x66, 0x4C, 0x61, 0x43] { return flac(bytes, at: offset + 4) }
        if offset == 0, bytes.count >= 12, bytes[0..<4] == [0x52, 0x49, 0x46, 0x46], bytes[8..<12] == [0x57, 0x41, 0x56, 0x45] { return wav(bytes) }
        if offset == 0, bytes[0..<4] == [0x4F, 0x67, 0x67, 0x53] { return ogg(bytes) }
        if offset == 0, bytes.count >= 8, bytes[4..<8] == [0x66, 0x74, 0x79, 0x70] {
            // MP4 holds AAC or ALAC; the decoder tells which.
            return MusicProbeResult(format: MusicAudioFormat(codec: .unknown), duration: nil, evidence: [.header])
        }
        return mpeg(bytes, at: offset, totalLength: totalLength)
    }

    /// FLAC's STREAMINFO block: sample rate (20 bits), channels
    /// (3), bits per sample (5), total samples (36) (Yingxia
    /// `MusicProber.flac`, `MusicResolution.swift:98-107`).
    static func flac(_ bytes: [UInt8], at start: Int) -> MusicProbeResult? {
        guard bytes.count >= start + 4 + 18, bytes[start] & 0x7F == 0 else { return nil }
        let info = start + 4 + 10
        let rate = Int(bytes[info]) << 12 | Int(bytes[info + 1]) << 4 | Int(bytes[info + 2]) >> 4
        let depth = (Int(bytes[info + 2] & 0x01) << 4 | Int(bytes[info + 3]) >> 4) + 1
        let samples = Int(bytes[info + 3] & 0x0F) << 32 | Int(bytes[info + 4]) << 24 | Int(bytes[info + 5]) << 16 | Int(bytes[info + 6]) << 8 | Int(bytes[info + 7])
        guard rate > 0 else { return nil }
        return MusicProbeResult(format: MusicAudioFormat(codec: .flac, sampleRate: rate, bitDepth: depth),
                                duration: samples > 0 ? Double(samples) / Double(rate) : nil, evidence: [.header])
    }

    /// WAV: sample rate and bit depth from the `fmt ` chunk, the
    /// duration from the `data` chunk's size (Yingxia
    /// `MusicProber.wav`, `MusicResolution.swift:109-122`).
    static func wav(_ bytes: [UInt8]) -> MusicProbeResult? {
        var index = 12, rate = 0, depth = 0, channels = 0, dataSize: Int?
        while index + 8 <= bytes.count {
            let id = bytes[index..<index + 4], size = le32(bytes, index + 4)
            if id == [0x66, 0x6D, 0x74, 0x20], index + 24 <= bytes.count {
                channels = Int(bytes[index + 10]) | Int(bytes[index + 11]) << 8
                rate = le32(bytes, index + 12)
                depth = index + 24 <= bytes.count ? Int(bytes[index + 22]) | Int(bytes[index + 23]) << 8 : 0
            } else if id == [0x64, 0x61, 0x74, 0x61] {
                dataSize = size; break
            }
            index += 8 + size + (size & 1)
        }
        guard rate > 0 else { return nil }
        let bytesPerSecond = rate * max(channels, 1) * max(depth, 8) / 8
        return MusicProbeResult(format: MusicAudioFormat(codec: .wav, sampleRate: rate, bitDepth: depth > 0 ? depth : nil),
                                duration: dataSize.map { Double($0) / Double(bytesPerSecond) }, evidence: [.header])
    }

    /// Ogg: Opus, Vorbis, or FLAC in an Ogg container (Yingxia
    /// `MusicProber.ogg`, `MusicResolution.swift:124-137`).
    static func ogg(_ bytes: [UInt8]) -> MusicProbeResult? {
        let window = Array(bytes.prefix(256))
        func find(_ marker: [UInt8]) -> Int? {
            guard window.count >= marker.count else { return nil }
            return (0...(window.count - marker.count)).first { window[$0..<$0 + marker.count].elementsEqual(marker) }
        }
        if let at = find(Array("OpusHead".utf8)), at + 16 <= window.count {
            return MusicProbeResult(format: MusicAudioFormat(codec: .opus, sampleRate: le32(window, at + 12)), duration: nil, evidence: [.header])
        }
        if let at = find([0x01] + Array("vorbis".utf8)), at + 16 <= window.count {
            return MusicProbeResult(format: MusicAudioFormat(codec: .vorbis, sampleRate: le32(window, at + 12)), duration: nil, evidence: [.header])
        }
        if let at = find([0x7F] + Array("FLAC".utf8)), let inner = flac(window, at: at + 13) {
            return inner
        }
        return nil
    }

    private static let mp3Rates: [[Int]] = [[11025, 12000, 8000], [], [22050, 24000, 16000], [44100, 48000, 32000]]
    private static let mpeg1Layer3 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
    private static let mpeg2Layer3 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
    private static let aacRates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    /// MP3 or ADTS AAC frames. MP3 duration comes from a
    /// Xing/Info header, or from the file size at a constant bit
    /// rate (Yingxia `MusicProber.mpeg`,
    /// `MusicResolution.swift:143-166`).
    static func mpeg(_ bytes: [UInt8], at offset: Int, totalLength: Int?) -> MusicProbeResult? {
        guard bytes.count >= offset + 4, bytes[offset] == 0xFF, bytes[offset + 1] & 0xE0 == 0xE0 else { return nil }
        let b1 = bytes[offset + 1], b2 = bytes[offset + 2]
        let version = Int(b1 >> 3 & 0x03), layer = Int(b1 >> 1 & 0x03)
        if layer == 0 {
            // ADTS: the layer bits are zero.
            let index = Int(b2 >> 2 & 0x0F)
            return MusicProbeResult(format: MusicAudioFormat(codec: .aac, sampleRate: index < aacRates.count ? aacRates[index] : nil), duration: nil, evidence: [.header])
        }
        guard layer == 1, version != 1 else { return nil }
        let rateIndex = Int(b2 >> 2 & 0x03), bitrateIndex = Int(b2 >> 4)
        guard rateIndex < 3, bitrateIndex > 0, bitrateIndex < 15 else { return nil }
        let sampleRate = mp3Rates[version][rateIndex]
        let bitrate = (version == 3 ? mpeg1Layer3 : mpeg2Layer3)[bitrateIndex]
        var duration: Double?
        let window = Array(bytes[offset..<min(bytes.count, offset + 200)])
        let xing = (0..<max(0, window.count - 12)).first { i in
            window[i..<i + 4].elementsEqual("Xing".utf8) || window[i..<i + 4].elementsEqual("Info".utf8)
        }
        if let xing, be32(window, xing + 4) & 1 != 0 {
            let frames = be32(window, xing + 8)
            duration = Double(frames * (version == 3 ? 1152 : 576)) / Double(sampleRate)
        } else if let totalLength, totalLength > offset {
            duration = Double(totalLength - offset) * 8 / Double(bitrate * 1000)
        }
        return MusicProbeResult(format: MusicAudioFormat(codec: .mp3, sampleRate: sampleRate, bitrate: xing == nil ? bitrate : nil),
                                duration: duration, evidence: [.header])
    }

    private static func le32(_ bytes: [UInt8], _ at: Int) -> Int {
        guard at + 4 <= bytes.count else { return 0 }
        return Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
    }

    private static func be32(_ bytes: [UInt8], _ at: Int) -> Int {
        guard at + 4 <= bytes.count else { return 0 }
        return Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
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
    /// (`:177`, sniffing the head at `:468-496`, "The first
    /// bytes win over the name"). `prepare` has NO text-head
    /// rule and NO empty-head rule, so this function has
    /// neither: an empty answer falls through to `.file`, and
    /// an error page with a missing or wrong MIME is saved as
    /// a file — the download's recorded probe refuses it at
    /// local play instead (1.0.90: `DownloadsStore.localFileURL`
    /// reads the probe recorded at download time, Yingxia
    /// `localSelection`, `MusicDownloads.swift:299-306`), so it
    /// can never fake-play. Deliberately narrower than the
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

    // MARK: - Saved-file content probe (1.0.89, removed 1.0.90)
    //
    // 1.0.89 probed a saved file's head at PLAYBACK time
    // (`classifySavedFileHead`) and refused the mount when the
    // head looked dead. That timing was adapted, not Yingxia's:
    // Yingxia records the candidate+probe at DOWNLOAD time
    // (`resolve`, `MusicDownloads.swift:247`) and
    // `localSelection` (`:299-306`) only checks the RECORDED
    // values — it never re-reads the file. The whole
    // playback-time probe (`SavedFileKind`,
    // `classifySavedFileHead`, `isTextHead`) is deleted in
    // 1.0.90; the recorded probe is what `localFileURL` reads
    // now (see `DownloadsStore.DownloadProbe`). Refusing a
    // mount still NEVER deletes the file: a dead file stays
    // listed until the user deletes it or re-downloads over
    // it; the tap just plays it over the network instead.
}
