import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - QQ collections + browse (Yingxia `MusicCollectionCatalogs.swift`, `MusicBrowse.swift` QQ part)
//
// Adapted from Yingxia: the same musicu.fcg gateway (see
// QQMusicCatalog.call), the same modules — album search
// (`search_type` 2), playlist search (`search_type` 3), album
// tracks (`musichallAlbum.AlbumSongList`), playlist tracks
// (`srfDissInfo.aiDissInfo`), charts (`musicToplist`), playlist
// square (`playlist.PlayListPlazaServer`), new albums
// (`newalbum.NewAlbumServer`) — rewritten against this plugin's
// JSON helpers and PlaylistTrack. A chart opens as a playlist
// whose ID is the chart's, prefixed `toplist:`, and `tracks(of:)`
// asks for the chart. QQ answers code 2001 to anonymous callers
// from datacenter IPs (same as song search); the failure surfaces
// per-section, never as a failed page.

extension QQMusicCatalog: MusicCollectionSource {
    public func searchCollections(_ query: String, kind: MusicCollection.Kind, page: Int) async throws -> [MusicCollection] {
        let json = try await call(
            module: "music.search.SearchCgiService", method: "DoSearchForQQMusicMobile",
            param: ["query": query, "num_per_page": Self.pageSize, "page_num": page,
                    "search_type": kind == .album ? 2 : 3,
                    "searchid": String(UInt64.random(in: 1_000_000_000...9_999_999_999))])
        return Self.parseCollections(json, kind: kind)
    }

    public func tracks(of collection: MusicCollection) async throws -> [PlaylistTrack] {
        if let chart = Self.chartID(collection) { return try await chartTracks(chart) }
        switch collection.kind {
        case .album:
            var tracks: [PlaylistTrack] = []
            while tracks.count < MusicCollections.trackLimit {
                let json = try await call(
                    module: "music.musichallAlbum.AlbumSongList", method: "GetAlbumSongList",
                    param: ["albumMid": collection.collectionID, "begin": tracks.count, "num": 100, "order": 2])
                let (page, total) = Self.parseAlbum(json)
                tracks += page
                if page.isEmpty || tracks.count >= total { break }
            }
            return tracks
        case .playlist:
            let json = try await call(
                module: "music.srfDissInfo.aiDissInfo", method: "uniform_get_Dissinfo",
                param: ["disstid": Int(collection.collectionID) ?? 0, "userinfo": 1, "tag": 1,
                        "is_pc": 1, "orderlist": 1, "song_begin": 0,
                        "song_num": MusicCollections.trackLimit, "onlysonglist": 0])
            return Self.parsePlaylist(json)
        }
    }

    /// A playlist's details (`dirinfo`: title, cover, `songnum`)
    /// and its first `limit` songs, a page at a time (Yingxia
    /// `QQMusicCatalog.playlist`,
    /// `MusicCollectionCatalogs.swift:63-95`, 65b207d; detail fields
    /// as its reader uses them,
    /// `MusicPlaylistReadersChina.swift:57-63`, c7e2eba:
    /// `title`, `picurl`, `creator.nick` or `host_nick`,
    /// `songnum`). Pages of 300; stops on an empty page or when
    /// the count reaches the playlist's total.
    public func playlist(id: String, limit: Int) async throws -> MusicCatalogPlaylist {
        var tracks: [PlaylistTrack] = []
        var detail: [String: Any]?
        while tracks.count < limit {
            try Task.checkCancellation()
            let json = try await call(
                module: "music.srfDissInfo.aiDissInfo", method: "uniform_get_Dissinfo",
                param: ["disstid": Int(id) ?? 0, "userinfo": 1, "tag": 1,
                        "is_pc": 1, "orderlist": 1, "song_begin": tracks.count,
                        "song_num": min(300, limit - tracks.count), "onlysonglist": 0])
            if detail == nil { detail = json.jsonDict("req")?.jsonDict("data")?.jsonDict("dirinfo") }
            let page = Self.parsePlaylist(json)
            tracks += page
            let total = json.jsonDict("req")?.jsonDict("data")?.jsonInt("total_song_num")
                ?? detail?.jsonInt("songnum") ?? 0
            if page.isEmpty || tracks.count >= total { break }
        }
        let name = detail?.jsonString("title") ?? ""
        guard !name.isEmpty else { throw SourceError.invalidResponse("QQ playlist: no detail") }
        return MusicCatalogPlaylist(
            platform: .qq, id: id, name: plainText(name),
            coverURLString: detail?.jsonString("picurl"),
            owner: detail?.jsonDict("creator")?.jsonString("nick").map(plainText)
                ?? detail?.jsonString("host_nick").map(plainText),
            total: detail?.jsonInt("songnum"),
            tracks: Array(tracks.prefix(limit)))
    }

    /// Parse a collection search response. Pure, covered by tests.
    static func parseCollections(_ root: [String: Any], kind: MusicCollection.Kind) -> [MusicCollection] {
        let body = root.jsonDict("req")?.jsonDict("data")?.jsonDict("body") ?? [:]
        switch kind {
        case .album:
            return (body.jsonArray("item_album") ?? []).compactMap { album in
                guard let mid = album.jsonString("albummid") ?? album.jsonString("albumMID"), !mid.isEmpty,
                      let name = album.jsonString("name") ?? album.jsonString("albumName") else { return nil }
                let singers = (album.jsonArray("singer_list") ?? []).compactMap { $0.jsonString("name") }
                return MusicCollection(
                    kind: .album, platform: .qq, collectionID: mid, title: plainText(name),
                    subtitle: singers.isEmpty ? album.jsonString("singer").map(plainText) : singers.joined(separator: " / "),
                    artworkURLString: "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(mid).jpg",
                    trackCount: album.jsonInt("song_num"),
                    year: album.jsonString("publish_date").map { String($0.prefix(4)) })
            }
        case .playlist:
            return (body.jsonArray("item_songlist") ?? []).compactMap { list in
                guard let id = list.jsonString("dissid"), !id.isEmpty,
                      let name = list.jsonString("dissname") else { return nil }
                return MusicCollection(
                    kind: .playlist, platform: .qq, collectionID: id, title: plainText(name),
                    subtitle: list.jsonString("nickname").map(plainText),
                    artworkURLString: list.jsonString("logo") ?? list.jsonString("imgurl"),
                    trackCount: list.jsonInt("songnum") ?? list.jsonInt("song_count"))
            }
        }
    }

    /// Parse an album track page: (tracks, total). Pure, tested.
    /// Entries nest the song under `songInfo`; a bare entry (same
    /// fields at top level) parses too, so a shape change degrades
    /// to fewer tracks instead of none.
    static func parseAlbum(_ root: [String: Any]) -> ([PlaylistTrack], Int) {
        let data = root.jsonDict("req")?.jsonDict("data") ?? [:]
        let songs = (data.jsonArray("songList") ?? []).compactMap { entry in
            entry.jsonDict("songInfo").flatMap(Self.track) ?? Self.track(entry)
        }
        return (songs, data.jsonInt("totalNum") ?? songs.count)
    }

    /// Parse a playlist track list. Pure, tested.
    static func parsePlaylist(_ root: [String: Any]) -> [PlaylistTrack] {
        (root.jsonDict("req")?.jsonDict("data")?.jsonArray("songlist") ?? []).compactMap(track)
    }

    // MARK: Charts (browse)

    /// A chart opens as a playlist whose ID is the chart's, marked
    /// so `tracks(of:)` asks for the chart.
    static let chartPrefix = "toplist:"

    static func chartID(_ collection: MusicCollection) -> Int? {
        collection.collectionID.hasPrefix(chartPrefix)
            ? Int(collection.collectionID.dropFirst(chartPrefix.count)) : nil
    }

    func chartTracks(_ topID: Int) async throws -> [PlaylistTrack] {
        let json = try await call(
            module: "musicToplist.ToplistInfoServer", method: "GetDetail",
            param: ["topId": topID, "offset": 0, "num": MusicCollections.trackLimit, "period": ""])
        return Self.parseChart(json)
    }

    /// Parse a chart detail response. Pure, tested.
    static func parseChart(_ root: [String: Any]) -> [PlaylistTrack] {
        (root.jsonDict("req")?.jsonDict("data")?.jsonArray("songInfoList") ?? []).compactMap(track)
    }
}

extension QQMusicCatalog: MusicBrowseSource {
    /// QQ's chart groups (巅峰榜 first, then by genre, region and
    /// network), the playlist square's popular lists and the
    /// mainland's new albums. One failing call only drops its shelf.
    public func browseSections() async throws -> [MusicBrowseSection] {
        async let charts = try? call(module: "musicToplist.ToplistInfoServer", method: "GetAll", param: [:])
        async let lists = try? call(module: "playlist.PlayListPlazaServer", method: "get_playlist_by_tag",
                                    param: ["id": 10_000_000, "sin": 0, "size": MusicBrowse.shelfSize, "order": 5, "cur_page": 1])
        async let albums = try? call(module: "newalbum.NewAlbumServer", method: "get_new_album_info",
                                     param: ["area": 1, "sin": 0, "num": MusicBrowse.shelfSize])
        let answers = await (charts, lists, albums)
        guard answers.0 != nil || answers.1 != nil || answers.2 != nil else {
            throw SourceError.invalidResponse("QQ browse: no answer")
        }
        return Self.parseBrowse(charts: answers.0, playlists: answers.1, albums: answers.2)
    }

    /// Parse the three browse answers into shelves. Pure, tested.
    static func parseBrowse(charts: [String: Any]?, playlists: [String: Any]?, albums: [String: Any]?) -> [MusicBrowseSection] {
        var top: [MusicCollection] = []
        var more: [MusicCollection] = []
        let groups = charts?.jsonDict("req")?.jsonDict("data")?.jsonArray("group") ?? []
        for group in groups {
            let lists = (group.jsonArray("toplist") ?? []).compactMap { chart -> MusicCollection? in
                guard let id = chart.jsonInt("topId"),
                      let title = chart.jsonString("title"), !title.isEmpty else { return nil }
                let cover = ["mbFrontPicUrl", "frontPicUrl", "headPicUrl"]
                    .lazy.compactMap { chart.jsonString($0) }.first { !$0.isEmpty }
                return MusicCollection(
                    kind: .playlist, platform: .qq, collectionID: chartPrefix + String(id), title: title,
                    artworkURLString: cover, trackCount: chart.jsonInt("totalNum"))
            }
            if group.jsonInt("groupId") == 0 { top += lists } else { more += lists }
        }
        let lists = (playlists?.jsonDict("req")?.jsonDict("data")?.jsonArray("v_playlist") ?? []).compactMap { list -> MusicCollection? in
            guard let id = list.jsonString("tid"), !id.isEmpty, id != "0",
                  let title = list.jsonString("title"), !title.isEmpty else { return nil }
            let cover = ["cover_url_medium", "cover_url_big", "cover_url_small"]
                .lazy.compactMap { list.jsonString($0) }.first { !$0.isEmpty }
            let creator = list.jsonDict("creator_info")?.jsonString("nick")
            return MusicCollection(
                kind: .playlist, platform: .qq, collectionID: id, title: plainText(title),
                subtitle: creator.map(plainText),
                artworkURLString: cover,
                trackCount: (list["song_ids"] as? [Any])?.count)
        }
        let newAlbums = (albums?.jsonDict("req")?.jsonDict("data")?.jsonArray("albums") ?? []).compactMap { album -> MusicCollection? in
            guard let mid = album.jsonString("mid"), !mid.isEmpty,
                  let name = album.jsonString("name"), !name.isEmpty else { return nil }
            let singers = (album.jsonArray("singers") ?? []).compactMap { $0.jsonString("name") }
            return MusicCollection(
                kind: .album, platform: .qq, collectionID: mid, title: plainText(name),
                subtitle: singers.joined(separator: " / "),
                artworkURLString: "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(mid).jpg",
                year: album.jsonString("release_time").map { String($0.prefix(4)) })
        }
        return [(MusicBrowse.charts, top), (MusicBrowse.playlists, lists),
                (MusicBrowse.albums, newAlbums), (MusicBrowse.moreCharts, more)]
            .filter { !$0.1.isEmpty }
            .map { MusicBrowseSection(id: $0.0, title: Self.shelfTitle($0.0), collections: Array($0.1.prefix(MusicBrowse.shelfSize * 2))) }
    }

    /// Shelf titles. The core has no localization; the plugin UI
    /// localizes through `browse.shelf.<id>` keys instead — this
    /// English fallback is only for tests and logs.
    static func shelfTitle(_ id: String) -> String {
        switch id {
        case MusicBrowse.charts: return "Top Charts"
        case MusicBrowse.playlists: return "Recommended Playlists"
        case MusicBrowse.albums: return "New Albums"
        default: return "More Charts"
        }
    }
}
