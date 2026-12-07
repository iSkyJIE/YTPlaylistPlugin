import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - NetEase collections + browse (Yingxia `MusicNeteaseCollections.swift`, `MusicBrowse.swift` NetEase part)
//
// Adapted from Yingxia: album/playlist search, album tracks,
// playlist tracks with the long-list backfill, charts, recommended
// playlists and new albums. One deliberate deviation: Yingxia
// searches collections through `/api/search/get/web` (type 10 /
// 1000); that endpoint answers this VM with an AES-encrypted
// `{"result": "<hex>"}` blob instead of JSON (verified 2026-12-07
// — the same gateway that serves cloudsearch plainly), so collection
// search goes through `/api/cloudsearch/pc` instead (type 10
// albums, 1000 playlists — the endpoint the song search already
// uses, verified live). The parse shape is the same. None of this
// counts against GD Studio's budget.

extension NeteaseMusicCatalog: MusicCollectionSource {
    /// NetEase's own search: albums and playlists. Not counted
    /// against GD's budget.
    public func searchCollections(_ query: String, kind: MusicCollection.Kind, page: Int) async throws -> [MusicCollection] {
        var components = URLComponents(url: Self.searchEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "s", value: query),
            URLQueryItem(name: "type", value: kind == .album ? "10" : "1000"),
            URLQueryItem(name: "limit", value: String(Self.pageSize)),
            URLQueryItem(name: "offset", value: String((page - 1) * Self.pageSize)),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: Self.timeout)
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.fetchData(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SourceError.invalidResponse("NetEase collections HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SourceError.invalidResponse("NetEase collections: not JSON")
        }
        return Self.parseCollections(root, kind: kind)
    }

    public func tracks(of collection: MusicCollection) async throws -> [PlaylistTrack] {
        switch collection.kind {
        case .album:
            let json = try await neteaseJSON(URL(string: "https://music.163.com/api/v1/album/\(collection.collectionID)")!)
            return ((json.jsonArray("songs") ?? json.jsonDict("album")?.jsonArray("songs")) ?? []).compactMap(Self.track)
        case .playlist:
            var components = URLComponents(string: "https://music.163.com/api/v6/playlist/detail")!
            components.queryItems = [
                URLQueryItem(name: "id", value: collection.collectionID),
                URLQueryItem(name: "n", value: "1000"),
            ]
            let json = try await neteaseJSON(components.url!)
            var tracks = (json.jsonDict("playlist")?.jsonArray("tracks") ?? []).compactMap(Self.track)
            // Long playlists list only their first tracks in full,
            // the rest by ID — backfill the missing ones in batches
            // of 200 through song/detail.
            let listed = Set(tracks.compactMap { $0.catalogIDs?[.netease] })
            let missing = (json.jsonDict("playlist")?.jsonArray("trackIds") ?? [])
                .compactMap { $0.jsonString("id") }.filter { !listed.contains($0) }
            let wanted = Array(missing.prefix(max(0, MusicCollections.trackLimit - tracks.count)))
            for start in stride(from: 0, to: wanted.count, by: 200) {
                let ids = wanted[start..<min(wanted.count, start + 200)]
                var detailComponents = URLComponents(url: Self.detailEndpoint, resolvingAgainstBaseURL: false)!
                detailComponents.queryItems = [URLQueryItem(name: "ids", value: "[" + ids.joined(separator: ",") + "]")]
                let detail = try await neteaseJSON(detailComponents.url!)
                tracks += (detail.jsonArray("songs") ?? []).compactMap(Self.track)
            }
            return Array(tracks.prefix(MusicCollections.trackLimit))
        }
    }

    /// One NetEase request with the referer the API expects; a
    /// non-200 `code` in the body is a failure.
    func neteaseJSON(_ url: URL) async throws -> [String: Any] {
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.fetchData(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SourceError.invalidResponse("NetEase: bad response")
        }
        if let code = root.jsonInt("code"), code != 200 {
            throw SourceError.invalidResponse("NetEase code \(code)")
        }
        return root
    }

    /// Parse a collection search response. Pure, covered by tests.
    static func parseCollections(_ root: [String: Any], kind: MusicCollection.Kind) -> [MusicCollection] {
        switch kind {
        case .album: (root.jsonDict("result")?.jsonArray("albums") ?? []).compactMap(album)
        case .playlist: (root.jsonDict("result")?.jsonArray("playlists") ?? []).compactMap(playlist)
        }
    }

    /// An album as search results and new releases list it. Pure.
    static func album(_ album: [String: Any]) -> MusicCollection? {
        guard let id = album.jsonString("id"),
              let name = album.jsonString("name") else { return nil }
        let year = album.jsonDouble("publishTime").map {
            let year = Calendar(identifier: .gregorian).component(.year, from: Date(timeIntervalSince1970: $0 / 1000))
            return String(year)
        }
        return MusicCollection(
            kind: .album, platform: .netease, collectionID: id, title: name,
            subtitle: album.jsonDict("artist")?.jsonString("name"),
            artworkURLString: album.jsonString("picUrl").map { $0 + "?param=300y300" },
            trackCount: album.jsonInt("size"), year: year)
    }

    /// A playlist as search results, charts and recommendations list
    /// it (recommendations name the cover `picUrl`). Pure.
    static func playlist(_ list: [String: Any]) -> MusicCollection? {
        guard let id = list.jsonString("id"),
              let name = list.jsonString("name") else { return nil }
        // Cover URLs carry watermark parameters; the plain image is enough.
        let cover = (list.jsonString("coverImgUrl") ?? list.jsonString("picUrl"))
            .map { $0.components(separatedBy: "?")[0] + "?param=300y300" }
        return MusicCollection(
            kind: .playlist, platform: .netease, collectionID: id, title: name,
            subtitle: list.jsonDict("creator")?.jsonString("nickname"),
            artworkURLString: cover,
            trackCount: list.jsonInt("trackCount"))
    }

    /// Artist search (cloudsearch type 100): artists by name, for
    /// the artist page. Pure parse in `parseArtists`.
    public func searchArtists(_ query: String, page: Int) async throws -> [MusicArtist] {
        var components = URLComponents(url: Self.searchEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "s", value: query),
            URLQueryItem(name: "type", value: "100"),
            URLQueryItem(name: "limit", value: String(Self.pageSize)),
            URLQueryItem(name: "offset", value: String((page - 1) * Self.pageSize)),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: Self.timeout)
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.fetchData(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SourceError.invalidResponse("NetEase artists HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SourceError.invalidResponse("NetEase artists: not JSON")
        }
        return Self.parseArtists(root)
    }

    /// Parse a NetEase artist search response (cloudsearch type
    /// 100). Pure, covered by tests. Artists are shown on the
    /// artist page, not played — they carry no songs themselves.
    static func parseArtists(_ root: [String: Any]) -> [MusicArtist] {
        (root.jsonDict("result")?.jsonArray("artists") ?? []).compactMap { artist in
            guard let id = artist.jsonString("id"),
                  let name = artist.jsonString("name") else { return nil }
            return MusicArtist(
                artistID: id, name: name, platform: .netease,
                artworkURLString: artist.jsonString("picUrl"),
                albumCount: artist.jsonInt("albumSize"),
                songCount: artist.jsonInt("musicSize"))
        }
    }
}

extension NeteaseMusicCatalog: MusicBrowseSource {
    /// NetEase's charts (its official ones first), recommended
    /// playlists and new albums, from its own web API: none of it
    /// counts against GD Studio's budget.
    public func browseSections() async throws -> [MusicBrowseSection] {
        async let charts = try? neteaseJSON(URL(string: "https://music.163.com/api/toplist")!)
        async let lists = try? neteaseJSON({
            var components = URLComponents(string: "https://music.163.com/api/personalized/playlist")!
            components.queryItems = [URLQueryItem(name: "limit", value: String(MusicBrowse.shelfSize))]
            return components.url!
        }())
        async let albums = try? neteaseJSON({
            var components = URLComponents(string: "https://music.163.com/api/album/new")!
            components.queryItems = [
                URLQueryItem(name: "area", value: "ALL"),
                URLQueryItem(name: "offset", value: "0"),
                URLQueryItem(name: "limit", value: String(MusicBrowse.shelfSize)),
                URLQueryItem(name: "total", value: "true"),
            ]
            return components.url!
        }())
        let answers = await (charts, lists, albums)
        guard answers.0 != nil || answers.1 != nil || answers.2 != nil else {
            throw SourceError.invalidResponse("NetEase browse: no answer")
        }
        return Self.parseBrowse(charts: answers.0, playlists: answers.1, albums: answers.2)
    }

    /// Parse the three browse answers into shelves. Pure, tested.
    static func parseBrowse(charts: [String: Any]?, playlists: [String: Any]?, albums: [String: Any]?) -> [MusicBrowseSection] {
        var top: [MusicCollection] = []
        var more: [MusicCollection] = []
        for chart in charts?.jsonArray("list") ?? [] {
            guard let list = playlist(chart) else { continue }
            // The official charts (soaring, new, original, hot)
            // carry a type; the rest are by genre or partner.
            if let type = chart.jsonString("ToplistType"), !type.isEmpty { top.append(list) } else { more.append(list) }
        }
        let lists = (playlists?.jsonArray("result") ?? []).compactMap(playlist)
        let newAlbums = (albums?.jsonArray("albums") ?? []).compactMap(album)
        return [(MusicBrowse.charts, top), (MusicBrowse.playlists, lists),
                (MusicBrowse.albums, newAlbums), (MusicBrowse.moreCharts, more)]
            .filter { !$0.1.isEmpty }
            .map { MusicBrowseSection(id: $0.0, title: QQMusicCatalog.shelfTitle($0.0), collections: Array($0.1.prefix(MusicBrowse.shelfSize * 2))) }
    }
}
