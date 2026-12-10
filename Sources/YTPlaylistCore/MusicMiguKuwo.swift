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

    /// A playlist's details (title, cover, owner, total) and its
    /// first `limit` songs (Yingxia `MusicPlaylistReader.readMigu`,
    /// `MusicPlaylistReadersChina.swift:152-183`, c7e2eba): the
    /// playlist's own info from
    /// `app.c.nf.migu.cn/MIGUM3.0/resource/playlist/v2.0`, then
    /// its songs 100 at a time from
    /// `MIGUM2.0/v1.0/user/queryMusicListSongs.do`, up to 60
    /// pages, with the iPhone Safari agent Yingxia's reader uses
    /// (`MusicPlaylistImport.swift:167-168`, c7e2eba). Stops on an
    /// empty page or when the count reaches `totalCount`; a
    /// repeated page ends the list.
    public func playlist(id: String, limit: Int) async throws -> MusicCatalogPlaylist {
        let info = try await miguJSON(url: Self.playlistInfoURL(id: id))
        guard info.jsonString("code") == "000000",
              let data = info.jsonDict("data"),
              let title = data.jsonString("title") else {
            throw SourceError.invalidResponse("Migu playlist: not found")
        }
        var songs: [PlaylistTrack] = []
        var seen = Set<String>()
        for page in 1...60 where songs.count < limit {
            try Task.checkCancellation()
            let json = try await miguJSON(url: Self.playlistSongsURL(id: id, page: page))
            let found = Self.playlistSongs(json).filter { seen.insert($0.videoId).inserted }
            songs += found
            if found.isEmpty || songs.count >= json.jsonInt("totalCount") ?? 0 { break }
        }
        let cover = (data.jsonDict("imgItem")?.jsonString("img") ?? data.jsonString("originalImgUrl"))
        return MusicCatalogPlaylist(
            platform: .migu, id: id, name: plainText(title),
            coverURLString: cover,
            owner: data.jsonString("ownerName"),
            total: data.jsonInt("musicNum"),
            tracks: Array(songs.prefix(limit)))
    }

    /// The iPhone Safari agent Yingxia's playlist reader sends
    /// Migu (its own search uses the Android app agent instead).
    static let phoneAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    static func playlistInfoURL(id: String) -> URL {
        var components = URLComponents(string: "https://app.c.nf.migu.cn/MIGUM3.0/resource/playlist/v2.0")!
        components.queryItems = [URLQueryItem(name: "playlistId", value: id)]
        return components.url!
    }

    static func playlistSongsURL(id: String, page: Int) -> URL {
        var components = URLComponents(string: "https://app.c.nf.migu.cn/MIGUM2.0/v1.0/user/queryMusicListSongs.do")!
        components.queryItems = [
            URLQueryItem(name: "musicListId", value: id),
            URLQueryItem(name: "pageNo", value: String(page)),
            URLQueryItem(name: "pageSize", value: "100"),
        ]
        return components.url!
    }

    /// One Migu playlist request with the phone agent. Pure
    /// transport; the caller checks the body's `code`.
    func miguJSON(url: URL) async throws -> [String: Any] {
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.setValue(Self.phoneAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.fetchData(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SourceError.invalidResponse("Migu playlist HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        return root
    }

    /// The songs on one Migu playlist page. Pure, tested.
    /// (Yingxia `miguSongs`,
    /// `MusicPlaylistReadersChina.swift:186-210`, c7e2eba: song
    /// ID `contentId_copyrightId`, artists from `artists` or the
    /// `singer` string, cover the last `albumImgs` entry,
    /// duration from the `length` "m:ss" string.)
    static func playlistSongs(_ root: [String: Any]) -> [PlaylistTrack] {
        (root.jsonArray("list") ?? []).compactMap { song in
            guard let content = song.jsonString("contentId"), !content.isEmpty,
                  let copyright = song.jsonString("copyrightId"), !copyright.isEmpty,
                  let rawTitle = song.jsonString("songName"),
                  !plainText(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            var artists = (song.jsonArray("artists") ?? []).compactMap { $0.jsonString("name") }
            if artists.isEmpty {
                // Yingxia splits the singer string with
                // `MusicPlaylistText.split` (Wave 4); until then,
                // the "&" / "，" split is the same first cut.
                artists = (song.jsonString("singer") ?? "")
                    .components(separatedBy: CharacterSet(charactersIn: "&，,"))
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }
            let cover = (song.jsonArray("albumImgs") ?? []).compactMap { $0.jsonString("img") }.last
            let id = content + "_" + copyright
            return PlaylistTrack(
                videoId: id, title: plainText(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines), artist: artists.first,
                durationSeconds: seconds(song.jsonString("length")),
                coverURLString: cover, source: .migu, catalogIDs: [.migu: id],
                album: song.jsonString("album"))
        }
    }

    /// "3:52" / "1:02:03" in seconds (Yingxia
    /// `MusicPlaylistReader.seconds`,
    /// `MusicPlaylistImport.swift:363-375`, c7e2eba).
    static func seconds(_ text: String?) -> Double? {
        guard let text, !text.isEmpty else { return nil }
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":").map { Double($0) }
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil }) else { return nil }
        let value = parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
        return value > 0 ? value : nil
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

    /// A playlist's details (title, cover, owner, total) and its
    /// first `limit` songs (Yingxia `MusicPlaylistReader.readKuwo`,
    /// `MusicPlaylistReadersChina.swift:71-109`, c7e2eba):
    /// `nplserver.kuwo.cn/pl.svc?op=getlistinfo`, pages 0..<50,
    /// 300 per page, deduped by song ID. A page the server sends
    /// again (it ignores the page number) ends the list, as do an
    /// empty page and reaching `total`. `result` must be "ok" with
    /// a title, else the playlist is not found.
    public func playlist(id: String, limit: Int) async throws -> MusicCatalogPlaylist {
        var songs: [PlaylistTrack] = []
        var seen = Set<String>()
        var info: [String: Any]?
        for page in 0..<50 where songs.count < limit {
            try Task.checkCancellation()
            var components = URLComponents(string: "https://nplserver.kuwo.cn/pl.svc")!
            components.queryItems = [
                URLQueryItem(name: "op", value: "getlistinfo"),
                URLQueryItem(name: "pid", value: id),
                URLQueryItem(name: "pn", value: String(page)),
                URLQueryItem(name: "rn", value: "300"),
                URLQueryItem(name: "encode", value: "utf8"),
                URLQueryItem(name: "keyset", value: "pl2012"),
                URLQueryItem(name: "identity", value: "kuwo"),
                URLQueryItem(name: "pcmp4", value: "1"),
                URLQueryItem(name: "vipver", value: "MUSIC_9.0.5.0_W1"),
                URLQueryItem(name: "newver", value: "1"),
            ]
            let request = URLRequest(url: components.url!, timeoutInterval: Self.timeout)
            let (data, response) = try await session.fetchData(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  root.jsonString("result") == "ok", root.jsonString("title") != nil else {
                throw SourceError.invalidResponse("Kuwo playlist: not found")
            }
            if info == nil { info = root }
            let found = Self.playlistSongs(root).filter { seen.insert($0.videoId).inserted }
            songs += found
            if found.isEmpty || songs.count >= root.jsonInt("total") ?? 0 { break }
        }
        guard let info else { throw SourceError.invalidResponse("Kuwo playlist: not found") }
        return MusicCatalogPlaylist(
            platform: .kuwo, id: id, name: info.jsonString("title") ?? "",
            coverURLString: Self.kuwoCover(info.jsonString("pic")),
            owner: info.jsonString("uname"),
            total: info.jsonInt("total"),
            tracks: Array(songs.prefix(limit)))
    }

    /// The songs on one Kuwo playlist page. Pure, tested.
    /// (Yingxia `kuwoSongs`,
    /// `MusicPlaylistReadersChina.swift:112-129`, c7e2eba.)
    static func playlistSongs(_ root: [String: Any]) -> [PlaylistTrack] {
        (root.jsonArray("musiclist") ?? []).compactMap { song in
            guard let id = song.jsonString("id"), !id.isEmpty,
                  let rawTitle = song.jsonString("name"),
                  !plainText(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let artists = (song.jsonString("artist") ?? "")
                .components(separatedBy: "&")
                .map { plainText($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            return PlaylistTrack(
                videoId: id, title: plainText(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines), artist: artists.first,
                durationSeconds: song.jsonDouble("duration"),
                coverURLString: Self.kuwoCover(song.jsonString("albumpic")),
                source: .kuwo, catalogIDs: [.kuwo: id],
                album: song.jsonString("album").map(plainText))
        }
    }

    /// Kuwo's covers come 120 or 150 pixels on a side; the same
    /// path serves 500 (Yingxia `kuwoCover`,
    /// `MusicPlaylistReadersChina.swift:132-146`, c7e2eba).
    static func kuwoCover(_ text: String?) -> String? {
        guard var text, !text.isEmpty else { return nil }
        text = text.replacingOccurrences(of: "http://", with: "https://", options: .anchored)
        text = text.replacingOccurrences(of: "albumcover/120/", with: "albumcover/500/")
            .replacingOccurrences(of: "albumcover/150/", with: "albumcover/500/")
            .replacingOccurrences(of: "_150.jpg", with: "_700.jpg")
        return text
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
