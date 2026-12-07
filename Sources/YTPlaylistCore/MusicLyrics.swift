import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Lyrics (Yingxia `MusicLyrics` / `MusicOnlineTTML` /
// `MusicTimedLyrics` / `MusicLyricsChoice`, adapted)
//
// Online lyrics come from the catalogs' own public lyric
// endpoints — QQ (`c.y.qq.com` lyric API) and NetEase
// (`music.163.com/api/song/lyric`) were verified live from this
// machine on 2026-12-07 (both return plain LRC text); Kuwo's
// `m.kuwo.cn/newh5/singles/songinfoandlrc` answers status 301
// from datacenter IPs, so its fetcher follows the documented
// `lrclist` shape but is marked unverified — a failure there
// simply means "no lyrics from Kuwo", never a broken search.
// Migu has no lyric fetcher: its lyric endpoint needs the Migu
// app signing the catalog does not have; the loader tries the
// track's other platform IDs instead.
//
// The format here is LRC, not TTML: every one of these endpoints
// answers LRC, and LRC is what the loader stores. Word timing
// comes from enhanced-LRC `<mm:ss.xx>` tags when a source
// provides them (NetEase's `yrc` field); plain LRC lines simply
// have no word timings. TTML (Yingxia's online-TTML path) is
// NOT implemented — no endpoint in this plugin answers TTML,
// and writing a TTML reader for a format nothing returns would
// be dead code.
//
// A user-pasted or corrected lyric ("mirror", Yingxia's
// `MusicLyricsChoice` imported-lyrics store) always wins over
// the online lyric for that track and is stored locally.

/// One lyric line: when it starts, what it says, and (for
/// enhanced LRC) when each word in it starts.
public struct LyricLine: Codable, Sendable, Equatable {
    public var time: Double
    public var text: String
    /// Word timings inside the line, in order. Empty for plain LRC.
    public var words: [LyricWord]

    public init(time: Double, text: String, words: [LyricWord] = []) {
        self.time = time
        self.text = text
        self.words = words
    }
}

public struct LyricWord: Codable, Sendable, Equatable {
    public var time: Double
    public var text: String

    public init(time: Double, text: String) {
        self.time = time
        self.text = text
    }
}

/// A whole lyric: timed lines plus where it came from
/// ("QQ" / "NetEase" / "Kuwo"). Mirrored (user-pasted) lyrics
/// carry `isMirrored` and an empty label — the UI localizes
/// their source name itself, since the core has no localization.
public struct Lyrics: Codable, Sendable, Equatable {
    public var lines: [LyricLine]
    /// Human source label, for the Now Playing footer.
    public var sourceLabel: String
    /// True for a user-pasted/corrected lyric from the mirror store.
    public var isMirrored: Bool

    public init(lines: [LyricLine], sourceLabel: String, isMirrored: Bool = false) {
        self.lines = lines
        self.sourceLabel = sourceLabel
        self.isMirrored = isMirrored
    }

    /// The line playing at `time` (the last line whose start is
    /// at or before it), or nil before the first line. Pure.
    public func lineIndex(at time: Double) -> Int? {
        var found: Int?
        for (index, line) in lines.enumerated() {
            if line.time <= time { found = index } else { break }
        }
        return found
    }
}

// MARK: - LRC parsing

public enum LyricParser {
    /// Parse LRC text into timed lines. Handles: `[mm:ss.xx]`
    /// (and `[mm:ss]`), multiple tags on one line (the line is
    /// repeated at each time), `[offset:+/-ms]`, metadata tags
    /// (`[ti:]` etc., skipped), blank lines (skipped), and
    /// enhanced-LRC word tags `<mm:ss.xx>word` inside a line
    /// (word timings kept; the tags themselves are stripped from
    /// the displayed text). Lines are sorted by time. Pure,
    /// covered by tests.
    public static func parseLRC(_ text: String) -> [LyricLine] {
        var offsetSeconds = 0.0
        var lines: [LyricLine] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, line.hasPrefix("[") else { continue }
            if line.hasPrefix("[offset:") {
                let value = line.dropFirst("[offset:".count).prefix(while: { $0 != "]" })
                if let milliseconds = Double(value) {
                    offsetSeconds = milliseconds / 1000
                }
                continue
            }
            // Collect every [mm:ss.xx] tag at the line start.
            var times: [Double] = []
            var rest = line
            while rest.hasPrefix("[") {
                guard let close = rest.firstIndex(of: "]") else { break }
                let tag = String(rest[rest.index(after: rest.startIndex)..<close])
                if let seconds = timeTag(tag) {
                    times.append(seconds)
                    rest = String(rest[rest.index(after: close)...]).trimmingCharacters(in: .whitespaces)
                } else {
                    break // A metadata tag ([ti:] etc.): skip the line.
                }
            }
            guard !times.isEmpty else { continue }
            let (text, words) = parseWords(rest, base: times[0])
            guard !text.isEmpty else { continue }
            for time in times {
                // Word timings are relative to the first tag; shift
                // them with the line when a line repeats at several
                // times (rare, but free to keep correct).
                let shift = time - times[0]
                let shifted = words.map { LyricWord(time: $0.time + shift, text: $0.text) }
                lines.append(LyricLine(time: time + offsetSeconds, text: text, words: shifted))
            }
        }
        return lines.sorted { $0.time < $1.time }
    }

    /// `[mm:ss.xx]` / `[mm:ss]` → seconds, or nil.
    public static func timeTag(_ tag: String) -> Double? {
        let parts = tag.split(separator: ":")
        guard parts.count == 2,
              let minutes = Double(parts[0]) else { return nil }
        // The seconds part may carry a fractional ".xx" / ",xx".
        let secondsText = parts[1].replacingOccurrences(of: ",", with: ".")
        guard let seconds = Double(secondsText) else { return nil }
        return minutes * 60 + seconds
    }

    /// Split enhanced-LRC word tags out of a line's text:
    /// `<00:12.34>word` marks a word's start. Returns the plain
    /// text and the word timings (relative to `base`, the line's
    /// own start, when a word tag has no explicit time of its own
    /// — word tags always carry one, so `base` is only a fallback).
    static func parseWords(_ text: String, base: Double) -> (String, [LyricWord]) {
        guard text.contains("<") else { return (text, []) }
        var plain = ""
        var words: [LyricWord] = []
        var index = text.startIndex
        var pendingTime: Double?
        while index < text.endIndex {
            if text[index] == "<",
               let close = text[index...].firstIndex(of: ">") {
                let tag = String(text[text.index(after: index)..<close])
                if let seconds = timeTag(tag) {
                    pendingTime = seconds
                }
                index = text.index(after: close)
            } else {
                let next = text[index...].firstIndex(of: "<") ?? text.endIndex
                let word = String(text[index..<next])
                if !word.isEmpty {
                    plain += word
                    words.append(LyricWord(time: pendingTime ?? base, text: word))
                    pendingTime = nil
                }
                index = next
            }
        }
        return (plain.trimmingCharacters(in: .whitespaces), words)
    }
}

// MARK: - Online lyric fetchers

/// One platform's public lyric endpoint. The three fetchers below
/// are the only network code in this file; everything else is pure
/// parsing. A fetcher throws `.noResource` when the service has no
/// lyric for the song (empty lyric, missing field, non-zero code)
/// — the loader then tries the next platform ID.
public enum OnlineLyrics {
    /// QQ: `c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg`,
    /// `lyric` field is LRC text. Verified live 2026-12-07
    /// (mid 0039MnYb0qxYhV, 68 lines).
    public static func qq(songID: String, session: URLSession) async throws -> Lyrics {
        var components = URLComponents(string: "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg")!
        components.queryItems = [
            URLQueryItem(name: "songmid", value: songID),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "nobase64", value: "1"),
            URLQueryItem(name: "g_tk", value: "5381"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 8)
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.fetchData(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root.jsonInt("code") == 0,
              let text = root.jsonString("lyric") else {
            throw SourceError.noResource
        }
        let lines = LyricParser.parseLRC(text)
        guard !lines.isEmpty else { throw SourceError.noResource }
        return Lyrics(lines: lines, sourceLabel: "QQ")
    }

    /// NetEase: `music.163.com/api/song/lyric`, `lrc.lyric` is
    /// LRC text; `yrc.lyric` (when present) is the word-timed
    /// variant and wins. Verified live 2026-12-07
    /// (id 2668397359, 65 lines).
    public static func netease(songID: String, session: URLSession) async throws -> Lyrics {
        var components = URLComponents(string: "https://music.163.com/api/song/lyric")!
        components.queryItems = [
            URLQueryItem(name: "id", value: songID),
            URLQueryItem(name: "lv", value: "-1"),
            URLQueryItem(name: "kv", value: "-1"),
            URLQueryItem(name: "tv", value: "-1"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 8)
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.fetchData(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SourceError.noResource
        }
        let yrc = root.jsonDict("yrc")?.jsonString("lyric") ?? ""
        let lrc = root.jsonDict("lrc")?.jsonString("lyric") ?? ""
        let text = yrc.isEmpty ? lrc : yrc
        let lines = LyricParser.parseLRC(text)
        guard !lines.isEmpty else { throw SourceError.noResource }
        return Lyrics(lines: lines, sourceLabel: "NetEase")
    }

    /// Kuwo: `m.kuwo.cn/newh5/singles/songinfoandlrc`, `data.lrclist`
    /// is `[{lineLyric, time}]` with `time` in seconds as a string.
    /// Shape per the public LX Music Kuwo source; NOT verified from
    /// this VM (the endpoint answers status 301 from datacenter IPs
    /// on 2026-12-07), so a failure here is expected on some
    /// networks and the loader moves on.
    public static func kuwo(songID: String, session: URLSession) async throws -> Lyrics {
        let bare = songID.replacingOccurrences(of: "MUSIC_", with: "")
        var components = URLComponents(string: "http://m.kuwo.cn/newh5/singles/songinfoandlrc")!
        components.queryItems = [URLQueryItem(name: "musicId", value: bare)]
        var request = URLRequest(url: components.url!, timeoutInterval: 8)
        request.setValue("https://www.kuwo.cn/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.fetchData(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root.jsonInt("status") == 200 else {
            throw SourceError.noResource
        }
        let list = root.jsonDict("data")?.jsonArray("lrclist") ?? []
        var lines: [LyricLine] = []
        for entry in list {
            guard let text = entry.jsonString("lineLyric"),
                  !text.trimmingCharacters(in: .whitespaces).isEmpty,
                  let time = entry.jsonDouble("time") ?? Double(entry.jsonString("time") ?? "") else { continue }
            lines.append(LyricLine(time: time, text: text))
        }
        guard !lines.isEmpty else { throw SourceError.noResource }
        return Lyrics(lines: lines.sorted { $0.time < $1.time }, sourceLabel: "Kuwo")
    }

    /// Fetch by platform, for a track's song ID on that platform.
    public static func fetch(platform: MusicPlatform, songID: String, session: URLSession) async throws -> Lyrics {
        switch platform {
        case .qq: return try await qq(songID: songID, session: session)
        case .netease: return try await netease(songID: songID, session: session)
        case .kuwo: return try await kuwo(songID: songID, session: session)
        case .migu, .ext: throw SourceError.noResource
        }
    }
}

// MARK: - Lyric loader

/// Loads a track's lyric: the user's mirrored (pasted/corrected)
/// lyric first, then the online lyric for each platform ID the
/// track carries, in platform order. Returns nil when no source
/// has one — a track without lyrics simply shows no lyric panel,
/// never an error.
public struct LyricsLoader {
    public let mirror: LyricsMirrorStore
    public let session: URLSession

    public init(mirror: LyricsMirrorStore, session: URLSession = .shared) {
        self.mirror = mirror
        self.session = session
    }

    public func load(track: PlaylistTrack) async -> Lyrics? {
        if let mirrored = await mirror.lyrics(for: track) {
            return mirrored
        }
        // The track's own platform first, then its other IDs.
        var platforms: [MusicPlatform] = []
        if let source = track.source, let platform = MusicPlatform(rawValue: source.rawValue) {
            platforms.append(platform)
        }
        for platform in (track.catalogIDs ?? [:]).keys where !platforms.contains(platform) {
            platforms.append(platform)
        }
        for platform in platforms {
            guard let songID = track.songID(for: platform) else { continue }
            if let lyrics = try? await OnlineLyrics.fetch(platform: platform, songID: songID, session: session) {
                return lyrics
            }
        }
        return nil
    }
}

// MARK: - Mirrored lyrics (Yingxia `MusicLyricsChoice` imported store)

/// The user's own lyrics, keyed by track identity (platform +
/// song ID, same key as FavoritesStore). Persisted as one JSON
/// file in the module's data directory — the same pattern as
/// PlaylistStore (atomic write, ISO-8601 dates, a corrupt file
/// reads as empty rather than crashing the plugin).
public struct MirroredLyrics: Codable, Sendable {
    /// track key → pasted/corrected LRC text.
    public var entries: [String: String]

    public init(entries: [String: String] = [:]) {
        self.entries = entries
    }
}

public actor LyricsMirrorStore {
    public let directory: URL
    private var fileURL: URL { directory.appendingPathComponent("lyrics-mirror.json") }

    public init(directory: URL) {
        self.directory = directory
    }

    /// Track identity, same key as FavoritesStore.trackKey.
    public static func trackKey(_ track: PlaylistTrack) -> String {
        "\(track.effectiveSource.rawValue):\(track.videoId)"
    }

    /// The mirrored lyric for a track, parsed, or nil.
    public func lyrics(for track: PlaylistTrack) -> Lyrics? {
        guard let text = load().entries[Self.trackKey(track)] else { return nil }
        let lines = LyricParser.parseLRC(text)
        guard !lines.isEmpty else { return nil }
        return Lyrics(lines: lines, sourceLabel: "", isMirrored: true)
    }

    /// The raw mirrored LRC text for the editor, or nil.
    public func rawText(for track: PlaylistTrack) -> String? {
        load().entries[Self.trackKey(track)]
    }

    /// Save (or replace) a mirrored lyric. Throws on a write
    /// failure; an empty text deletes the entry instead.
    public func save(_ text: String, for track: PlaylistTrack) throws {
        var mirrored = load()
        let key = Self.trackKey(track)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            mirrored.entries.removeValue(forKey: key)
        } else {
            mirrored.entries[key] = text
        }
        try save(mirrored)
    }

    /// Delete the mirrored lyric (back to the online lyric).
    public func remove(for track: PlaylistTrack) throws {
        var mirrored = load()
        mirrored.entries.removeValue(forKey: Self.trackKey(track))
        try save(mirrored)
    }

    public func load() -> MirroredLyrics {
        guard let data = try? Data(contentsOf: fileURL) else { return MirroredLyrics() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let mirrored = try? decoder.decode(MirroredLyrics.self, from: data) else {
            return MirroredLyrics()
        }
        return mirrored
    }

    private func save(_ mirrored: MirroredLyrics) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(mirrored)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }
}
