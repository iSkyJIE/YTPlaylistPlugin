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
// have no word timings. TTML (Yingxia's online-TTML path,
// `MusicOnlineTTML` / `MusicTimedLyrics`) is fetched separately
// by `TTMLLyricsSource` below (AMLL TTML DB, official service
// `https://api.amll.dev/v1/lyrics` or a `%s`/`%p` mirror) and
// parsed by `LyricParser.parseTTML`, which handles `<p begin/end>`
// and `<span begin/dur>` word timings plus `<br/>` line breaks.
// The loader tries TTML first only when the user enabled it, and
// any TTML failure silently falls back to the LRC path — TTML
// never takes away a lyric LRC could show.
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

    // MARK: TTML parsing (Yingxia `MusicTimedLyrics`, adapted)

    /// Parse TTML text (AMLL TTML DB) into timed lines. Each `<p>`
    /// becomes one line: its `begin` (or its first timed span's
    /// begin) is the line time; each `<span begin/dur>` (or
    /// `begin/end`) inside it becomes a word timing; `<br/>`
    /// becomes a newline inside the line's text. Times accept the
    /// TTML clock forms (`SS.s`, `MM:SS.ms`, `HH:MM:SS.ms`) and
    /// the suffixed forms (`500ms`, `12.5s`, `1m`, `1h`).
    /// Untimed paragraphs keep time 0. Paragraphs whose sung text
    /// is partly untimed keep their text but no word timings.
    /// Documents with a DOCTYPE/ENTITY declaration are rejected
    /// outright (XXE safety, as in Yingxia). Pure, covered by tests.
    public static func parseTTML(_ text: String) -> [LyricLine] {
        parseTTMLDetailed(text).map { $0.line }
    }

    /// The detailed form: each line plus whether it is timed (its
    /// `<p>` has a `begin`, or it has at least one timed word).
    /// The TTML fetcher requires every line timed and at least one
    /// line with words before it accepts a document.
    static func parseTTMLDetailed(_ text: String) -> [(line: LyricLine, timed: Bool)] {
        guard text.utf8.count <= 1_048_576,
              !text.localizedCaseInsensitiveContains("<!DOCTYPE"),
              !text.localizedCaseInsensitiveContains("<!ENTITY") else { return [] }
        var lines: [(line: LyricLine, timed: Bool)] = []
        var stack: [TTMLFrame] = []
        var paragraph: TTMLParagraph?
        var index = text.startIndex
        var sawRootClose = false
        var malformed = false

        /// A text fragment's word time comes from its innermost
        /// timed `<span>` only — never from the enclosing `<p>`:
        /// a `<p begin>` times the line, not its words (Yingxia
        /// passes span times down, paragraph times stay at the
        /// line level). A fragment with no timed span ancestor is
        /// untimed text.
        func effectiveBegin() -> Double? {
            for frame in stack.reversed() where frame.name == "span" {
                if let begin = frame.begin { return begin }
            }
            return nil
        }

        func suppressed() -> Bool {
            stack.contains { $0.suppressText }
        }

        func handleText(_ raw: String) {
            guard paragraph != nil, !suppressed() else { return }
            let decoded = decodeEntities(raw)
            if decoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if decoded.contains("\n") { return } // Indentation between tags.
                paragraph?.appendFragment(" ", begin: effectiveBegin())
                return
            }
            let collapsed = decoded.replacingOccurrences(of: "[\\t\\r\\n ]+", with: " ", options: .regularExpression)
            paragraph?.appendFragment(collapsed, begin: effectiveBegin())
        }

        while index < text.endIndex {
            if text[index] == "<" {
                guard let after = text.index(index, offsetBy: 1, limitedBy: text.endIndex), after < text.endIndex else { malformed = true; break }
                if text[after] == "!" {
                    if text[index...].hasPrefix("<!--") {
                        if let end = text[index...].range(of: "-->") {
                            index = end.upperBound
                            continue
                        }
                        malformed = true
                        break
                    }
                    malformed = true
                    break // Any other <!...>: not a lyric document.
                }
                if text[after] == "?" {
                    if let end = text[index...].range(of: "?>") {
                        index = end.upperBound
                        continue
                    }
                    malformed = true
                    break
                }
                guard let close = text[index...].firstIndex(of: ">") else { malformed = true; break }
                let inner = String(text[text.index(after: index)..<close])
                index = text.index(after: close)
                if inner.hasPrefix("/") {
                    let name = localName(String(inner.dropFirst()).trimmingCharacters(in: .whitespaces))
                    if name == "tt" { sawRootClose = true }
                    if name == "p", let done = paragraph?.finish() {
                        lines.append(done)
                        paragraph = nil
                    }
                    if stack.last?.name == name { stack.removeLast() }
                    continue
                }
                var body = inner
                let selfClosing = body.hasSuffix("/")
                if selfClosing { body = String(body.dropLast()) }
                let token = body.prefix(while: { !$0.isWhitespace }).description
                let name = localName(token)
                let attributes = parseTTMLAttributes(String(body.dropFirst(token.count)))
                if name == "br" {
                    paragraph?.appendFragment("\n", begin: effectiveBegin())
                    continue
                }
                let begin = attributes["begin"].flatMap(ttmlSeconds)
                var end = attributes["end"].flatMap(ttmlSeconds)
                if end == nil, let begin, let duration = attributes["dur"].flatMap(ttmlSeconds) {
                    end = begin + duration
                }
                let role = attributes["role"] ?? ""
                let suppress = name == "head" || name == "metadata"
                    || role == "x-translation" || role == "x-roman" || role == "x-romanization"
                if name == "p", paragraph == nil {
                    paragraph = TTMLParagraph(begin: begin)
                }
                if !selfClosing {
                    stack.append(TTMLFrame(name: name, begin: begin, end: end, suppressText: suppress))
                }
            } else {
                let next = text[index...].firstIndex(of: "<") ?? text.endIndex
                handleText(String(text[index..<next]))
                index = next
            }
        }
        // A document cut off mid-tag, or never closed at the
        // root, is rejected whole (Yingxia's XMLParser fails the
        // same way) — a truncated download must not surface as a
        // half lyric.
        guard !malformed, sawRootClose else { return [] }
        if let done = paragraph?.finish() {
            lines.append(done)
        }
        return lines.sorted { $0.line.time < $1.line.time }
    }

    /// A TTML time expression → seconds, or nil. Mirrors Yingxia's
    /// `MusicTTMLNode.seconds`: `HH:MM:SS.ms` / `MM:SS.ms`
    /// (minutes/seconds < 60, hours whole), or a plain number of
    /// seconds, or a suffixed `ms` / `h` / `m` / `s` value
    /// (`ms` is checked first — `500ms` ends in `s` too).
    public static func ttmlSeconds(_ raw: String) -> Double? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2 || parts.count == 3 {
            let values = parts.compactMap { Double($0) }
            guard values.count == parts.count,
                  values.allSatisfy({ $0.isFinite && $0 >= 0 }),
                  values.dropFirst().allSatisfy({ $0 < 60 }),
                  values.dropLast().allSatisfy({ $0.rounded() == $0 }) else { return nil }
            return values.reduce(0) { $0 * 60 + $1 }
        }
        for (unit, multiplier) in [("ms", 0.001), ("h", 3600.0), ("m", 60.0), ("s", 1.0)] where text.hasSuffix(unit) {
            guard let value = Double(text.dropLast(unit.count)), value.isFinite, value >= 0 else { return nil }
            return value * multiplier
        }
        guard let value = Double(text), value.isFinite, value >= 0 else { return nil }
        return value
    }

    /// Strip a namespace prefix (`tt:p` → `p`).
    static func localName(_ raw: String) -> String {
        raw.split(separator: ":").last.map(String.init) ?? raw
    }

    /// Parse `name="value"` / `name='value'` pairs out of a tag's
    /// remainder. Attribute names are namespace-stripped; values
    /// are entity-decoded.
    static func parseTTMLAttributes(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        var index = raw.startIndex
        while index < raw.endIndex {
            while index < raw.endIndex, raw[index].isWhitespace { index = raw.index(after: index) }
            guard index < raw.endIndex else { break }
            let nameStart = index
            while index < raw.endIndex, raw[index] != "=", raw[index] != "/" , !raw[index].isWhitespace {
                index = raw.index(after: index)
            }
            let name = String(raw[nameStart..<index])
            guard !name.isEmpty else { break }
            while index < raw.endIndex, raw[index].isWhitespace { index = raw.index(after: index) }
            guard index < raw.endIndex, raw[index] == "=" else { continue }
            index = raw.index(after: index)
            while index < raw.endIndex, raw[index].isWhitespace { index = raw.index(after: index) }
            guard index < raw.endIndex, raw[index] == "\"" || raw[index] == "'" else { continue }
            let quote = raw[index]
            index = raw.index(after: index)
            let valueStart = index
            while index < raw.endIndex, raw[index] != quote { index = raw.index(after: index) }
            let value = String(raw[valueStart..<index])
            if index < raw.endIndex { index = raw.index(after: index) }
            result[localName(name)] = decodeEntities(value)
        }
        return result
    }

    /// Decode XML entities (`&amp;` etc., plus `&#NN;` / `&#xHH;`).
    /// Unknown entities are left as-is.
    static func decodeEntities(_ raw: String) -> String {
        guard raw.contains("&") else { return raw }
        var out = ""
        var index = raw.startIndex
        while index < raw.endIndex {
            if raw[index] == "&" {
                let limit = raw.index(index, offsetBy: 10, limitedBy: raw.endIndex) ?? raw.endIndex
                if let semi = raw[index...].firstIndex(of: ";"), semi <= limit {
                    let entity = String(raw[raw.index(after: index)..<semi])
                    switch entity {
                    case "amp": out += "&"
                    case "lt": out += "<"
                    case "gt": out += ">"
                    case "quot": out += "\""
                    case "apos": out += "'"
                    default:
                        if entity.hasPrefix("#x") || entity.hasPrefix("#X"),
                           let code = UInt32(entity.dropFirst(2), radix: 16),
                           let scalar = UnicodeScalar(code) {
                            out.append(Character(scalar))
                        } else if entity.hasPrefix("#"),
                                  let code = UInt32(entity.dropFirst()),
                                  let scalar = UnicodeScalar(code) {
                            out.append(Character(scalar))
                        } else {
                            out += "&" + entity + ";"
                        }
                    }
                    index = raw.index(after: semi)
                    continue
                }
            }
            out.append(raw[index])
            index = raw.index(after: index)
        }
        return out
    }
}

// MARK: - TTML scanner state (private to this file)

/// One open TTML element on the scanner's stack.
private struct TTMLFrame {
    var name: String
    var begin: Double?
    var end: Double?
    /// True for `<head>` / `<metadata>` and for translation /
    /// romanization spans: their text is never sung text.
    var suppressText: Bool
}

/// One `<p>` being accumulated: its text, its word timings, and
/// whether any sung text in it had no timing.
private struct TTMLParagraph {
    var text = ""
    var words: [LyricWord] = []
    var hasUntimedText = false
    var begin: Double?

    mutating func appendFragment(_ fragment: String, begin: Double?) {
        text += fragment
        guard !fragment.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard let begin else {
            hasUntimedText = true
            return
        }
        if let last = words.last, last.time == begin {
            words[words.count - 1].text += fragment
        } else {
            words.append(LyricWord(time: begin, text: fragment))
        }
    }

    func finish() -> (line: LyricLine, timed: Bool)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var words = hasUntimedText ? [] : self.words
        if !words.isEmpty {
            // Each word is one sung token: edge whitespace in it
            // is only the separator to the next word, kept in the
            // line text, not in the word.
            words = words.map { word in
                var trimmed = word
                trimmed.text = word.text.trimmingCharacters(in: .whitespaces)
                return trimmed
            }
            words.removeAll { $0.text.isEmpty }
        }
        let time = begin ?? words.first?.time ?? 0
        let timed = begin != nil || !words.isEmpty
        return (LyricLine(time: time, text: trimmed, words: words), timed)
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

// MARK: - Online TTML lyrics (Yingxia `MusicOnlineTTML`, adapted)
//
// Word-timed lyrics from AMLL TTML DB
// (https://github.com/amll-dev/amll-ttml-db). Template source:
// Yingxia's `MusicOnlineTTML.swift` (read from upstream
// 2026-12-07) + `App/MusicOnlineLyricsSettings.swift`:
//   - Official service: `https://api.amll.dev/v1/lyrics`.
//     ID lookup is `GET /get?ncmMusicId=<id>` (NetEase) or
//     `GET /get?qqMusicId=<id>` (QQ); the answer is a JSON
//     envelope `{status, data: {lyrics: "<ttml…>"}}`. Title
//     search is `GET /search?musicName=<title>&pageSize=50`
//     (official service only, never a mirror — a mirror must
//     not silently receive metadata it was not given).
//   - Mirror: an HTTPS template containing `%s` for the song ID
//     and optional `%p` for `ncm-lyrics` / `qq-lyrics`.
//     A mirror answers raw TTML (no JSON envelope) and is only
//     ever asked by song ID.
//   - Order: QQ first when the track's own platform is QQ, else
//     NetEase first (Yingxia's rule); only QQ/NetEase IDs are
//     tried — AMLL knows no other platform's IDs.
//   - A document only counts when every line is timed and at
//     least one line has word timings (Yingxia's gate); anything
//     else is "missing" and the loader falls back to LRC.
//   - `enabled` is the settings switch (`onlineTTMLLyrics`):
//     when off, nothing is fetched and no ID/title is sent.
//
// Deviations from Yingxia, noted honestly: Yingxia's title search
// also requires the album to match; this plugin's tracks often
// carry no album, so the album check applies only when the track
// has one. The in-memory cache (128 entries / 8 MB) is not
// reproduced — the loader's caller can re-request, and a miss is
// cheap. The QQ-MID → numeric-ID resolution step is not
// reproduced: this plugin's QQ IDs are already the IDs the
// catalogs return.

public struct TTMLLyricsSource: Sendable {
    /// The official AMLL service base (no trailing slash).
    public static let officialServiceBase = "https://api.amll.dev/v1/lyrics"
    private static let jsonLimit = 2 * 1_024 * 1_024
    private static let ttmlLimit = 1 * 1_024 * 1_024
    private static let timeout: TimeInterval = 8

    /// The settings switch. Off = never fetch.
    public let enabled: Bool
    /// The mirror template (`%s` / `%p`), or nil for the official
    /// service. An empty/whitespace-only value is treated as nil.
    public let mirrorTemplate: String?
    public let session: URLSession

    public init(enabled: Bool, mirrorTemplate: String? = nil, session: URLSession = .shared) {
        self.enabled = enabled
        if let template = mirrorTemplate?.trimmingCharacters(in: .whitespacesAndNewlines), !template.isEmpty {
            self.mirrorTemplate = template
        } else {
            self.mirrorTemplate = nil
        }
        self.session = session
    }

    /// The TTML lyric for a track, or nil on any failure (no
    /// network, no match, bad parse — the caller falls back to
    /// LRC). Never throws, never returns a partial lyric.
    public func lyrics(for track: PlaylistTrack) async -> Lyrics? {
        guard enabled else { return nil }
        if let template = mirrorTemplate {
            guard Self.isValidMirrorTemplate(template) else { return nil }
            for (platform, songID) in Self.orderedIDs(for: track) {
                guard let url = Self.mirrorURL(songID: songID, platform: platform, template: template) else { continue }
                switch await fetchTTML(url: url) {
                case .found(let lyrics): return lyrics
                case .missing: continue
                case .unavailable: return nil
                }
            }
            return nil
        }
        for (platform, songID) in Self.orderedIDs(for: track) {
            let url = Self.officialGetURL(songID: songID, platform: platform)
            switch await fetchEnvelope(url: url) {
            case .found(let lyrics): return lyrics
            case .missing: continue
            case .unavailable: continue
            }
        }
        guard Self.canSearch(track) else { return nil }
        switch await search(track: track) {
        case .found(let lyrics): return lyrics
        case .missing, .unavailable: return nil
        }
    }

    // MARK: URL templates (pure)

    /// A mirror template is valid when empty (official service) or
    /// an HTTPS URL containing `%s`, ≤ 2048 bytes, with no user,
    /// password or fragment (Yingxia's rule, verbatim).
    public static func isValidMirrorTemplate(_ value: String) -> Bool {
        let template = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if template.isEmpty { return true }
        guard template.utf8.count <= 2_048, template.contains("%s") else { return false }
        let sample = template.replacingOccurrences(of: "%s", with: "123")
            .replacingOccurrences(of: "%p", with: "ncm-lyrics")
        guard sample.removingPercentEncoding != nil,
              let url = URLComponents(string: sample), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.fragment == nil, url.url != nil else { return false }
        return true
    }

    /// Fill a mirror template: `%s` is the song ID (encoded as one
    /// URL component, so a malformed catalog ID cannot smuggle in
    /// a `/` or `?`), `%p` is `ncm-lyrics` or `qq-lyrics`.
    public static func mirrorURL(songID: String, platform: MusicPlatform, template: String) -> URL? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let id = songID.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        let filled = template.replacingOccurrences(of: "%s", with: id)
            .replacingOccurrences(of: "%p", with: platform == .netease ? "ncm-lyrics" : "qq-lyrics")
        return URL(string: filled)
    }

    /// Official ID lookup: `/get?ncmMusicId=` or `/get?qqMusicId=`.
    public static func officialGetURL(songID: String, platform: MusicPlatform) -> URL {
        var components = URLComponents(string: officialServiceBase + "/get")!
        components.queryItems = [
            URLQueryItem(name: platform == .netease ? "ncmMusicId" : "qqMusicId", value: songID),
        ]
        return components.url!
    }

    /// Official ID lookup by the AMLL record id: `/get?id=`.
    public static func officialGetByRecordID(_ recordID: String) -> URL {
        var components = URLComponents(string: officialServiceBase + "/get")!
        components.queryItems = [URLQueryItem(name: "id", value: recordID)]
        return components.url!
    }

    /// Official title search: `/search?musicName=&pageSize=50`.
    public static func officialSearchURL(title: String) -> URL {
        var components = URLComponents(string: officialServiceBase + "/search")!
        components.queryItems = [
            URLQueryItem(name: "musicName", value: title),
            URLQueryItem(name: "pageSize", value: "50"),
        ]
        return components.url!
    }

    /// The track's QQ/NetEase IDs in lookup order: QQ first when
    /// the track's own platform is QQ, else NetEase first.
    public static func orderedIDs(for track: PlaylistTrack) -> [(platform: MusicPlatform, songID: String)] {
        let order: [MusicPlatform] = track.source == .qq ? [.qq, .netease] : [.netease, .qq]
        var ids: [(platform: MusicPlatform, songID: String)] = []
        for platform in order {
            if let songID = track.songID(for: platform), !songID.isEmpty {
                ids.append((platform, songID))
            }
        }
        return ids
    }

    /// Whether a title search is possible: a title and an artist
    /// (both normalizing to something). The album check in
    /// `searchMatchID` applies only when the track has an album.
    public static func canSearch(_ track: PlaylistTrack) -> Bool {
        !MusicMatching.normalize(track.title).isEmpty
            && !(track.artist.map(MusicMatching.normalize) ?? "").isEmpty
    }

    // MARK: Envelope parsing (pure)

    private enum EnvelopeOutcome {
        case lyrics(String)
        case missing
        case unavailable
    }

    /// Parse the official service's JSON envelope
    /// `{status, data: {lyrics}}`: `status` 404/400 or an empty
    /// lyric is "missing"; any other non-200 status or unparsable
    /// JSON is "unavailable".
    private static func parseEnvelope(_ data: Data) -> EnvelopeOutcome {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .unavailable
        }
        let status = root.jsonInt("status")
        if status == 404 || status == 400 { return .missing }
        if let status, status != 200 { return .unavailable }
        guard let text = root.jsonDict("data")?.jsonString("lyrics"), !text.isEmpty else {
            return .missing
        }
        return .lyrics(text)
    }

    /// The TTML text inside an envelope, or nil (missing or
    /// unavailable alike — use `parseEnvelope` when the
    /// distinction matters).
    public static func envelopeLyrics(from data: Data) -> String? {
        if case .lyrics(let text) = parseEnvelope(data) { return text }
        return nil
    }

    /// Parse a TTML document into a lyric, applying Yingxia's
    /// acceptance gate: every line timed and at least one line
    /// with word timings. Returns nil for a document that fails
    /// the gate — the caller treats that as "no match".
    public static func lyricsFromTTML(_ text: String) -> Lyrics? {
        let detailed = LyricParser.parseTTMLDetailed(text)
        guard !detailed.isEmpty,
              detailed.allSatisfy({ $0.timed }),
              detailed.contains(where: { !$0.line.words.isEmpty }) else { return nil }
        return Lyrics(lines: detailed.map { $0.line }, sourceLabel: "AMLL TTML DB")
    }

    /// The AMLL record id matching a track in a `/search` answer,
    /// or nil. A match needs the normalized title to equal, the
    /// normalized artist to be among the record's artists, and —
    /// when the track names an album — the normalized album to be
    /// among the record's albums. The page must be complete
    /// (fewer than 50 items, or the pagination says there is no
    /// next page) and the matches must all share one record id;
    /// two different records fitting the same metadata need a
    /// catalog ID to disambiguate, which a title search has not
    /// got. Pure, covered by tests.
    public static func searchMatchID(from data: Data, track: PlaylistTrack) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root.jsonDict("data"),
              let items = payload.jsonArray("items") else { return nil }
        guard isCompletePage(items: items, pagination: payload.jsonDict("pagination")) else { return nil }
        let title = MusicMatching.normalize(track.title)
        let artist = track.artist.map(MusicMatching.normalize) ?? ""
        let album = track.album.map(MusicMatching.normalize) ?? ""
        var matched: Set<String> = []
        for item in items {
            guard let id = identifier(item["id"]), !id.isEmpty else { continue }
            let names = (item["musicNames"] as? [Any] ?? []).compactMap { $0 as? String }
            let artists = (item["artistNames"] as? [Any] ?? []).compactMap { $0 as? String }
            let albums = (item["albumNames"] as? [Any] ?? []).compactMap { $0 as? String }
            guard names.contains(where: { MusicMatching.normalize($0) == title }),
                  artists.contains(where: { MusicMatching.normalize($0) == artist }),
                  album.isEmpty || albums.contains(where: { MusicMatching.normalize($0) == album }) else { continue }
            matched.insert(id)
        }
        guard matched.count == 1, let id = matched.first else { return nil }
        return id
    }

    /// A search page is complete when it holds fewer than 50 items
    /// or its pagination says there is no next page (Yingxia's
    /// rule). An id that is a JSON number decodes to its digits.
    static func identifier(_ value: Any?) -> String? {
        switch value {
        case let text as String: return text
        case let number as NSNumber: return number.stringValue
        default: return nil
        }
    }

    private static func isCompletePage(items: [[String: Any]], pagination: [String: Any]?) -> Bool {
        guard items.count <= 50 else { return false }
        if let pagination {
            if pagination["hasMore"] as? Bool == true
                || pagination["hasNext"] as? Bool == true
                || pagination["hasNextPage"] as? Bool == true { return false }
            if let total = pagination.jsonInt("total"), total != items.count { return false }
            if let page = pagination.jsonInt("page"), page != 1 { return false }
            if let pages = pagination.jsonInt("totalPages"), pages > 1 { return false }
            if pagination["hasMore"] as? Bool == false
                || pagination["hasNext"] as? Bool == false
                || pagination["hasNextPage"] as? Bool == false
                || pagination.jsonInt("total") == items.count { return true }
        }
        return items.count < 50
    }

    // MARK: Fetching (private)

    private enum FetchResult {
        case found(Lyrics)
        case missing
        case unavailable
    }

    /// Fetch a mirror URL: raw TTML, no JSON envelope.
    private func fetchTTML(url: URL) async -> FetchResult {
        let request = URLRequest(url: url, timeoutInterval: Self.timeout)
        let data: Data
        let response: URLResponse
        do {
            let fetched = try await session.fetchData(for: request)
            data = fetched.0
            response = fetched.1
        } catch {
            return .unavailable
        }
        guard let http = response as? HTTPURLResponse else { return .unavailable }
        if http.statusCode == 404 || http.statusCode == 400 || http.statusCode == 204 { return .missing }
        guard (200..<300).contains(http.statusCode), data.count <= Self.ttmlLimit,
              let text = String(data: data, encoding: .utf8),
              let lyrics = Self.lyricsFromTTML(text) else { return .unavailable }
        return .found(lyrics)
    }

    /// Fetch an official `/get` URL: JSON envelope, then TTML.
    private func fetchEnvelope(url: URL) async -> FetchResult {
        let request = URLRequest(url: url, timeoutInterval: Self.timeout)
        let data: Data
        let response: URLResponse
        do {
            let fetched = try await session.fetchData(for: request)
            data = fetched.0
            response = fetched.1
        } catch {
            return .unavailable
        }
        guard let http = response as? HTTPURLResponse else { return .unavailable }
        if http.statusCode == 404 || http.statusCode == 400 || http.statusCode == 204 { return .missing }
        guard (200..<300).contains(http.statusCode), data.count <= Self.jsonLimit else { return .unavailable }
        switch Self.parseEnvelope(data) {
        case .lyrics(let text):
            guard let lyrics = Self.lyricsFromTTML(text) else { return .missing }
            return .found(lyrics)
        case .missing: return .missing
        case .unavailable: return .unavailable
        }
    }

    /// Official title search, then one `/get?id=` for the single
    /// matching record. Mirrors only ever get IDs, never this.
    private func search(track: PlaylistTrack) async -> FetchResult {
        let request = URLRequest(url: Self.officialSearchURL(title: track.title), timeoutInterval: Self.timeout)
        let data: Data
        let response: URLResponse
        do {
            let fetched = try await session.fetchData(for: request)
            data = fetched.0
            response = fetched.1
        } catch {
            return .unavailable
        }
        guard let http = response as? HTTPURLResponse else { return .unavailable }
        if http.statusCode == 404 { return .missing }
        guard (200..<300).contains(http.statusCode), data.count <= Self.jsonLimit else { return .unavailable }
        guard let recordID = Self.searchMatchID(from: data, track: track) else { return .missing }
        return await fetchEnvelope(url: Self.officialGetByRecordID(recordID))
    }
}

// MARK: - Lyric loader

/// Loads a track's lyric: the user's mirrored (pasted/corrected)
/// lyric first, then the online TTML lyric when a TTML source is
/// configured (see `TTMLLyricsSource` — only when the user enabled
/// online TTML lyrics; any TTML failure silently falls through),
/// then the online LRC lyric for each platform ID the track
/// carries, in platform order, and finally a keyword-search
/// fallback for tracks with no usable platform IDs at all
/// (YouTube / Spotify-matched / sourced tracks whose IDs failed):
/// search "title artist" on the catalogs and take the lyric of
/// the first result that is the same recording — never a wrong
/// song's lyric. Returns nil when no source has one — a track
/// without lyrics simply shows no lyric panel, never an error.
public struct LyricsLoader {
    public let mirror: LyricsMirrorStore
    public let session: URLSession
    /// The TTML source, or nil when online TTML lyrics are off.
    /// The plugin layer builds it from settings
    /// (`onlineTTMLLyrics` + `ttmlMirrorURL`); a nil source means
    /// the LRC path runs exactly as before.
    public let ttml: TTMLLyricsSource?
    /// Keyword-search catalogs for the ID-less fallback. Defaults
    /// to NetEase + QQ built from `session`; tests pass stubs so
    /// no network runs.
    public let catalogs: [any MusicCatalogSource]
    /// Lyric fetch for a platform song ID. Defaults to
    /// `OnlineLyrics.fetch`; tests pass a stub so no network runs.
    public let lyricFetch: @Sendable (MusicPlatform, String) async throws -> Lyrics

    public init(
        mirror: LyricsMirrorStore,
        session: URLSession = .shared,
        ttml: TTMLLyricsSource? = nil,
        catalogs: [any MusicCatalogSource]? = nil,
        lyricFetch: (@Sendable (MusicPlatform, String) async throws -> Lyrics)? = nil
    ) {
        self.mirror = mirror
        self.session = session
        self.ttml = ttml
        self.catalogs = catalogs ?? [NeteaseMusicCatalog(session: session), QQMusicCatalog(session: session)]
        self.lyricFetch = lyricFetch ?? { [session] platform, songID in
            try await OnlineLyrics.fetch(platform: platform, songID: songID, session: session)
        }
    }

    public func load(track: PlaylistTrack) async -> Lyrics? {
        if let mirrored = await mirror.lyrics(for: track) {
            return mirrored
        }
        if let ttml, let lyrics = await ttml.lyrics(for: track) {
            return lyrics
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
            if let lyrics = try? await lyricFetch(platform, songID) {
                return lyrics
            }
        }
        // No ID worked (or there was no ID to try): keyword search.
        if let lyrics = await keywordFallback(track: track) {
            return lyrics
        }
        return nil
    }

    /// Keyword-search fallback: the cleaned primary title alone
    /// first, then title + singer when a usable singer is known.
    /// Never the raw messy title, never the channel name. QQ first
    /// when the track's own source is QQ, else NetEase first. Any
    /// search failure just means no lyric; a candidate that is not
    /// the same recording never lends its lyric.
    private func keywordFallback(track: PlaylistTrack) async -> Lyrics? {
        let primary = Self.primaryTitle(for: track.title)
        guard !MusicMatching.normalize(primary).isEmpty else { return nil }
        for query in Self.searchQueries(for: track, primaryTitle: primary) {
            for catalog in orderedFallbackCatalogs(for: track) {
                guard let results = try? await catalog.search(query, page: 1) else { continue }
                if let lyrics = await bestMatch(from: Array(results.prefix(5)), track: track, catalog: catalog) {
                    return lyrics
                }
            }
        }
        return nil
    }

    /// The best lyric among one search page's candidates. Title
    /// and version tags must match; then a usable artist signal
    /// takes the first artist-matching candidate with a close
    /// duration, while no artist signal takes the nearest by
    /// duration within 45 s — versions of one song run long or
    /// short, and the 3 s veto would kill them all. Nil when
    /// nothing qualifies.
    private func bestMatch(from candidates: [PlaylistTrack], track: PlaylistTrack, catalog: any MusicCatalogSource) async -> Lyrics? {
        let gated = candidates.filter { Self.titleAndVersionMatch(track: track, candidate: $0) }
        guard !gated.isEmpty else { return nil }
        if Self.artistSignal(for: track).hasSignal {
            for candidate in gated where Self.isLyricMatch(track: track, candidate: candidate) {
                guard let songID = candidate.songID(for: catalog.platform) else { continue }
                if let lyrics = try? await lyricFetch(catalog.platform, songID) { return lyrics }
            }
            return nil
        }
        let ranked = gated.compactMap { candidate -> (PlaylistTrack, Double)? in
            guard let trackDuration = track.durationSeconds,
                  let candidateDuration = candidate.durationSeconds else { return nil }
            return (candidate, abs(trackDuration - candidateDuration))
        }.sorted { $0.1 < $1.1 }
        guard let (best, diff) = ranked.first, diff <= 45 else { return nil }
        guard let songID = best.songID(for: catalog.platform) else { return nil }
        return try? await lyricFetch(catalog.platform, songID)
    }

    /// Search queries, cleanest first: the cleaned primary title
    /// alone, then title + singer when a usable singer is known.
    /// Never the raw messy title, never the channel name.
    private static func searchQueries(for track: PlaylistTrack, primaryTitle: String) -> [String] {
        var queries = [primaryTitle]
        if let singer = usableSinger(for: track) {
            let combined = "\(primaryTitle) \(singer)"
            if combined != primaryTitle { queries.append(combined) }
        }
        return queries
    }

    /// The singer to refine a search with: the artist split out of
    /// an "Artist - Title" title, or the artist field when the title
    /// did not come from 《》 and the track is not YouTube-originated
    /// (a YouTube artist field is the channel/uploader, not the
    /// singer). Nil when there is no usable singer.
    private static func usableSinger(for track: PlaylistTrack) -> String? {
        if extractBookTitle(from: track.title) != nil { return nil }
        let stripped = stripVideoSuffix(from: track.title)
        if let split = splitArtistTitle(from: stripped) {
            let artist = split.artist.trimmingCharacters(in: .whitespaces)
            if !artist.isEmpty { return artist }
        }
        if track.effectiveSource != .youtube,
           let artist = track.artist?.trimmingCharacters(in: .whitespaces), !artist.isEmpty {
            return artist
        }
        return nil
    }

    /// Fallback catalog order: QQ first when the track's own source
    /// is QQ, else NetEase first; anything else keeps its place
    /// after those two.
    private func orderedFallbackCatalogs(for track: PlaylistTrack) -> [any MusicCatalogSource] {
        let qqFirst = track.source == .qq
        func rank(_ platform: MusicPlatform) -> Int {
            if platform == .qq { return qqFirst ? 0 : 1 }
            if platform == .netease { return qqFirst ? 1 : 0 }
            return 2
        }
        return catalogs.sorted { rank($0.platform) < rank($1.platform) }
    }

    /// Whether a search candidate may lend its lyric to the track.
    ///
    /// Title: the candidate's normalized title must equal one of
    /// the track's title forms — the 《》 song title, the first
    /// " | " segment, the song title split out of an
    /// "Artist - Title" YouTube title, or the raw title with
    /// video/quality tags stripped. Artist: when the track carries
    /// a usable artist signal (its artist field or a split-out
    /// artist, and the title did not come from 《》), the
    /// candidate's artist must equal it — a named artist that
    /// differs is a contradiction, not a missing signal, and no
    /// duration rescues it. When the title came from 《》, the
    /// artist field is the uploader channel, not a singer, so
    /// there is no artist signal at all: versions of the same
    /// song run long or short, so the closest duration within
    /// 45 s counts (the 3 s veto would kill them all). Strong
    /// version tags must agree; with a real artist signal the
    /// durations must still agree within 3 s.
    static func isLyricMatch(track: PlaylistTrack, candidate: PlaylistTrack) -> Bool {
        guard titleAndVersionMatch(track: track, candidate: candidate) else { return false }
        let signal = artistSignal(for: track)
        let candidateArtist = MusicMatching.normalize(candidate.artist ?? "")
        // The equality is still tried (a candidate naming the
        // channel or the split artist counts), but it never gates
        // the match when there is no usable signal.
        let artistMatches = !candidateArtist.isEmpty && signal.names.contains(candidateArtist)
        let durationDiff: Double? = {
            guard let da = track.durationSeconds, let db = candidate.durationSeconds else { return nil }
            return abs(da - db)
        }()
        if signal.hasSignal {
            guard artistMatches else { return false }
            if let diff = durationDiff, diff > 3 { return false }
            return true
        }
        // No usable artist signal: durations are the only
        // evidence, and both must be known.
        guard let diff = durationDiff, diff <= 45 else { return false }
        return true
    }

    /// Title + version gate shared by the matcher and the ranker:
    /// the candidate's normalized title must equal one of the
    /// track's title forms, and strong version tags must agree.
    /// Pure.
    static func titleAndVersionMatch(track: PlaylistTrack, candidate: PlaylistTrack) -> Bool {
        let candidateTitle = MusicMatching.normalize(candidate.title)
        guard !candidateTitle.isEmpty,
              titleCandidates(for: track.title).contains(where: { MusicMatching.normalize($0) == candidateTitle }) else { return false }
        let tagsA = MusicVersionTag.tags(in: track.title)
        let tagsB = MusicVersionTag.tags(in: candidate.title)
        if tagsA.intersection(MusicVersionTag.strong) != tagsB.intersection(MusicVersionTag.strong) { return false }
        if !tagsA.isEmpty, !tagsB.isEmpty, tagsA != tagsB { return false }
        return true
    }

    /// The artist evidence for a track: whether the artist field
    /// or a split-out artist is a usable singer signal, and the
    /// normalized names to compare against. A 《》 title means the
    /// artist field is the uploader channel and the split is
    /// description punctuation, not a singer — no signal. Pure.
    private static func artistSignal(for track: PlaylistTrack) -> (hasSignal: Bool, names: [String]) {
        let trackArtist = MusicMatching.normalize(track.artist ?? "")
        let splitArtist = splitArtistTitle(from: stripVideoSuffix(from: track.title))
            .map { MusicMatching.normalize($0.artist) } ?? ""
        let names = [trackArtist, splitArtist].filter { !$0.isEmpty }
        let hasSignal = extractBookTitle(from: track.title) == nil && !names.isEmpty
        return (hasSignal, names)
    }

    /// The song title inside 《...》 in a Chinese video title
    /// ("《不能成情人》- 深情粤语女声翻唱 | …" → "不能成情人").
    /// Chinese uploaders put the song name in 《》; the rest is
    /// description, singer notes and quality tags. Pure.
    private static func extractBookTitle(from title: String) -> String? {
        guard let open = title.firstIndex(of: "《"),
              let close = title[open...].firstIndex(of: "》"),
              close > title.index(after: open) else { return nil }
        let inner = title[title.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
        return inner.isEmpty ? nil : inner
    }

    /// The cleaned primary title to search with: the 《》 song
    /// title first; else the song part of the first " | " segment
    /// (or that segment itself); else the song title split out of
    /// an "Artist - Title" title; else the raw title with
    /// video/quality tags stripped. Pure.
    private static func primaryTitle(for title: String) -> String {
        if let book = extractBookTitle(from: title) { return book }
        let stripped = stripVideoSuffix(from: title)
        if stripped.contains(" | ") {
            let first = stripped.components(separatedBy: " | ").first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            if let split = splitArtistTitle(from: first) { return split.title }
            return first
        }
        if let split = splitArtistTitle(from: stripped) { return split.title }
        return stripped
    }

    /// The track's title forms, in order, deduped by normalized
    /// form, empties dropped: the 《》 song title; the first
    /// " | " segment with trailing video/quality tags stripped;
    /// the song title split out of an "Artist - Title" title;
    /// the raw title with trailing video/quality tags stripped.
    /// A candidate matches when its normalized title equals any
    /// of these. Pure.
    private static func titleCandidates(for title: String) -> [String] {
        var forms: [String] = []
        func add(_ form: String) {
            let trimmed = form.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return }
            let normalized = MusicMatching.normalize(trimmed)
            guard !normalized.isEmpty else { return }
            guard !forms.contains(where: { MusicMatching.normalize($0) == normalized }) else { return }
            forms.append(trimmed)
        }
        if let book = extractBookTitle(from: title) { add(book) }
        if title.contains(" | ") {
            let first = title.components(separatedBy: " | ").first ?? ""
            add(stripVideoSuffix(from: first))
        }
        let stripped = stripVideoSuffix(from: title)
        if let split = splitArtistTitle(from: stripped) { add(split.title) }
        add(stripped)
        return forms
    }

    /// Bracketed video tags at the end of a YouTube title
    /// ("(Official Video)", "[Official MV]", "(Lyrics)", …),
    /// lowercased for comparison. A version tag such as "(Live)"
    /// is NOT here — it stays for the strong-tag rule.
    private static let videoSuffixTags: Set<String> = [
        "official video", "official audio", "official music video",
        "official mv", "official lyric video", "official lyrics",
        "music video", "lyrics", "lyric video", "audio",
    ]

    /// Quality/format tokens that mark a trailing bracket group
    /// as a tag, not a title ("(High-Quality Audio)", "(4K)",
    /// "(HD)"). Short tokens match as whole words, so
    /// "(Childhood)" or "(Behind the Scenes)" does not strip;
    /// the "high-quality" phrase matches as a substring.
    private static let qualityTokens: Set<String> = ["hq", "4k", "8k", "hd", "uhd"]

    /// Whether a lowercased bracket inner text is a quality /
    /// format tag. Pure.
    private static func isQualityTag(_ inner: String) -> Bool {
        if inner.contains("high-quality") || inner.contains("high quality") { return true }
        let words = inner.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return words.contains { qualityTokens.contains(String($0)) }
    }

    /// The title with trailing video/quality tags removed,
    /// repeatedly ("晴天 (Official Video)" → "晴天",
    /// "晴天 (High-Quality Audio)" → "晴天"). Pure.
    private static func stripVideoSuffix(from title: String) -> String {
        var text = title.trimmingCharacters(in: .whitespaces)
        while let stripped = stripOneTrailingVideoTag(from: text) {
            text = stripped
        }
        return text
    }

    /// One trailing bracketed group removed when its inner text is
    /// a video tag or a quality/format tag; nil when the title
    /// does not end in a bracketed group or the group is not a
    /// tag. Pure.
    private static func stripOneTrailingVideoTag(from title: String) -> String? {
        let text = title.trimmingCharacters(in: .whitespaces)
        guard let last = text.unicodeScalars.last, MusicBrackets.isCloser(last) else { return nil }
        var depth = 0
        var openerIndex: String.Index?
        var idx = text.endIndex
        while idx > text.startIndex {
            idx = text.index(before: idx)
            guard let scalar = text[idx].unicodeScalars.first else { continue }
            if MusicBrackets.isCloser(scalar) {
                depth += 1
            } else if MusicBrackets.isOpener(scalar) {
                depth -= 1
                if depth == 0 {
                    openerIndex = idx
                    break
                }
            }
        }
        guard let opener = openerIndex else { return nil }
        let inner = text[text.index(after: opener)..<text.index(before: text.endIndex)]
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        guard videoSuffixTags.contains(inner) || isQualityTag(inner) else { return nil }
        return text[..<opener].trimmingCharacters(in: .whitespaces)
    }

    /// Artist–title separators in a YouTube title ("周杰伦 - 晴天",
    /// "周杰伦：晴天", "晴天 | 周杰伦"). Dashes only count with
    /// spaces around them (" - "), so "G-Dragon" does not split;
    /// ":" and "|" count bare (segments are trimmed).
    private static let artistTitleSeparators: [String] = [
        " - ", " – ", " — ", "：", ":", "|", "／", " / ",
    ]

    /// Split an "Artist - Title" title into artist and song
    /// title: the first segment is the artist, the last the song.
    /// Nil when there is no separator outside brackets, so
    /// "晴天 (Live: 现场版)" does not split. Pure.
    private static func splitArtistTitle(from title: String) -> (artist: String, title: String)? {
        var segments: [String] = []
        var depth = 0
        var segmentStart = title.startIndex
        var idx = title.startIndex
        while idx < title.endIndex {
            guard let scalar = title[idx].unicodeScalars.first else {
                idx = title.index(after: idx)
                continue
            }
            if MusicBrackets.isOpener(scalar) {
                depth += 1
            } else if MusicBrackets.isCloser(scalar) {
                depth = max(0, depth - 1)
            } else if depth == 0 {
                var matched: String?
                for separator in artistTitleSeparators where title[idx...].hasPrefix(separator) {
                    matched = separator
                    break
                }
                if let separator = matched {
                    segments.append(String(title[segmentStart..<idx]))
                    idx = title.index(idx, offsetBy: separator.count)
                    segmentStart = idx
                    continue
                }
            }
            idx = title.index(after: idx)
        }
        segments.append(String(title[segmentStart..<title.endIndex]))
        let trimmed = segments
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard trimmed.count >= 2 else { return nil }
        return (artist: trimmed.first!, title: trimmed.last!)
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
