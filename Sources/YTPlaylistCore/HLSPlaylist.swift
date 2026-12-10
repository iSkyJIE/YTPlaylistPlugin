import Foundation

// MARK: - HLS playlists (Yingxia `HLS`, `MediaPayload`, `TransferPlan.Part`)
//
// HLS songs cannot be cached as one file: the audio is a playlist
// naming many small segments. Yingxia keeps the playlist beside its
// segments, in one folder per song (`Sources/TVCore/MusicDownloads.swift:31-33`,
// `file(for:)` returns `folder(id)/media`), and exports the folder as
// one ZIP (`CachedExport.swift:17-19,43-51`) so the playlist and its
// relative segment paths survive the trip.
//
// This file ports Yingxia's HLS playlist work verbatim, from the
// 36053c0 baseline:
//   * `HLS.variants` — `Sources/TVCore/DownloadTransfer.swift:1004-1034`
//   * `HLS.localize` — `:1041-1172` (keys, init sections, byte ranges)
//   * `segmentExtension` / `byteRange` — `:1177-1195`
//   * `Transfer.isPlaylist` — `:900-905`
//   * `MediaPayload.transportStream` — `Sources/TVCore/MediaPayload.swift:13-35`
// The attribute parser is Aloha's own `parseHLSAttributes`
// (`MediaResolution.swift:126-150`): the same quote-aware comma split
// Yingxia's `HLS.attributes` regex (`:1199-1215`) does, already
// covered by tests, so it is reused instead of ported twice.
// DASH is out of scope: Aloha never resolves a DASH audio URL for
// download (see `PlayerViewModel.downloadSource`).

/// Why an HLS playlist cannot be cached — Yingxia `TransferError`
/// (`Sources/TVCore/DownloadTransfer.swift:118-170`), the three cases
/// a playlist download can hit. The plugin layer maps these onto
/// localized `download.hls*` strings (`DownloadFailure`).
public enum HLSError: Error, LocalizedError, Equatable, Sendable {
    /// The playlist has no `#EXT-X-ENDLIST`: it is still live.
    case live
    /// SAMPLE-AES / FairPlay, or a key / segment address that is not
    /// plain http(s): it needs a key server at play time.
    case protected
    /// The playlist names no segments, or the fetched text is not a
    /// playlist at all.
    case notMedia

    public var errorDescription: String? {
        switch self {
        case .live: return "Live streams can't be cached."
        case .protected: return "This video is protected and can't be cached."
        case .notMedia: return "This link didn't return a video."
        }
    }
}

public enum HLSPlaylist {

    /// One variant of a master playlist — Yingxia `HLS.Variant`
    /// (`DownloadTransfer.swift:1001`).
    public struct Variant: Sendable, Equatable {
        public let bandwidth: Int
        public let height: Int?
        public let url: URL
    }

    /// One file the localized playlist names: a key, an init section
    /// or a segment — Yingxia `TransferPlan.Part`
    /// (`DownloadTransfer.swift:57-71`). `name` is relative to the
    /// song's folder (`parts/…`); `range` is a byte range of the
    /// remote file when the playlist asked for one, and the whole
    /// file is saved under `name` then.
    public struct Part: Sendable, Equatable {
        public let name: String
        public let url: URL
        public let range: ClosedRange<Int64>?
        /// MPEG-TS that some hosts disguise behind an image header
        /// (`MediaPayload.transportStream`).
        public let transportStream: Bool
    }

    /// A media playlist rewritten to local files, and the files it
    /// names — Yingxia `HLS.localize`'s `(playlist, parts)`.
    public struct LocalizedPlaylist: Sendable, Equatable {
        /// The `index.m3u8` text, naming `parts` by file name.
        public let text: String
        public let parts: [Part]
    }

    /// The first 64 bytes, BOM-tolerant, start `#EXTM3U` — Yingxia
    /// `Transfer.isPlaylist` (`DownloadTransfer.swift:900-905`).
    public static func isPlaylist(_ data: Data) -> Bool {
        String(decoding: data.prefix(64), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
            .hasPrefix("#EXTM3U")
    }

    /// The variants of a master playlist, in order — Yingxia
    /// `HLS.variants` (`DownloadTransfer.swift:1004-1034`): a
    /// `#EXT-X-STREAM-INF:` line, then the next non-comment line is
    /// its address. The caller takes the best by bandwidth
    /// (`prepareHLS`, `:381-405`).
    public static func variants(_ text: String, baseURL: URL) -> [Variant] {
        var result: [Variant] = []
        var pending: [String: String]?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                pending = InnerTubeClient.parseHLSAttributes(String(line.dropFirst("#EXT-X-STREAM-INF:".count)))
            } else if let fields = pending, !line.isEmpty, !line.hasPrefix("#") {
                if let url = URL(string: line, relativeTo: baseURL)?.absoluteURL {
                    let height = fields["RESOLUTION"]?.split(separator: "x").last.flatMap { Int($0) }
                    result.append(Variant(bandwidth: Int(fields["BANDWIDTH"] ?? "") ?? 0, height: height, url: url))
                }
                pending = nil
            }
        }
        return result
    }

    /// The playlist with every key, initialization section and
    /// segment pointed at a file under `parts/`, and those files'
    /// remote addresses. Byte ranges become whole files — Yingxia
    /// `HLS.localize` (`DownloadTransfer.swift:1041-1172`).
    public static func localize(_ text: String, baseURL: URL) throws -> LocalizedPlaylist {
        guard text.contains("#EXT-X-ENDLIST") else { throw HLSError.live }

        var lines: [String] = [], parts: [Part] = []
        var named: [String: String] = [:]
        var pendingRange: (length: Int64, offset: Int64?)?
        var ends: [URL: Int64] = [:]
        var segments = 0

        func resolve(_ value: String) throws -> URL {
            guard let url = URL(string: value, relativeTo: baseURL)?.absoluteURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw HLSError.protected }
            return url
        }

        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXT-X-KEY:") {
                let fields = InnerTubeClient.parseHLSAttributes(String(line.dropFirst("#EXT-X-KEY:".count)))
                guard let method = fields["METHOD"], method != "NONE" else { lines.append(line); continue }
                // AES-128 keys are plain files; SAMPLE-AES and
                // FairPlay need a key server at play time.
                guard method == "AES-128", let uri = fields["URI"] else { throw HLSError.protected }
                let url = try resolve(uri)
                let name = named[url.absoluteString] ?? {
                    let name = "parts/key-\(named.count).key"
                    parts.append(.init(name: name, url: url, range: nil, transportStream: false))
                    return name
                }()
                named[url.absoluteString] = name
                lines.append(line.replacingOccurrences(of: "URI=\"\(uri)\"", with: "URI=\"\(name)\""))
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let fields = InnerTubeClient.parseHLSAttributes(String(line.dropFirst("#EXT-X-MAP:".count)))
                guard let uri = fields["URI"] else { continue }
                let url = try resolve(uri)
                let range = fields["BYTERANGE"].flatMap(byteRange).map { value -> ClosedRange<Int64> in
                    let start = value.offset ?? 0
                    return start...start + value.length - 1
                }
                let key = url.absoluteString + (range.map { "#\($0)" } ?? "")
                let name = named[key] ?? {
                    let name = "parts/init-\(named.count).\(segmentExtension(url, fallback: "mp4"))"
                    parts.append(.init(name: name, url: url, range: range, transportStream: false))
                    return name
                }()
                named[key] = name
                lines.append("#EXT-X-MAP:URI=\"\(name)\"")
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                pendingRange = byteRange(String(line.dropFirst("#EXT-X-BYTERANGE:".count)))
            } else if line.hasPrefix("#") {
                lines.append(line)
            } else {
                let url = try resolve(line)
                var range: ClosedRange<Int64>?
                if let pending = pendingRange {
                    let start = pending.offset ?? ends[url] ?? 0
                    range = start...start + pending.length - 1
                    ends[url] = start + pending.length
                }
                pendingRange = nil
                let fileExtension = segmentExtension(url, fallback: "ts")
                let name = String(format: "parts/%05d.", segments) + fileExtension
                segments += 1
                parts.append(.init(name: name, url: url, range: range, transportStream: fileExtension == "ts"))
                lines.append(name)
            }
        }

        guard segments > 0 else { throw HLSError.notMedia }
        return LocalizedPlaylist(text: lines.joined(separator: "\n") + "\n", parts: parts)
    }

    /// Segment files keep a real media extension; disguised ones
    /// (.png, .jpg, none) are MPEG-TS — Yingxia `segmentExtension`
    /// (`DownloadTransfer.swift:1177-1183`).
    static func segmentExtension(_ url: URL, fallback: String) -> String {
        let value = url.pathExtension.lowercased()
        return ["ts", "m4s", "mp4", "m4a", "m4v", "aac", "mp3", "cmfv", "cmfa", "vtt", "webvtt"].contains(value)
            ? value : fallback
    }

    /// `length[@offset]`, from EXT-X-BYTERANGE or a BYTERANGE
    /// attribute — Yingxia `byteRange`
    /// (`DownloadTransfer.swift:1187-1195`).
    static func byteRange(_ text: String) -> (length: Int64, offset: Int64?)? {
        let fields = text.split(separator: "@")
        guard let length = fields.first.flatMap({ Int64($0) }), length > 0 else { return nil }
        return (length, fields.count > 1 ? Int64(fields[1]) : nil)
    }

    /// Some HLS hosts disguise MPEG-TS segments as pictures: a
    /// small PNG, JPEG, GIF, BMP or WebP comes first, and the file
    /// is named `.png` or `.jpg`. FFmpeg skips to the first packet;
    /// AVPlayer may not (one behind a GIF never starts: its "G" is
    /// the packet sync byte). The bytes before the first of five
    /// packets in a row go. Regular images and media remain
    /// untouched — Yingxia `MediaPayload.transportStream`
    /// (`Sources/TVCore/MediaPayload.swift:13-35`), verbatim.
    public static func transportStream(_ data: Data) -> Data {
        guard data.count >= 188 * 5, let limit = imagePrefixLimit(data) else { return data }
        // A real transport stream that happens to start like an
        // image header is left alone.
        if (0..<5).allSatisfy({ data[data.startIndex + $0 * 188] == 0x47 }) { return data }
        let bytes = [UInt8](data.prefix(limit + 188 * 5))
        let end = min(limit, bytes.count - 188 * 4)
        guard end > 1 else { return data }
        for offset in 1..<end where (0..<5).allSatisfy({ bytes[offset + $0 * 188] == 0x47 }) {
            return Data(data.dropFirst(offset))
        }
        return data
    }

    /// How far into the bytes a disguising image may reach, when
    /// they start with one — Yingxia `MediaPayload.imagePrefixLimit`
    /// (`MediaPayload.swift:40-60`).
    private static func imagePrefixLimit(_ data: Data) -> Int? {
        let head = [UInt8](data.prefix(12))
        guard head.count == 12 else { return nil }
        let png: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        if head.starts(with: png) { return 64 << 10 }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return 64 << 10 }                  // JPEG
        if head.starts(with: Array("GIF8".utf8)) { return 64 << 10 }
        if head.starts(with: Array("BM".utf8)) { return 64 << 10 }
        if head.starts(with: Array("RIFF".utf8)), Array(head[8..<12]) == Array("WEBP".utf8) { return 64 << 10 }
        return nil
    }
}
