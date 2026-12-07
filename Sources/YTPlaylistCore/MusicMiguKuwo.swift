import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Migu + Kuwo catalogs (Yingxia `MusicMiguKuwo.swift`)
//
// Adapted from Yingxia's Migu/Kuwo search (itself from the BakaMusic
// plugins): the same public anonymous endpoints and the same response
// shapes, rewritten against this plugin's JSON helpers, PlaylistTrack
// and URLSession transport. Migu's `signing` / `deviceID` are the
// Android client's public constants as Yingxia's source carries them
// (not our keys); if Migu rotates them, search fails and the failure
// surfaces per-platform. Both searches are verified live from this
// VM (see VERIFICATION.md §15); QQ's 2001 problem does not apply
// here — these two answer anonymous callers from datacenter IPs.

// MARK: - Migu

/// Migu's app search. A Migu song needs two IDs to play, so its song
/// ID is "contentId_copyrightId" (the migu channel splits it back
/// apart at resolve time).
public struct MiguMusicCatalog: MusicCatalogSource {
    public let platform = MusicPlatform.migu
    public let session: URLSession
    public static let pageSize = 20
    static let timeout: TimeInterval = 6
    static let endpoint = URL(string: "https://jadeite.migu.cn/music_search/v3/search/searchAll")!
    /// The Android app's device ID and signing constants, as its
    /// search requests carry them (Yingxia `MusicMiguKuwo.swift`).
    static let deviceID = "963B7AA0D21511ED807EE5846EC87D20"
    static let signing = "6cdc72a439cef99a3418d2a78aa28c73yyapp2d16148780a1dcc7408e06336b98cfd50"
    static let appAgent = "Mozilla/5.0 (Linux; U; Android 11.0.0; zh-cn; MI 11 Build/OPR1.170623.032) AppleWebKit/534.30 (KHTML, like Gecko) Version/4.0 Mobile Safari/534.30"

    public init(session: URLSession = .shared) { self.session = session }

    public func search(_ query: String, page: Int) async throws -> [PlaylistTrack] {
        let request = Self.request(query: query, page: page)
        let (data, response) = try await session.fetchData(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SourceError.invalidResponse("Migu search HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        return try Self.parse(data)
    }

    /// The signed search request. `sign` is MD5 of
    /// query + signing + deviceID + millisecond timestamp, sent
    /// with the timestamp and device ID as headers. Split out so
    /// tests can pin the timestamp and check the exact signature.
    static func request(query: String, page: Int, timestampMilliseconds: Int? = nil) -> URLRequest {
        let time = String(timestampMilliseconds ?? Int(Date().timeIntervalSince1970 * 1000))
        let sign = MD5.hex(query + signing + deviceID + time)
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "isCorrect", value: "0"),
            URLQueryItem(name: "isCopyright", value: "1"),
            URLQueryItem(name: "searchSwitch", value: #"{"song":1,"album":0,"singer":0,"tagSong":1,"mvSong":0,"bestShow":1,"songlist":0,"lyricSong":0}"#),
            URLQueryItem(name: "pageSize", value: String(pageSize)),
            URLQueryItem(name: "text", value: query),
            URLQueryItem(name: "pageNo", value: String(page)),
            URLQueryItem(name: "sort", value: "0"),
            URLQueryItem(name: "sid", value: "USS"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: timeout)
        request.setValue("A_music_3.6.1", forHTTPHeaderField: "uiVersion")
        request.setValue(deviceID, forHTTPHeaderField: "deviceId")
        request.setValue(time, forHTTPHeaderField: "timestamp")
        request.setValue(sign, forHTTPHeaderField: "sign")
        request.setValue("0146921", forHTTPHeaderField: "channel")
        request.setValue(appAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    /// Parse a search response body. Pure, covered by tests.
    public static func parse(_ data: Data) throws -> [PlaylistTrack] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SourceError.invalidResponse("Migu search: not JSON")
        }
        guard root.jsonString("code") == "000000" else {
            throw SourceError.invalidResponse("Migu search code \(root.jsonString("code") ?? "-")")
        }
        // Results come in groups (a song and its other versions);
        // each entry is a song. `resultList` is an array of arrays,
        // so it needs a direct cast — the `jsonArray` helper only
        // reads one level of dictionaries.
        let groups = (root.jsonDict("songResultData")?["resultList"] as? [[[String: Any]]]) ?? []
        return groups.flatMap { $0 }.compactMap(track)
    }

    /// One song as Migu lists it in search results.
    static func track(_ song: [String: Any]) -> PlaylistTrack? {
        guard let content = song.jsonString("contentId"), !content.isEmpty,
              let copyright = song.jsonString("copyrightId"), !copyright.isEmpty,
              let rawTitle = song.jsonString("name") ?? song.jsonString("songName"),
              !plainText(rawTitle).trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let title = plainText(rawTitle)
        let artists = (song.jsonArray("singerList") ?? []).compactMap { $0.jsonString("name") }
        let picture = song.jsonString("img3") ?? song.jsonString("img2") ?? song.jsonString("img1")
        let cover = picture.map { $0.hasPrefix("http") ? $0 : "https://d.musicapp.migu.cn" + $0 }
        let album = song.jsonString("album")
        return PlaylistTrack(
            videoId: content + "_" + copyright,
            title: title,
            artist: artists.first,
            durationSeconds: song.jsonDouble("duration"),
            coverURLString: cover,
            source: .migu,
            catalogIDs: [.migu: content + "_" + copyright],
            album: album
        )
    }

    /// The two IDs in a Migu song ID.
    public static func ids(_ songID: String) -> (content: String, copyright: String)? {
        let parts = songID.split(separator: "_", maxSplits: 1).map(String.init)
        return parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty ? (parts[0], parts[1]) : nil
    }
}

// MARK: - Kuwo

/// Kuwo's own search, as its Android app asks it.
public struct KuwoMusicCatalog: MusicCatalogSource {
    public let platform = MusicPlatform.kuwo
    public let session: URLSession
    public static let pageSize = 20
    static let timeout: TimeInterval = 6
    static let endpoint = URL(string: "https://search.kuwo.cn/r.s")!

    public init(session: URLSession = .shared) { self.session = session }

    public func search(_ query: String, page: Int) async throws -> [PlaylistTrack] {
        var components = URLComponents(url: Self.endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client", value: "kt"),
            URLQueryItem(name: "all", value: query),
            URLQueryItem(name: "pn", value: String(page - 1)),
            URLQueryItem(name: "rn", value: String(Self.pageSize)),
            URLQueryItem(name: "uid", value: "2574109560"),
            URLQueryItem(name: "ver", value: "kwplayer_ar_8.5.4.2"),
            URLQueryItem(name: "vipver", value: "1"),
            URLQueryItem(name: "ft", value: "music"),
            URLQueryItem(name: "cluster", value: "0"),
            URLQueryItem(name: "strategy", value: "2012"),
            URLQueryItem(name: "encoding", value: "utf8"),
            URLQueryItem(name: "rformat", value: "json"),
            URLQueryItem(name: "vermerge", value: "1"),
            URLQueryItem(name: "mobi", value: "1"),
        ]
        let request = URLRequest(url: components.url!, timeoutInterval: Self.timeout)
        let (data, response) = try await session.fetchData(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SourceError.invalidResponse("Kuwo search HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        return try Self.parse(data)
    }

    /// Parse a search response body. Pure, covered by tests.
    public static func parse(_ data: Data) throws -> [PlaylistTrack] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let songs = root.jsonArray("abslist") else {
            throw SourceError.invalidResponse("Kuwo search: no list")
        }
        return songs.compactMap(track)
    }

    /// One song as Kuwo lists it in search results.
    static func track(_ song: [String: Any]) -> PlaylistTrack? {
        guard let rid = song.jsonString("MUSICRID"),
              let rawTitle = song.jsonString("NAME"),
              !plainText(rawTitle).trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let id = rid.replacingOccurrences(of: "MUSIC_", with: "")
        guard !id.isEmpty else { return nil }
        let title = plainText(rawTitle)
        // Several artists come joined with "&".
        let artists = (song.jsonString("ARTIST") ?? "")
            .components(separatedBy: "&")
            .map { plainText($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        // "120/s3s94/93/211513640.jpg": the size folder, then the
        // cover's path — the 500px cover takes the path from the
        // first slash on.
        let cover = song.jsonString("web_albumpic_short").flatMap { short in
            short.firstIndex(of: "/").flatMap { URL(string: "https://img4.kuwo.cn/star/albumcover/500" + short[$0...]) }
        }
        return PlaylistTrack(
            videoId: id,
            title: title,
            artist: artists.first,
            durationSeconds: song.jsonDouble("DURATION"),
            coverURLString: cover?.absoluteString,
            source: .kuwo,
            catalogIDs: [.kuwo: id],
            album: song.jsonString("ALBUM").map(plainText)
        )
    }
}
