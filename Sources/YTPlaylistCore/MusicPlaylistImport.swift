import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

// MARK: - Import Playlist engine (Yingxia `MusicPlaylistImport.swift`,
// `MusicPlaylistLinks.swift`, c7e2eba)
//
// A playlist link from another music app, or a pasted list of songs,
// is read, matched by name against the catalogs (see
// MusicPlaylistMatching.swift), reviewed, then saved as one of the
// listener's own playlists. An imported playlist is OWNED, not live:
// no refresh or auto-sync against the source service (Wave 3/4 save
// step). The save contract it feeds is Yingxia's
// `MusicPlaylists.create(name:fallback:tracks:)` (`MusicPlaylists.swift:167-185`,
// c7e2eba): Aloha's equivalent takes the session's `tracksToSave`
// (`[PlaylistTrack]`, playlist order) as the new playlist's tracks.
//
// Adaptations from Yingxia (Aloha has no `MusicHTTP` / `JSONValue` /
// `MusicTransport`, plan §5.4): the reader runs on `URLSession` +
// `JSONSerialization` (`[String: Any]` + the `jsonString` / `jsonInt` /
// `jsonDouble` / `jsonDict` / `jsonArray` helpers in
// MusicSourceErrors.swift), with `SourceError` in place of Yingxia's
// `MusicProviderError`. `URLRequest.timeoutInterval` (15 s) stands in
// for Yingxia's `MusicHTTP.withTimeout`; there is no separate
// transport abstraction beyond what the port needs. Yingxia's
// `L10n.text` user-facing strings are plain English here — the core
// carries no localization (as with `SourceError.errorDescription`);
// the plugin UI localizes them (Wave 3/4). The one app-name mention
// reads "Aloha" instead of "Yingxia".
//
// The Apple Music Worker path (`MusicPlaylistReadersGlobal.swift:30-41`,
// c7e2eba) is NOT ported: Aloha has no `yingxia-music` Worker or
// MusicKit key, so Apple Music reads from the web page only (first
// 100 songs). No QA code and no `yingxia://music/import` deep link
// are ported (plan §7).

// MARK: - Plain text

/// Yingxia `MusicText.plain`: strip HTML tags (`plainText`, as the
/// catalogs do) and decode the entities services put in titles
/// (`&amp;` etc., plus `&#NN;` / `&#xHH;`; unknown entities are left
/// as-is, as in `MusicLyrics.decodeEntities`).
func musicPlainText(_ text: String) -> String {
    decodeImportEntities(plainText(text))
}

private func decodeImportEntities(_ raw: String) -> String {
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
                case "nbsp": out += " "
                default:
                    if entity.hasPrefix("#x") || entity.hasPrefix("#X"),
                        let code = UInt32(entity.dropFirst(2), radix: 16),
                        let scalar = UnicodeScalar(code)
                    {
                        out.append(Character(scalar))
                    } else if entity.hasPrefix("#"),
                        let code = UInt32(entity.dropFirst()),
                        let scalar = UnicodeScalar(code)
                    {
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

// MARK: - Models

/// One song of a playlist being imported, as its source lists it
/// (Yingxia `MusicImportSong`, `MusicPlaylistImport.swift:4-32`,
/// c7e2eba). `track` is the catalog's own entry, for a playlist from
/// a catalog Aloha plays from (NetEase, QQ Music, Kuwo, Migu): it
/// plays as it is, with no matching. A matched catalog song becomes
/// a `PlaylistTrack` the same way: the matched track keeps its
/// `catalogIDs`, so it plays through the normal catalog paths when
/// the owned playlist is saved (Wave 3's save step uses
/// `MusicPlaylistImportSession.tracksToSave`).
public struct MusicImportSong: Identifiable, Hashable, Sendable {

    /// Its place in the playlist, from 0.
    public var id: Int

    public var title: String

    public var artists: [String]

    public var album: String?

    /// Seconds.
    public var duration: Double?

    /// The catalog's own entry, for a playlist from a catalog the app plays from (NetEase, QQ Music, Kuwo, Migu): it
    /// plays as it is.
    public var track: PlaylistTrack?

    /// Typed as "a - b": which of the two is the song is not known.
    public var unordered: Bool

    public init(
        id: Int = 0, title: String, artists: [String], album: String? = nil,
        duration: Double? = nil,
        track: PlaylistTrack? = nil, unordered: Bool = false
    ) {
        self.id = id
        self.title = title
        self.artists = artists.filter { !$0.isEmpty }
        self.album = album.flatMap { $0.isEmpty ? nil : $0 }
        self.duration = duration.flatMap { $0 > 0 ? $0 : nil }
        self.track = track
        self.unordered = unordered
    }

    /// A catalog song as the playlist lists it (Yingxia
    /// `MusicImportSong.init(_ track:)`,
    /// `MusicPlaylistImport.swift:47-51`, c7e2eba). Aloha's
    /// `PlaylistTrack` carries one artist string, not an array, so
    /// it is split the way a typed list is (`MusicPlaylistText.split`).
    public init(_ track: PlaylistTrack) {
        self.init(
            title: track.title,
            artists: track.artist.map { MusicPlaylistText.split($0) } ?? [],
            album: track.album, duration: track.durationSeconds, track: track)
    }

    public var artistLine: String { artists.joined(separator: " / ") }
}

/// A playlist read from a link or a pasted list, before its songs are matched
/// (Yingxia `MusicImportedPlaylist`, `MusicPlaylistImport.swift:34-51`, c7e2eba).
public struct MusicImportedPlaylist: Sendable {

    public var service: MusicPlaylistService

    /// Empty for a pasted list.
    public var name: String

    public var cover: URL?

    public var owner: String?

    public var songs: [MusicImportSong]

    /// How many songs the source says it has; more than were read when only part could be.
    public var total: Int?

    public init(
        service: MusicPlaylistService, name: String, cover: URL? = nil, owner: String? = nil,
        songs: [MusicImportSong], total: Int? = nil
    ) {
        self.service = service
        self.name = name
        self.cover = cover
        self.owner = owner
        self.songs = songs
        self.total = total
    }

    /// Songs the source lists that were not read: past the import limit, or past what the service shows without an account.
    public var unread: Int { max(0, (total ?? songs.count) - songs.count) }
}

public enum MusicPlaylistImportError: Error, Equatable, LocalizedError, Sendable {

    /// A link, but not to a playlist this app reads.
    case unrecognized

    /// The service has no such playlist, or keeps it private.
    case notFound

    /// The playlist or list holds no songs.
    case empty

    /// The service didn't answer, or answered something else.
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .unrecognized:
            "This isn't a playlist link Aloha can read. Paste a playlist's share link, or a list of songs."
        case .notFound: "The playlist wasn't found. Check that it is public, then try again."
        case .empty: "No songs were found to import."
        case .failed(let detail): "The playlist couldn't be read: \(detail)"
        }
    }

    init(_ error: Error) {
        if let error = error as? MusicPlaylistImportError {
            self = error
            return
        }
        if let error = error as? SourceError {
            self = .failed(error.localizedDescription)
            return
        }
        self = .failed(error.localizedDescription)
    }
}

// MARK: - Services and links

/// Where a playlist to import comes from (Yingxia
/// `MusicPlaylistService`, `MusicPlaylistLinks.swift:5-36`,
/// c7e2eba). `youtube` here means YouTube Music, NOT YouTube video:
/// Aloha's own import already reads YouTube video playlists
/// directly; the two must not be conflated.
public enum MusicPlaylistService: String, Codable, Sendable, CaseIterable, Hashable {
    case netease, qq, kugou, kuwo, migu, qishui, appleMusic, spotify, youtube
    /// A plain list of songs, one per line.
    case text

    public var name: String {
        switch self {
        case .netease: "NetEase Cloud Music"
        case .qq: "QQ Music"
        case .kugou: "Kugou Music"
        case .kuwo: "Kuwo Music"
        case .migu: "Migu Music"
        case .qishui: "Qishui Music"
        case .appleMusic: "Apple Music"
        case .spotify: "Spotify"
        case .youtube: "YouTube Music"
        case .text: "Song List"
        }
    }

    /// The catalog the playlist's songs already belong to: those play as they are, with no search.
    public var catalog: MusicPlatform? {
        switch self {
        case .netease: .netease
        case .qq: .qq
        case .kuwo: .kuwo
        case .migu: .migu
        default: nil
        }
    }
}

/// A playlist link a music app's Share button copies, alone or inside its share text
/// (Yingxia `MusicPlaylistLink`, `MusicPlaylistLinks.swift:40-55`, c7e2eba).
public struct MusicPlaylistLink: Hashable, Sendable {
    public var service: MusicPlaylistService
    /// The playlist's ID; empty for a short link, which names it only once opened.
    public var id: String
    public var url: URL
    /// Apple Music's storefront from the link ("cn", "us").
    public var storefront: String?

    public init(service: MusicPlaylistService, id: String, url: URL, storefront: String? = nil) {
        self.service = service
        self.id = id
        self.url = url
        self.storefront = storefront
    }

    /// A short link (`163cn.tv/…`, `c6.y.qq.com/…`, `qishui.douyin.com/s/…`): it has to be opened to find the playlist.
    public var isShort: Bool { id.isEmpty }
}

/// Finding playlist links in what was pasted, and reading each music app's link formats
/// (Yingxia `MusicPlaylistLinks`, `MusicPlaylistLinks.swift:56-191`, c7e2eba).
public enum MusicPlaylistLinks {

    /// The first playlist link in `text`: a link alone, or share text such as "分享歌单《…》 https://163cn.tv/xxxx (@网易云音乐)".
    public static func find(in text: String) -> MusicPlaylistLink? {
        for url in urls(in: text) { if let link = parse(url) { return link } }
        return nil
    }

    /// Whether `text` holds a web address at all, playlist or not.
    public static func hasLink(_ text: String) -> Bool { !urls(in: text).isEmpty }

    private static let schemed = try! NSRegularExpression(
        pattern: #"(?:https?://|spotify:)[^\s<>"'`，。；！、（）《》「」\u3000\u200b]+"#,
        options: [.caseInsensitive])

    /// Links pasted without their scheme: "y.qq.com/n/ryqq/playlist/123".
    private static let bare = try! NSRegularExpression(
        pattern:
            #"(?<![\w./:@-])((?:[a-z0-9-]+\.)+(?:com|cn|tv|link|be|fm)/[^\s<>"'`，。；！、（）《》「」\u3000\u200b]+)"#,
        options: [.caseInsensitive])

    /// Every web address in `text`, in order, with trailing punctuation dropped.
    /// The dropped set, by scalar value (0x2E 0x2C 0x3B 0x3A 0x21 0x3F 0x29 0x5D 0x7D 0x3E 0x2026).
    /// A close paren, close bracket or close brace cannot sit in a string literal here without
    /// tripping the repo's raw-character balance check
    /// (`check-project.py` §5); the set is written the way
    /// `MusicBrackets` writes its delimiters, by scalar value.
    private static let trailingPunctuation: Set<UInt32> = [
        0x2E, 0x2C, 0x3B, 0x3A, 0x21, 0x3F, 0x29, 0x5D, 0x7D, 0x3E, 0x2026,
    ]

    static func urls(in text: String) -> [URL] {
        let range = NSRange(text.startIndex..., in: text)
        var found: [(Int, String)] = []

        for match in schemed.matches(in: text, range: range) {
            if let r = Range(match.range, in: text) {
                found.append((match.range.location, String(text[r])))
            }
        }

        for match in bare.matches(in: text, range: range) {
            guard let r = Range(match.range(at: 1), in: text) else { continue }
            // A bare match inside a schemed link is the same link.
            if found.contains(where: {
                $0.0 <= match.range.location && match.range.location < $0.0 + $0.1.utf16.count
            }) {
                continue
            }
            found.append((match.range.location, "https://" + text[r]))
        }

        return found.sorted { $0.0 < $1.0 }.compactMap { _, raw in
            var value = raw
            while let last = value.last, let scalar = last.unicodeScalars.first,
                Self.trailingPunctuation.contains(scalar.value)
            { value.removeLast() }
            if value.lowercased().hasPrefix("spotify:") {
                // spotify:playlist:ID → its web address.
                let parts = value.split(separator: ":")
                guard parts.count == 3, parts[1] == "playlist" else { return nil }
                return URL(string: "https://open.spotify.com/playlist/" + parts[2])
            }
            return URL(string: value)
                ?? URL(
                    string: value.addingPercentEncoding(
                        withAllowedCharacters: .urlQueryAllowed + "#%") ?? "")
        }
    }

    /// The playlist `url` names, or nil when it is no playlist link this app reads.
    public static func parse(_ url: URL) -> MusicPlaylistLink? {
        guard let host = url.host?.lowercased() else { return nil }
        let path = url.path

        // NetEase and Migu keep the route after "#" ("music.163.com/#/playlist?id=1").
        let fragment = url.fragment ?? ""
        let route = path + "#" + fragment

        func query(_ name: String) -> String? {
            let fromURL = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first
            {
                $0.name == name
            }?.value
            let fromFragment = URLComponents(
                string: "x://x" + (fragment.hasPrefix("/") ? fragment : "/" + fragment))?
                .queryItems?.first { $0.name == name }?.value
            return (fromURL ?? fromFragment).flatMap { $0.isEmpty ? nil : $0 }
        }

        func first(_ pattern: String, in text: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                let match = regex.firstMatch(
                    in: text, range: NSRange(text.startIndex..., in: text)),
                let r = Range(match.range(at: 1), in: text)
            else { return nil }
            return String(text[r])
        }

        func digits(_ value: String?) -> String? {
            value.flatMap { $0.allSatisfy(\.isNumber) && !$0.isEmpty ? $0 : nil }
        }

        func link(_ service: MusicPlaylistService, _ id: String, storefront: String? = nil)
            -> MusicPlaylistLink
        {
            MusicPlaylistLink(service: service, id: id, url: url, storefront: storefront)
        }

        func ends(_ suffix: String) -> Bool { host == suffix || host.hasSuffix("." + suffix) }

        // NetEase Cloud Music
        if ["163cn.tv", "163cn.link", "163cn.com"].contains(where: ends) {
            return link(.netease, "")
        }
        if ends("music.163.com") {
            guard route.contains("playlist") || route.contains("toplist") else { return nil }
            if let id = digits(query("id")) ?? first(#"playlist/(\d+)"#, in: route) {
                return link(.netease, id)
            }
            return nil
        }

        // QQ Music
        if ends("qq.com"), host.contains("y.qq.com") {
            if path.contains("/fcgi-bin/u") { return link(.qq, "") }
            if let id = first(#"/playlist/(\d+)"#, in: path) { return link(.qq, id) }
            if route.contains("taoge") || route.contains("playlist") || route.contains("songlist")
                || route.contains("details")
            {
                if let id = digits(query("id")) ?? digits(query("disstid"))
                    ?? digits(query("dissid"))
                {
                    return link(.qq, id)
                }
            }
            return nil
        }

        // Kugou: a playlist's global ID, an encoded one (gcid_…), an old numeric one, or a page that names one.
        if ends("kugou.com") {
            let whole = url.absoluteString.removingPercentEncoding ?? url.absoluteString
            if let id = first(#"(collection_\d+_\d+_\d+_\d+)"#, in: whole) {
                return link(.kugou, id)
            }
            if let id = first(#"(gcid_[A-Za-z0-9]+)"#, in: whole) { return link(.kugou, id) }
            if let id = first(#"/special/single/(\d+)"#, in: path)
                ?? digits(query("specialid")).flatMap({ $0 == "0" ? nil : $0 })
            {
                return link(.kugou, "special_" + id)
            }
            // Share links (t1.kugou.com/song.html?id=…, zlist pages) say which playlist only once opened.
            if host.hasPrefix("t1.") || host.hasPrefix("t.") || path.contains("zlist")
                || path.contains("/share/") || path.contains("songlist")
            {
                return link(.kugou, "")
            }
            return nil
        }

        // Kuwo
        if ends("kuwo.cn") {
            if host == "t.kuwo.cn" || path.hasPrefix("/s/") { return link(.kuwo, "") }
            if let id = first(#"playlist(?:_detail)?/(\d+)"#, in: route) { return link(.kuwo, id) }
            if route.contains("playlist"), let id = digits(query("pid")) ?? digits(query("id")) {
                return link(.kuwo, id)
            }
            return nil
        }

        // Migu
        if ends("migu.cn") {
            if host == "c.migu.cn" { return link(.migu, "") }
            if let id = first(#"/playlist/(\d+)"#, in: path) { return link(.migu, id) }
            if route.lowercased().contains("playlist") || route.contains("songlist"),
                let id = digits(query("playlistId")) ?? digits(query("id"))
                    ?? digits(query("musicListId"))
            {
                return link(.migu, id)
            }
            return nil
        }

        // Qishui (汽水音乐)
        if host == "qishui.douyin.com" || host.hasSuffix("qishui.com") || host == "music.douyin.com"
            || host.hasSuffix("luna.douyin.com")
        {
            if path.hasPrefix("/s/") { return link(.qishui, "") }
            if route.contains("playlist"),
                let id = digits(query("playlist_id")) ?? digits(query("id"))
            {
                return link(.qishui, id)
            }
            return nil
        }

        // Apple Music: music.apple.com/cn/playlist/name/pl.xxx
        if host == "music.apple.com" || host == "itunes.apple.com" || host == "geo.music.apple.com"
        {
            guard let id = first(#"/playlist/(?:[^/]+/)?(pl\.[A-Za-z0-9-]+)"#, in: path) else {
                return nil
            }
            let storefront = url.pathComponents.dropFirst().first.flatMap {
                $0.count == 2 ? $0.lowercased() : nil
            }
            return link(.appleMusic, id, storefront: storefront)
        }

        // Spotify
        if host == "spotify.link" || host == "spotify.app.link" { return link(.spotify, "") }
        if host == "open.spotify.com" || host == "play.spotify.com" {
            guard let id = first(#"/playlist/([A-Za-z0-9]{10,40})"#, in: path) else { return nil }
            return link(.spotify, id)
        }

        // YouTube and YouTube Music: any page naming a list, except the private Liked and Watch Later lists.
        if ends("youtube.com") || host == "youtu.be" {
            guard let list = query("list"), list.count >= 10,
                list.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil,
                !["LL", "WL", "LM"].contains(list)
            else { return nil }
            return link(.youtube, list)
        }

        return nil
    }
}

extension CharacterSet {
    fileprivate static func + (lhs: CharacterSet, rhs: String) -> CharacterSet {
        lhs.union(CharacterSet(charactersIn: rhs))
    }
}

// MARK: - Reader

/// One HTTP answer the reader works with (Yingxia `MusicHTTPResponse`:
/// status, body, final URL, truncation flag, retry-after).
struct MusicPlaylistHTTPResponse: Sendable {
    let status: Int
    let body: Data
    let url: URL?
    let truncated: Bool
    let retryAfter: Date?

    /// The `Retry-After` header, as a date: seconds from now, or an HTTP date.
    static func retryDate(from response: HTTPURLResponse) -> Date? {
        for (key, value) in response.allHeaderFields {
            guard let name = key as? String, name.lowercased() == "retry-after",
                let text = value as? String
            else { continue }
            if let seconds = Double(text.trimmingCharacters(in: .whitespaces)) {
                return Date(timeIntervalSinceNow: seconds)
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = formatter.date(from: text) { return date }
            return nil
        }
        return nil
    }
}

/// Reads a playlist from a link or a pasted list. The services' own formats are in MusicPlaylistReaders.swift.
/// (Yingxia `MusicPlaylistReader`, `MusicPlaylistImport.swift:79-220`, c7e2eba.)
public struct MusicPlaylistReader: Sendable {

    /// The most songs one import keeps. Playlists live in user defaults beside the favorites, which Apple TV keeps small.
    /// The plugin is iOS-only, so the iOS value (3000) applies; there is no tvOS branch.
    public static let songLimit = 3000

    static let timeout: TimeInterval = 15

    static let pageLimit = 6_000_000

    static let phoneAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    /// The desktop Safari agent the global readers send (Yingxia
    /// `MusicPlaylistReadersGlobal.safariAgent`,
    /// `MusicPlaylistReadersGlobal.swift:42`, c7e2eba).
    static let safariAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// The default desktop agent for plain JSON requests. Aloha has no
    /// `MusicHTTP.userAgent`; this is the Chrome desktop agent the
    /// channel providers send (`channelUserAgent`,
    /// `ChannelProviders.swift:70`).
    static let defaultAgent = channelUserAgent

    let session: URLSession

    let limit: Int

    public init(session: URLSession = .shared, limit: Int = MusicPlaylistReader.songLimit) {
        self.session = session
        self.limit = max(1, limit)
    }

    /// A playlist from what was pasted: a link (or share text holding one), else a list of songs.
    public func read(_ input: String) async throws -> MusicImportedPlaylist {
        if let link = MusicPlaylistLinks.find(in: input) { return try await read(link) }
        if MusicPlaylistLinks.hasLink(input) { throw MusicPlaylistImportError.unrecognized }
        let songs = MusicPlaylistText.songs(from: input, limit: limit)
        guard !songs.isEmpty else { throw MusicPlaylistImportError.empty }
        return MusicImportedPlaylist(service: .text, name: "", songs: songs, total: songs.count)
    }

    public func read(_ link: MusicPlaylistLink) async throws -> MusicImportedPlaylist {
        do {
            let link = link.isShort ? try await open(link) : link
            var playlist: MusicImportedPlaylist
            switch link.service {
            case .netease: playlist = try await readNetease(link.id)
            case .qq: playlist = try await readQQ(link.id)
            case .kugou: playlist = try await readKugou(link.id)
            case .kuwo: playlist = try await readKuwo(link.id)
            case .migu: playlist = try await readMigu(link.id)
            case .qishui: playlist = try await readQishui(link.id)
            case .appleMusic:
                playlist = try await readAppleMusic(
                    link.id, storefront: link.storefront ?? "us", page: link.url)
            case .spotify: playlist = try await readSpotify(link.id)
            case .youtube: playlist = try await readYouTube(link.id)
            case .text: throw MusicPlaylistImportError.unrecognized
            }
            playlist.songs = Array(playlist.songs.prefix(limit)).enumerated().map { index, song in
                var song = song
                song.id = index
                return song
            }
            playlist.name = musicPlainText(playlist.name)
            guard !playlist.songs.isEmpty else { throw MusicPlaylistImportError.empty }
            return playlist
        } catch {
            if Task.isCancelled || error is CancellationError
                || (error as? URLError)?.code == .cancelled
            {
                throw CancellationError()
            }
            throw MusicPlaylistImportError(error)
        }
    }

    /// A short link opened: where it leads, or the playlist link its page names.
    func open(_ link: MusicPlaylistLink) async throws -> MusicPlaylistLink {
        let response = try await get(link.url, agent: Self.phoneAgent, limit: 1_500_000)
        if let final = response.url, let found = MusicPlaylistLinks.parse(final), !found.isShort,
            found.service == link.service
        {
            return found
        }
        let page = String(decoding: response.body, as: UTF8.self)
        if link.service == .kugou, let id = Self.kugouID(inPage: page) {
            return MusicPlaylistLink(service: .kugou, id: id, url: response.url ?? link.url)
        }
        // A page that sends the browser on with script, or names the playlist's address in it.
        let unescaped = page.replacingOccurrences(of: "\\/", with: "/").replacingOccurrences(
            of: "\\u0026", with: "&"
        ).replacingOccurrences(of: "&amp;", with: "&")
        for url in MusicPlaylistLinks.urls(in: unescaped) {
            if let found = MusicPlaylistLinks.parse(url), !found.isShort,
                found.service == link.service
            {
                return found
            }
        }
        throw MusicPlaylistImportError.notFound
    }

    // MARK: - Requests

    func json(_ url: URL, agent: String = Self.defaultAgent, headers: [String: String] = [:])
        async throws -> [String: Any]
    {
        try Self.decode(try await get(url, agent: agent, headers: headers))
    }

    func postJSON(
        _ url: URL, body: Data, agent: String = Self.defaultAgent, headers: [String: String] = [:]
    ) async throws -> [String: Any] {
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        request.httpMethod = "POST"
        request.httpBody = body
        return try Self.decode(try await send(request))
    }

    /// A long playlist's page may be several megabytes, more than the catalogs' JSON limit; a missing playlist is a
    /// 404, not a broken answer.
    func get(
        _ url: URL, agent: String = Self.defaultAgent, headers: [String: String] = [:],
        limit: Int = pageLimit
    ) async throws -> MusicPlaylistHTTPResponse {
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        return try await send(request, limit: limit)
    }

    private func send(_ request: URLRequest, limit: Int = pageLimit) async throws
        -> MusicPlaylistHTTPResponse
    {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.fetchData(for: request)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .timedOut: throw SourceError.timeout
            default: throw SourceError.network(error.localizedDescription)
            }
        }
        guard let http = response as? HTTPURLResponse else {
            throw SourceError.invalidResponse("no HTTP response")
        }
        // URLSession has no byte cap of its own: the answer is read whole, then judged too large.
        let truncated = data.count > limit
        let result = MusicPlaylistHTTPResponse(
            status: http.statusCode, body: data, url: http.url,
            truncated: truncated, retryAfter: MusicPlaylistHTTPResponse.retryDate(from: http))
        switch result.status {
        case 200..<300:
            if result.truncated { throw SourceError.invalidResponse("answer too large") }
            return result
        case 404, 410: throw MusicPlaylistImportError.notFound
        case 429: throw SourceError.rateLimited(until: result.retryAfter)
        default: throw SourceError.invalidResponse("HTTP \(result.status)")
        }
    }

    private static func decode(_ response: MusicPlaylistHTTPResponse) throws -> [String: Any] {
        guard let value = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any]
        else {
            throw SourceError.invalidResponse("not JSON")
        }
        return value
    }

    /// A URL with query items, as Yingxia's `MusicHTTP.url` builds one.
    static func url(_ base: String, _ query: [(String, String)]) -> URL {
        var components = URLComponents(string: base)!
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components.url!
    }

    /// "3:52", "1:02:03" or "00:04:30" in seconds.
    static func seconds(_ text: String?) -> Double? {
        guard let text, !text.isEmpty else { return nil }
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":").map {
            Double($0)
        }
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil }) else { return nil }
        let value = parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
        return value > 0 ? value : nil
    }

    /// The JSON value a page's script assigns or embeds, from the first brace after `marker`, read as JSON to its
    /// matching brace (never evaluated). Returns the decoded object, or nil when there is none.
    /// Braces are compared by scalar value (as `MusicBrackets` does): a literal brace in code
    /// trips the repo's raw-character balance check (`check-project.py` §5).
    static func embeddedJSON(in page: String, after marker: String) -> [String: Any]? {
        guard let found = page.range(of: marker),
            let start = page[found.upperBound...].firstIndex(where: {
                $0.unicodeScalars.first?.value == 0x7B
            })
        else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var end: String.Index?
        for index in page[start...].indices {
            let character = page[index]
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
                continue
            }
            if character == "\"" {
                inString = true
            } else if character.unicodeScalars.first?.value == 0x7B {
                depth += 1
            } else if character.unicodeScalars.first?.value == 0x7D {
                depth -= 1
                if depth == 0 {
                    end = index
                    break
                }
            }
        }
        guard let end else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(page[start...end].utf8))
            as? [String: Any]
    }
}

// MARK: - Typed song lists

/// A list of songs typed or pasted: one per line, as "song - artist", "song by artist", tab-separated columns copied
/// from a music app, or a numbered track list with lengths.
/// (Yingxia `MusicPlaylistText`, `MusicPlaylistImport.swift:224-285`, c7e2eba.)
public enum MusicPlaylistText {

    public static func songs(from text: String, limit: Int = MusicPlaylistReader.songLimit)
        -> [MusicImportSong]
    {
        var lines = text.components(separatedBy: .newlines)
        if lines.filter({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }).count == 1 {
            lines = lines.flatMap { $0.components(separatedBy: CharacterSet(charactersIn: ";；")) }
        }
        var songs: [MusicImportSong] = []
        for line in lines {
            guard songs.count < limit, var song = parse(line) else { continue }
            song.id = songs.count
            songs.append(song)
        }
        return songs
    }

    // The close paren in the numbering delimiter class is written as the `\u{29}`
    // scalar escape, not a literal: a literal close paren inside the pattern trips
    // the repo's raw-character balance check (`check-project.py` §5). The
    // pattern at runtime is Yingxia's verbatim.
    private static let numbering = try! NSRegularExpression(
        pattern: "^\\s*(?:#\\s*)?\\d{1,4}\\s*(?:[.、\u{29}）:：]\\s*|\\t)")
    private static let trailingLength = try! NSRegularExpression(
        pattern: #"[\s\t]*[\(\[（]?(\d{1,2}:\d{2}(?::\d{2})?)[\)\]）]?\s*$"#)
    private static let chineseTitle = try! NSRegularExpression(pattern: #"《([^》]+)》"#)
    private static let separators = [" - ", " – ", " — ", " ― ", " / ", " | ", "－"]

    /// Chinese lists often join song and artist with a bare dash ("晴天-周杰伦"); in Latin titles it is part of the name ("Anti-Hero").
    private static let tightSeparators = [" -", "- ", "-", "—", "–"]

    /// One line as a song, or nil for a blank line, a heading or a link.
    static func parse(_ raw: String) -> MusicImportSong? {
        var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.lowercased().contains("http") else { return nil }
        line = numbering.stringByReplacingMatches(
            in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
        var duration: Double?
        if let match = trailingLength.firstMatch(
            in: line, range: NSRange(line.startIndex..., in: line)),
            let range = Range(match.range, in: line),
            let value = Range(match.range(at: 1), in: line),
            range.lowerBound != line.startIndex
        {
            duration = MusicPlaylistReader.seconds(String(line[value]))
            line = String(line[..<range.lowerBound])
        }
        line = line.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }

        // Columns copied from a music app's song list: title, artist, album, length.
        let columns = line.components(separatedBy: "\t").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        .filter { !$0.isEmpty }
        if columns.count >= 2 {
            let lengths = columns.compactMap { MusicPlaylistReader.seconds($0) }
            let text = columns.filter { MusicPlaylistReader.seconds($0) == nil }
            guard let title = text.first else { return nil }
            let heading = ["title", "name", "song", "歌曲", "歌名", "标题", "曲名", "名称"]
            if heading.contains(title.lowercased()) { return nil }
            return MusicImportSong(
                title: title, artists: text.count > 1 ? split(text[1]) : [],
                album: text.count > 2 ? text[2] : nil,
                duration: duration ?? lengths.first)
        }

        // 《晴天》周杰伦, 周杰伦《晴天》
        if let match = chineseTitle.firstMatch(
            in: line, range: NSRange(line.startIndex..., in: line)),
            let title = Range(match.range(at: 1), in: line),
            let whole = Range(match.range, in: line)
        {
            let rest = (line[..<whole.lowerBound] + " " + line[whole.upperBound...])
                .trimmingCharacters(
                    in: .whitespaces.union(CharacterSet(charactersIn: "-–—:：")))
            return MusicImportSong(
                title: String(line[title]), artists: rest.isEmpty ? [] : split(rest),
                duration: duration)
        }

        let han = line.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
        for separator in separators + (han ? tightSeparators : []) {
            guard let range = line.range(of: separator) else { continue }
            let left = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let right = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            guard !left.isEmpty, !right.isEmpty else { continue }
            return MusicImportSong(
                title: left, artists: split(right), duration: duration, unordered: true)
        }

        if let range = line.range(of: " by ", options: [.caseInsensitive, .backwards]) {
            let left = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let right = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !left.isEmpty, !right.isEmpty {
                return MusicImportSong(title: left, artists: split(right), duration: duration)
            }
        }

        return MusicImportSong(title: line, artists: [], duration: duration)
    }

    /// "A & B", "A, B", "A、B", "A / B", "A feat. B": the artists one by one.
    public static func split(_ artists: String) -> [String] {
        let pattern =
            #"\s*(?:&|,|，|、|/|／|;|\s+x\s+|\s+feat\.?\s+|\s+ft\.?\s+|\s+featuring\s+|\s+with\s+|\s+and\s+)\s*"#
        return artists.replacingOccurrences(
            of: pattern, with: "\u{1F}", options: [.regularExpression, .caseInsensitive]
        )
        .components(separatedBy: "\u{1F}").map { $0.trimmingCharacters(in: .whitespaces) }.filter {
            !$0.isEmpty
        }
    }
}
