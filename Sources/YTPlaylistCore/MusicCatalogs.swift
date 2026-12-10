import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Search catalogs (Yingxia `MusicCatalogSource`)
//
// A catalog only FINDS songs: a song a catalog lists may still have
// no audio — turning the ID into a playable address is the channels'
// job (see ChannelProviders.swift). The protocol is the seam later
// phases plug into: Kuwo / Migu catalogs (Phase 3) and extension
// catalogs (Phase 4) implement the same single method.
//
// Request shapes are the public anonymous endpoints Yingxia's
// catalogs use (QQ mobile search, NetEase cloudsearch + GD Studio
// fallback); the code here is written fresh against those endpoints.
// No login anywhere. QQ search is known to answer code 2001 to
// anonymous callers from datacenter IPs (verified from this VM;
// Yingxia's source says the same) — the error surfaces as a
// per-platform failure, never as a failed search.

/// A catalog's song search.
public protocol MusicCatalogSource: Sendable {
    var platform: MusicPlatform { get }
    /// One page of results, 1-based, in the catalog's own order.
    func search(_ query: String, page: Int) async throws -> [PlaylistTrack]
}

/// One public playlist as a catalog lists it: the detail the
/// import reader needs (name, cover, owner, total) plus its songs
/// in the playlist's own order. The single result type all four
/// catalog `playlist(id:limit:)` methods return (Wave 1): the
/// import reader (Wave 4) reads a playlist through it and never
/// touches a catalog's private detail shape. `total` is the
/// playlist's own song count, which may exceed `tracks.count`
/// when `limit` cut the list short.
public struct MusicCatalogPlaylist: Sendable {
    public let platform: MusicPlatform
    public let id: String
    public let name: String
    public let coverURLString: String?
    public let owner: String?
    public let total: Int?
    public let tracks: [PlaylistTrack]

    public init(platform: MusicPlatform, id: String, name: String, coverURLString: String? = nil,
                owner: String? = nil, total: Int? = nil, tracks: [PlaylistTrack]) {
        self.platform = platform; self.id = id; self.name = name
        self.coverURLString = coverURLString; self.owner = owner
        self.total = total; self.tracks = tracks
    }
}

// MARK: - QQ Music

/// QQ Music's keyword search, as its mobile app asks it.
public struct QQMusicCatalog: MusicCatalogSource {
    public let platform = MusicPlatform.qq
    public let session: URLSession
    public static let pageSize = 20
    static let timeout: TimeInterval = 6
    static let endpoint = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!

    public init(session: URLSession = .shared) { self.session = session }

    public func search(_ query: String, page: Int) async throws -> [PlaylistTrack] {
        let root = try await call(
            module: "music.search.SearchCgiService", method: "DoSearchForQQMusicMobile",
            param: ["query": query, "num_per_page": Self.pageSize, "page_num": page, "search_type": 0,
                    // Without a search ID, back-to-back searches draw code 2001.
                    "searchid": String(UInt64.random(in: 1_000_000_000...9_999_999_999))])
        return try Self.parse(root)
    }

    /// One anonymous call to QQ's music gateway; a code other than
    /// 0 is a failure. Shared by song search, collection search,
    /// collection tracks and browse shelves (see
    /// MusicCollectionCatalogs.swift) — same gateway, same module /
    /// method / param shape, only the module changes.
    public func call(module: String, method: String, param: [String: Any]) async throws -> [String: Any] {
        let body: [String: Any] = [
            "comm": ["ct": 11, "cv": "1003006", "uin": "0"],
            "req": ["module": module, "method": method, "param": param],
        ]
        var request = URLRequest(url: Self.endpoint, timeoutInterval: Self.timeout)
        request.httpMethod = "POST"
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.fetchData(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SourceError.invalidResponse("QQ \(method) HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SourceError.invalidResponse("QQ \(method): not JSON")
        }
        let code = root.jsonDict("req")?.jsonInt("code") ?? root.jsonInt("code")
        guard code == 0 else {
            throw SourceError.invalidResponse("QQ \(method) code \(code.map(String.init) ?? "-")")
        }
        return root
    }

    /// Parse a search response body. Pure, covered by tests.
    /// Throws `.invalidResponse("QQ search code N")` for any non-zero
    /// code — including 2001, the anonymous-caller refusal.
    public static func parse(_ data: Data) throws -> [PlaylistTrack] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SourceError.invalidResponse("QQ search: not JSON")
        }
        return try parse(root)
    }

    static func parse(_ root: [String: Any]) throws -> [PlaylistTrack] {
        let req = root.jsonDict("req") ?? [:]
        let code = req.jsonInt("code") ?? root.jsonInt("code")
        guard code == 0 else {
            throw SourceError.invalidResponse("QQ search code \(code.map(String.init) ?? "-")")
        }
        let body = req.jsonDict("data")?.jsonDict("body") ?? [:]
        let songs = body.jsonArray("item_song")
            ?? body.jsonDict("song")?.jsonArray("list")
            ?? []
        return songs.compactMap(track)
    }

    /// One song as QQ lists it in search results. Accepts both the
    /// search listing's field names (`mid` / `title` / `album.mid`)
    /// and the playlist/album listing's (`songmid` / `songname` /
    /// `albummid`) — same song, different endpoints.
    static func track(_ song: [String: Any]) -> PlaylistTrack? {
        guard let mid = song.jsonString("mid") ?? song.jsonString("songmid"), !mid.isEmpty,
              let rawTitle = song.jsonString("title") ?? song.jsonString("songname") ?? song.jsonString("name"),
              !plainText(rawTitle).trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let title = plainText(rawTitle)
        let artists = (song["singer"] as? [[String: Any]] ?? []).compactMap { $0.jsonString("name") }
        let album = song.jsonDict("album")
        let albumMid = album?.jsonString("mid") ?? album?.jsonString("albummid")
            ?? song.jsonString("albummid") ?? ""
        let albumName = (album?.jsonString("name") ?? album?.jsonString("albumname")
            ?? song.jsonString("albumname")).map(plainText)
        let cover = albumMid.isEmpty ? nil : "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(albumMid).jpg"
        // The search listing itself carries the release date, genre
        // and language (Yingxia `QQMusicCatalog.track`,
        // `MusicCatalog.swift:51-53`): "2005-11-01" for
        // `time_public` — empty for some live recordings — and QQ's
        // numeric `genre` / `language` codes.
        let year = song.jsonString("time_public")
            .flatMap { Int($0.prefix(4)) }.flatMap { $0 > 1900 ? $0 : nil }
        return PlaylistTrack(
            videoId: mid,
            title: title,
            artist: artists.first,
            durationSeconds: song.jsonDouble("interval"),
            coverURLString: cover,
            source: .qq,
            catalogIDs: [.qq: mid],
            album: albumName,
            albumIDs: albumMid.isEmpty ? nil : [.qq: albumMid],
            year: year,
            genre: song.jsonInt("genre").flatMap(MusicGenre.init(qqCode:)),
            language: song.jsonInt("language").flatMap(MusicLanguage.init(qqCode:))
        )
    }
}

// MARK: - NetEase Cloud Music

/// NetEase Cloud Music, searched with NetEase's own search, or
/// through GD Studio's API when that doesn't answer, with durations
/// and covers from NetEase's own song details in one more request.
public struct NeteaseMusicCatalog: MusicCatalogSource {
    public let platform = MusicPlatform.netease
    public let session: URLSession
    public static let pageSize = 20
    static let timeout: TimeInterval = 6
    static let searchEndpoint = URL(string: "https://music.163.com/api/cloudsearch/pc")!
    static let detailEndpoint = URL(string: "https://music.163.com/api/song/detail/")!
    static let gdEndpoint = URL(string: "https://music-api.gdstudio.xyz/api.php")!

    public init(session: URLSession = .shared) { self.session = session }

    public func search(_ query: String, page: Int) async throws -> [PlaylistTrack] {
        // NetEase's own search first: one request that brings
        // durations and covers, outside GD Studio's budget.
        do {
            var components = URLComponents(url: Self.searchEndpoint, resolvingAgainstBaseURL: false)!
            components.queryItems = [
                URLQueryItem(name: "s", value: query),
                URLQueryItem(name: "type", value: "1"),
                URLQueryItem(name: "limit", value: String(Self.pageSize)),
                URLQueryItem(name: "offset", value: String((page - 1) * Self.pageSize)),
            ]
            var request = URLRequest(url: components.url!, timeoutInterval: Self.timeout)
            request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
            let (data, response) = try await session.fetchData(for: request)
            if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let result = root.jsonDict("result") {
                return (result.jsonArray("songs") ?? []).compactMap(Self.track)
            }
        } catch {
            if Task.isCancelled { throw SourceError.cancelled }
            // Fall through to GD Studio.
        }
        return try await searchThroughGD(query, page: page)
    }

    /// GD Studio's copy of the search, then NetEase song details for
    /// durations and covers. GD requests count against its 50/5min
    /// budget (see SourceResolver budgets).
    public func searchThroughGD(_ query: String, page: Int) async throws -> [PlaylistTrack] {
        var components = URLComponents(url: Self.gdEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "types", value: "search"),
            URLQueryItem(name: "source", value: "netease"),
            URLQueryItem(name: "name", value: query),
            URLQueryItem(name: "count", value: String(Self.pageSize)),
            URLQueryItem(name: "pages", value: String(page)),
        ]
        let request = URLRequest(url: components.url!, timeoutInterval: Self.timeout)
        let (data, response) = try await session.fetchData(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SourceError.invalidResponse("GD search HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        var tracks = try Self.parseGD(data)
        guard !tracks.isEmpty else { return [] }
        // Without durations a NetEase song can't be told from a
        // preview, nor merged with QQ's by length.
        if let details = try? await details(tracks.compactMap { $0.catalogIDs?[.netease] }) {
            tracks = tracks.map { track in
                guard let id = track.catalogIDs?[.netease],
                      let detail = details[id] else { return track }
                return PlaylistTrack(
                    videoId: track.videoId, title: track.title, artist: track.artist,
                    durationSeconds: track.durationSeconds ?? detail.duration,
                    coverURLString: track.coverURLString ?? detail.cover,
                    source: track.source, catalogIDs: track.catalogIDs)
            }
        }
        return tracks
    }

    /// A playlist's details (name, cover, `trackCount`) and its
    /// first `limit` songs in order (Yingxia
    /// `NeteaseMusicCatalog.playlist`,
    /// `MusicNeteaseCollections.swift:45-79`, 65b207d; detail
    /// fields as its reader uses them,
    /// `MusicPlaylistReadersChina.swift:39-45`, c7e2eba: name,
    /// `coverImgUrl` at `?param=600y600`, `creator.nickname`,
    /// `trackCount`). Without an account NetEase lists ten songs
    /// in full and the rest by ID, which song details fill in 200
    /// at a time; the details come back in any order, so the
    /// playlist's order is restored from `trackIds`.
    public func playlist(id: String, limit: Int) async throws -> MusicCatalogPlaylist {
        var components = URLComponents(string: "https://music.163.com/api/v6/playlist/detail")!
        components.queryItems = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "n", value: "1000"),
        ]
        let json = try await neteaseJSON(components.url!)
        guard let playlist = json.jsonDict("playlist") else {
            throw SourceError.invalidResponse("NetEase playlist: no detail")
        }
        var tracks = (playlist.jsonArray("tracks") ?? []).compactMap(Self.track)
        let listed = Set(tracks.compactMap { $0.catalogIDs?[.netease] })
        let missing = (playlist.jsonArray("trackIds") ?? [])
            .compactMap { $0.jsonString("id") }.filter { !listed.contains($0) }
        let wanted = Array(missing.prefix(max(0, limit - tracks.count)))
        for start in stride(from: 0, to: wanted.count, by: 200) {
            try Task.checkCancellation()
            let ids = wanted[start..<min(wanted.count, start + 200)]
            var detailComponents = URLComponents(url: Self.detailEndpoint, resolvingAgainstBaseURL: false)!
            detailComponents.queryItems = [URLQueryItem(name: "ids", value: "[" + ids.joined(separator: ",") + "]")]
            let detail = try await neteaseJSON(detailComponents.url!)
            let byID = Dictionary(
                (detail.jsonArray("songs") ?? []).compactMap(Self.track)
                    .compactMap { track in track.catalogIDs?[.netease].map { ($0, track) } },
                uniquingKeysWith: { first, _ in first })
            tracks += ids.compactMap { byID[$0] }
        }
        let cover = playlist.jsonString("coverImgUrl").map {
            $0.components(separatedBy: "?")[0] + "?param=600y600"
        }
        return MusicCatalogPlaylist(
            platform: .netease, id: id, name: playlist.jsonString("name") ?? "",
            coverURLString: cover,
            owner: playlist.jsonDict("creator")?.jsonString("nickname"),
            total: playlist.jsonInt("trackCount"),
            tracks: Array(tracks.prefix(limit)))
    }

    /// Parse a NetEase cloudsearch response body. Pure, tested.
    public static func parseCloudSearch(_ data: Data) throws -> [PlaylistTrack] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root.jsonDict("result") else {
            throw SourceError.invalidResponse("NetEase search: not JSON")
        }
        return (result.jsonArray("songs") ?? []).compactMap(track)
    }

    /// Parse a GD Studio search response body (a bare JSON array).
    /// Pure, tested.
    public static func parseGD(_ data: Data) throws -> [PlaylistTrack] {
        guard let songs = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                throw SourceError.invalidResponse("GD search: \(root.jsonString("error") ?? root.jsonString("msg") ?? "not a list")")
            }
            throw SourceError.invalidResponse("GD search: not JSON")
        }
        return songs.compactMap { song in
            guard let id = song.jsonString("id"), !id.isEmpty,
                  let title = song.jsonString("name"), !title.isEmpty else { return nil }
            let artists: [String]
            if let list = song["artist"] as? [String] { artists = list }
            else if let list = song["artist"] as? [[String: Any]] { artists = list.compactMap { $0.jsonString("name") } }
            else if let single = song.jsonString("artist") { artists = [single] }
            else { artists = [] }
            return PlaylistTrack(
                videoId: id, title: title, artist: artists.first,
                durationSeconds: nil, coverURLString: nil,
                source: .netease, catalogIDs: [.netease: id])
        }
    }

    /// Song details for a batch of NetEase ids (<= 200 per call).
    func details(_ ids: [String]) async throws -> [String: (duration: Double?, cover: String?)] {
        var components = URLComponents(url: Self.detailEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "ids", value: "[" + ids.joined(separator: ",") + "]")]
        var request = URLRequest(url: components.url!, timeoutInterval: Self.timeout)
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.fetchData(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SourceError.invalidResponse("NetEase details: bad response")
        }
        return Self.parseDetails(root)
    }

    /// Parse a song/detail response object. Pure, tested.
    static func parseDetails(_ root: [String: Any]) -> [String: (duration: Double?, cover: String?)] {
        var out: [String: (duration: Double?, cover: String?)] = [:]
        for song in root.jsonArray("songs") ?? [] {
            guard let id = song.jsonString("id") else { continue }
            let milliseconds = song.jsonDouble("duration") ?? song.jsonDouble("dt")
            let album = song.jsonDict("album") ?? song.jsonDict("al")
            let picture = album?.jsonString("picUrl")
            out[id] = (
                duration: milliseconds.map { $0 / 1000 },
                cover: picture.map { $0 + "?param=300y300" }
            )
        }
        return out
    }

    /// One song as NetEase lists it in cloudsearch results.
    static func track(_ song: [String: Any]) -> PlaylistTrack? {
        guard let id = song.jsonString("id"), !id.isEmpty,
              let title = song.jsonString("name"), !title.isEmpty else { return nil }
        let artists = (song.jsonArray("ar") ?? song.jsonArray("artists") ?? [])
            .compactMap { $0.jsonString("name") }
        let album = song.jsonDict("al") ?? song.jsonDict("album")
        let milliseconds = song.jsonDouble("dt") ?? song.jsonDouble("duration")
        let cover = album?.jsonString("picUrl").map {
            $0.replacingOccurrences(of: "http://", with: "https://", options: .anchored) + "?param=300y300"
        }
        let albumID = album?.jsonString("id")
        return PlaylistTrack(
            videoId: id, title: title, artist: artists.first,
            durationSeconds: milliseconds.map { $0 / 1000 },
            coverURLString: cover,
            source: .netease, catalogIDs: [.netease: id],
            album: album?.jsonString("name"),
            albumIDs: albumID.map { [.netease: $0] })
    }
}

// MARK: - Search merge (full MusicMatching, Phase 4)
//
// The merge is `MusicMatching.merge`: same-recording entries from
// several catalogs show once with the union of their platform IDs
// (so the resolver can try every channel for the recording), and
// an optional query ranks the merged list (direct hits first).
// `normalize` stays for callers that only need the old
// title+artist key (artist dedupe in search results).

public enum SourcedSearch {
    /// Normalize for dedupe: lowercase, keep only letters/digits.
    public static func normalize(_ text: String) -> String {
        text.lowercased().unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map { String($0) }.joined()
    }

    /// Merge per-catalog result lists in platform order, dropping
    /// later duplicates of a recording already seen. Pure, tested.
    /// With a `query`, the merged list is ranked (direct hits
    /// first); without one, platform order is kept.
    public static func merge(_ lists: [[PlaylistTrack]], query: String? = nil) -> [PlaylistTrack] {
        MusicMatching.merge(lists, query: query)
    }
}
