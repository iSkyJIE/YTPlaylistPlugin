import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - My Lyrics Server (Yingxia `MusicLyricsAPI`,
// `Sources/TVCore/MusicLyricsAPI.swift`, adapted)
//
// A lyrics server the listener runs themselves, such as LrcApi
// or an LRCLIB-style service: asked by title, artist, album and
// length, it answers LRC text, TTML, or JSON holding either. Off
// until switched on; HTTPS only. Ported from Yingxia
// `MusicLyricsAPISettings` (`:5-76`) and `MusicLyricsAPISource`
// (`:79-172`). Adaptation: Yingxia builds the URL from a
// `MusicTrack` (title, `artists: [String]`, `album: String?`,
// `duration: Double?`); Aloha's `PlaylistTrack` carries one
// `artist: String?` and `durationSeconds: Double?` instead.

/// The listener's own lyrics server settings (Yingxia
/// `MusicLyricsAPISettings`,
/// `Sources/TVCore/MusicLyricsAPI.swift:5-30`). Persistence is
/// the plugin's `PluginSettings` (`lyricsAPIEnabled` /
/// `lyricsAPIAddress`); this struct only validates and builds
/// the per-song URL.
public struct MusicLyricsAPISettings: Equatable, Sendable {
    public static let enabledKey = "aloha.musicLyricsAPIEnabled"
    public static let addressKey = "aloha.musicLyricsAPIAddress"
    public var enabled: Bool
    /// An HTTPS address. `{title}`, `{artist}`, `{album}` and
    /// `{duration}` (whole seconds) are filled in where they
    /// appear; an address without any gets them as `title`,
    /// `artist`, `album` and `duration` query items, as LrcApi's
    /// `/lyrics` and `/jsonapi` read them.
    public var address: String

    public init(enabled: Bool = false, address: String = "") {
        self.enabled = enabled
        self.address = address
    }

    /// In use: on, with an address that passes `isValidAddress`.
    public var isActive: Bool { enabled && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && Self.isValidAddress(address) }

    static let placeholders = ["{title}", "{artist}", "{album}", "{duration}"]

    /// HTTPS, a host, no user name or password in it, no
    /// fragment, at most 2 KB.
    public static func isValidAddress(_ value: String) -> Bool {
        let address = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, address.utf8.count <= 2_048 else { return false }
        var sample = address
        for placeholder in placeholders { sample = sample.replacingOccurrences(of: placeholder, with: "x") }
        guard let url = URLComponents(string: sample), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil, url.fragment == nil, url.url != nil else { return false }
        return true
    }

    /// The address asked for one song, or nil when the address
    /// isn't valid.
    public func url(for track: PlaylistTrack) -> URL? {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidAddress(address) else { return nil }
        let title = track.title, artist = track.artist ?? "", album = track.album ?? ""
        let duration = track.durationSeconds.map { String(Int($0.rounded())) } ?? ""
        if Self.placeholders.contains(where: address.contains) {
            func encoded(_ value: String) -> String {
                var allowed = CharacterSet.urlQueryAllowed
                allowed.remove(charactersIn: "&=+?#/")
                return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
            }
            let filled = address.replacingOccurrences(of: "{title}", with: encoded(title))
                .replacingOccurrences(of: "{artist}", with: encoded(artist))
                .replacingOccurrences(of: "{album}", with: encoded(album))
                .replacingOccurrences(of: "{duration}", with: duration)
            guard let url = URL(string: filled), url.scheme?.lowercased() == "https" else { return nil }
            return url
        }
        guard var components = URLComponents(string: address) else { return nil }
        var items = components.queryItems ?? []
        items.append(URLQueryItem(name: "title", value: title))
        if !artist.isEmpty { items.append(URLQueryItem(name: "artist", value: artist)) }
        if !album.isEmpty { items.append(URLQueryItem(name: "album", value: album)) }
        if !duration.isEmpty { items.append(URLQueryItem(name: "duration", value: duration)) }
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }
}

/// Asks the listener's own lyrics server for one song. Short
/// timeout, small answers, nothing kept (Yingxia
/// `MusicLyricsAPISource`,
/// `Sources/TVCore/MusicLyricsAPI.swift:79-113`).
public struct MusicLyricsAPISource: Sendable {
    static let limit = 512 * 1_024
    static let timeout: TimeInterval = 5
    let settings: MusicLyricsAPISettings
    let session: URLSession

    public init(settings: MusicLyricsAPISettings, session: URLSession = .shared) {
        self.settings = settings; self.session = session
    }

    public func lyrics(for track: PlaylistTrack) async -> Lyrics? {
        guard settings.isActive, !track.title.trimmingCharacters(in: .whitespaces).isEmpty, !Task.isCancelled,
              let url = settings.url(for: track) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            let fetched = try await session.fetchData(for: request)
            data = fetched.0
            response = fetched.1
        } catch { return nil }
        guard !Task.isCancelled, let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              data.count <= Self.limit else { return nil }
        guard var lyrics = Self.parse(data), !lyrics.lines.isEmpty else { return nil }
        lyrics.sourceLabel = url.host ?? ""
        return lyrics
    }

    /// LRC or TTML text, or JSON with the lyrics in a field
    /// (`syncedLyrics`, `lrc`, `lyrics`, `lyric`, …, or nested as
    /// NetEase's `lrc.lyric`), or a list of such objects (LrcApi's
    /// `/jsonapi`), where the first with timed lyrics wins
    /// (Yingxia `MusicLyricsAPISource.parse`,
    /// `Sources/TVCore/MusicLyricsAPI.swift:115-136`).
    public static func parse(_ body: Data) -> Lyrics? {
        guard let text = String(data: body, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))),
              !text.isEmpty else { return nil }
        // LRC starts with "[" too: only text that reads as JSON
        // is taken as JSON.
        if text.hasPrefix("{") || text.hasPrefix("["), let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) {
            let entries = (json as? [Any]) ?? [json]
            var plain: Lyrics?
            for entry in entries.prefix(20) {
                guard let found = lyrics(inJSON: entry) else { continue }
                if found.synced { return found }
                plain = plain ?? found
            }
            return plain
        }
        if text.hasPrefix("{") { return nil }
        return lyrics(inText: text, translation: nil)
    }

    private static let timedKeys = ["syncedLyrics", "synced_lyrics", "lrc", "lyrics", "lyric", "lrcText", "content", "ttml"]
    private static let translationKeys = ["tlyric", "translation", "translatedLyrics", "tlrc", "trans"]

    private static func lyrics(inJSON value: Any, depth: Int = 0) -> Lyrics? {
        guard depth < 3, let object = value as? [String: Any] else { return nil }
        let translation = translationKeys.lazy.compactMap { string(object[$0]) }.first
        var plain: Lyrics?
        for key in timedKeys {
            guard let text = string(object[key]) else { continue }
            guard let found = lyrics(inText: text, translation: translation) else { continue }
            if found.synced { return found }
            plain = plain ?? found
        }
        if let text = string(object["plainLyrics"]) ?? string(object["plain_lyrics"]),
           let found = lyrics(inText: text, translation: nil) { plain = plain ?? found }
        if plain == nil, let data = object["data"] ?? object["result"] {
            for entry in ((data as? [Any]) ?? [data]).prefix(20) {
                if let found = lyrics(inJSON: entry, depth: depth + 1) { return found }
            }
        }
        return plain
    }

    /// A string, or NetEase's `{"lyric": "..."}` wrapper around one.
    private static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text }
        if let object = value as? [String: Any] { return string(object["lyric"]) }
        return nil
    }

    private static func lyrics(inText text: String, translation: String?) -> Lyrics? {
        // TTML first (Yingxia's acceptance gate: every line timed
        // and at least one line with word timings); a document
        // that fails the gate falls through to the LRC parse.
        // The gate stamps its own label; the caller sets the
        // server's host instead, so it is cleared here.
        if text.contains("<tt"), var ttml = TTMLLyricsSource.lyricsFromTTML(text) {
            ttml.sourceLabel = ""
            return ttml
        }
        let parsed = LyricParser.parseLRCWithSync(text)
        guard !parsed.lines.isEmpty else { return nil }
        let lines = translation.map { LyricParser.addingTranslation(parsed.lines, translation: $0) } ?? parsed.lines
        return Lyrics(lines: lines, sourceLabel: "", synced: parsed.synced)
    }
}
