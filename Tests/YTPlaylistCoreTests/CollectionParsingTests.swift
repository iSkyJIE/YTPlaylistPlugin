import Foundation
import XCTest
@testable import AlohaCore

// Collection parsing (pure functions, no network): QQ album /
// playlist search and tracks, NetEase album / playlist search and
// tracks, collection ranking, and the album lookup.

final class CollectionParsingTests: XCTestCase {

    private func root(_ text: String) throws -> [String: Any] {
        // swiftlint:disable:next force_unwrapping
        let data = text.data(using: .utf8)!
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: QQ collections

    func testQQAlbumCollectionsParse() throws {
        let collections = QQMusicCatalog.parseCollections(try root("""
        {"req": {"code": 0, "data": {"body": {"item_album": [
          {"albummid": "ALB1", "name": "叶惠美", "singer_list": [{"name": "周杰伦"}],
           "song_num": 11, "publish_date": "2003-07-31"},
          {"albumMID": "ALB2", "albumName": "范特西", "singer": "周杰伦",
           "song_num": 10, "publish_date": "2001-09-14"}
        ]}}}}
        """), kind: .album)
        XCTAssertEqual(collections.count, 2)
        let first = collections[0]
        XCTAssertEqual(first.collectionID, "ALB1")
        XCTAssertEqual(first.title, "叶惠美")
        XCTAssertEqual(first.subtitle, "周杰伦")
        XCTAssertEqual(first.trackCount, 11)
        XCTAssertEqual(first.year, "2003")
        XCTAssertEqual(first.platform, .qq)
        XCTAssertEqual(first.kind, .album)
        XCTAssertEqual(first.id, "qq:album:ALB1")
        XCTAssertEqual(collections[1].year, "2001")
    }

    func testQQPlaylistCollectionsParse() throws {
        let collections = QQMusicCatalog.parseCollections(try root("""
        {"req": {"code": 0, "data": {"body": {"item_songlist": [
          {"dissid": "12345", "dissname": "周杰伦精选", "nickname": "小编",
           "logo": "https://example.com/logo.jpg", "songnum": 50},
          {"dissid": "", "dissname": "Bad", "nickname": "x"}
        ]}}}}
        """), kind: .playlist)
        XCTAssertEqual(collections.count, 1)
        XCTAssertEqual(collections[0].collectionID, "12345")
        XCTAssertEqual(collections[0].title, "周杰伦精选")
        XCTAssertEqual(collections[0].subtitle, "小编")
        XCTAssertEqual(collections[0].trackCount, 50)
    }

    func testQQAlbumTracksParse() throws {
        let (tracks, total) = QQMusicCatalog.parseAlbum(try root("""
        {"req": {"code": 0, "data": {"totalNum": 2, "songList": [
          {"songInfo": {"mid": "001", "title": "Track One", "singer": [{"name": "A"}],
                        "album": {"mid": "ALB1", "name": "Album"}, "interval": 200}},
          {"mid": "002", "songname": "Track Two", "singer": [{"name": "B"}], "interval": 180}
        ]}}}
        """))
        XCTAssertEqual(total, 2)
        XCTAssertEqual(tracks.count, 2)
        XCTAssertEqual(tracks[0].videoId, "001")
        XCTAssertEqual(tracks[0].album, "Album")
        XCTAssertEqual(tracks[0].albumIDs, [.qq: "ALB1"])
        // The bare entry (no songInfo wrapper) parses too.
        XCTAssertEqual(tracks[1].videoId, "002")
        XCTAssertEqual(tracks[1].title, "Track Two")
    }

    func testQQPlaylistTracksParse() throws {
        let tracks = QQMusicCatalog.parsePlaylist(try root("""
        {"req": {"code": 0, "data": {"songlist": [
          {"songmid": "001", "songname": "One", "singer": [{"name": "A"}],
           "albummid": "ALB1", "albumname": "Album", "interval": 200}
        ]}}}
        """))
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].videoId, "001")
        XCTAssertEqual(tracks[0].albumIDs, [.qq: "ALB1"])
    }

    func testQQChartID() {
        let chart = MusicCollection(kind: .playlist, platform: .qq, collectionID: "toplist:4", title: "巅峰榜")
        XCTAssertEqual(QQMusicCatalog.chartID(chart), 4)
        let plain = MusicCollection(kind: .playlist, platform: .qq, collectionID: "123", title: "List")
        XCTAssertNil(QQMusicCatalog.chartID(plain))
    }

    func testQQChartTracksParse() throws {
        let tracks = QQMusicCatalog.parseChart(try root("""
        {"req": {"code": 0, "data": {"songInfoList": [
          {"mid": "001", "title": "Hit", "singer": [{"name": "A"}], "interval": 210}
        ]}}}
        """))
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].title, "Hit")
    }

    // MARK: NetEase collections

    func testNeteaseAlbumCollectionsParse() throws {
        let collections = NeteaseMusicCatalog.parseCollections(try root("""
        {"code": 200, "result": {"albums": [
          {"id": 18909, "name": "Partners 拍档", "artist": {"name": "周杰伦"},
           "picUrl": "https://example.com/c.jpg", "size": 13, "publishTime": 1019750400000},
          {"id": "2489195", "name": "天台 电影原声带", "artist": {"name": "周杰伦"}, "size": 35}
        ]}}
        """), kind: .album)
        XCTAssertEqual(collections.count, 2)
        let first = collections[0]
        XCTAssertEqual(first.collectionID, "18909")
        XCTAssertEqual(first.title, "Partners 拍档")
        XCTAssertEqual(first.subtitle, "周杰伦")
        XCTAssertEqual(first.trackCount, 13)
        XCTAssertEqual(first.year, "2002")
        XCTAssertEqual(first.artworkURLString, "https://example.com/c.jpg?param=300y300")
        XCTAssertNil(collections[1].artworkURLString)
    }

    func testNeteasePlaylistCollectionsParse() throws {
        let collections = NeteaseMusicCatalog.parseCollections(try root("""
        {"code": 200, "result": {"playlists": [
          {"id": 6792103822, "name": "周杰伦精选", "creator": {"nickname": "Buradarrr"},
           "coverImgUrl": "https://example.com/c.jpg?param=100y100", "trackCount": 143}
        ]}}
        """), kind: .playlist)
        XCTAssertEqual(collections.count, 1)
        XCTAssertEqual(collections[0].collectionID, "6792103822")
        XCTAssertEqual(collections[0].subtitle, "Buradarrr")
        XCTAssertEqual(collections[0].trackCount, 143)
        XCTAssertEqual(collections[0].artworkURLString, "https://example.com/c.jpg?param=300y300")
    }

    func testNeteaseArtistsParse() throws {
        let artists = NeteaseMusicCatalog.parseArtists(try root("""
        {"code": 200, "result": {"artists": [
          {"id": 6452, "name": "周杰伦", "picUrl": "https://example.com/a.jpg",
           "albumSize": 46, "musicSize": 591}
        ]}}
        """))
        XCTAssertEqual(artists.count, 1)
        XCTAssertEqual(artists[0].artistID, "6452")
        XCTAssertEqual(artists[0].platform, .netease)
        XCTAssertEqual(artists[0].albumCount, 46)
        XCTAssertEqual(artists[0].songCount, 591)
    }

    // MARK: Rank + album lookup

    func testCollectionRank() {
        let exact = MusicCollection(kind: .album, platform: .netease, collectionID: "1", title: "晴天")
        let contains = MusicCollection(kind: .album, platform: .netease, collectionID: "2", title: "晴天精选")
        let artist = MusicCollection(kind: .album, platform: .netease, collectionID: "3", title: "其他", subtitle: "周杰伦")
        let ranked = MusicCollections.rank([contains, artist, exact], query: "晴天")
        XCTAssertEqual(ranked.map(\.collectionID), ["1", "2", "3"])
        let artistFirst = MusicCollections.rank([exact, artist], query: "周杰伦")
        XCTAssertEqual(artistFirst.map(\.collectionID), ["3", "1"])
    }

    func testCollectionRankTitleAndOwnerBeatsExactTitle() {
        // (1.0.99, G13) Yingxia `MusicCollections.rank` (`MusicCollections.swift:62-84`): a title
        // AND owner match (110) beats an exact title alone (100).
        let exact = MusicCollection(kind: .album, platform: .netease, collectionID: "1", title: "晴天")
        let both = MusicCollection(kind: .album, platform: .netease, collectionID: "2", title: "晴天", subtitle: "周杰伦")
        let ranked = MusicCollections.rank([exact, both], query: "晴天 周杰伦")
        XCTAssertEqual(ranked.map(\.collectionID), ["2", "1"])
    }

    func testCollectionRankPinyinWholeArtist() {
        // (1.0.99, G13) An artist who is the whole query, typed in pinyin (70): "zhoujielun" is 周杰伦.
        let other = MusicCollection(kind: .album, platform: .netease, collectionID: "1", title: "其他")
        let artist = MusicCollection(kind: .album, platform: .netease, collectionID: "2", title: "其他", subtitle: "周杰伦")
        let ranked = MusicCollections.rank([other, artist], query: "zhoujielun")
        XCTAssertEqual(ranked.map(\.collectionID), ["2", "1"])
    }

    func testAlbumLookupKnown() {
        let track = PlaylistTrack(
            videoId: "001", title: "Song", artist: "周杰伦",
            source: .qq, catalogIDs: [.qq: "001"],
            album: "叶惠美", albumIDs: [.qq: "ALB1"])
        let known = MusicAlbumLookup.known(track)
        XCTAssertEqual(known?.collectionID, "ALB1")
        XCTAssertEqual(known?.title, "叶惠美")
        XCTAssertEqual(known?.platform, .qq)
        // A YouTube track has nothing to look up.
        let yt = PlaylistTrack(videoId: "abc", title: "Song", album: "叶惠美", albumIDs: [.qq: "ALB1"])
        XCTAssertFalse(MusicAlbumLookup.canLook(yt))
        XCTAssertNil(MusicAlbumLookup.known(yt))
    }

    func testAlbumLookupKnownOwnLibrary() {
        // (1.0.99, G14) Yingxia `MusicAlbumLookup.known` (`MusicCollections.swift:93-100`): a song
        // of the listener's own folder opens its album there, never a catalog's. An own song
        // carries no `source` at all — it is identified by its local catalog ID — so the branch
        // must fire without one.
        let track = PlaylistTrack(
            videoId: "folder/song.mp3", title: "Song", artist: "Artist",
            catalogIDs: [.local: "folder/song.mp3"],
            album: "My Album", albumIDs: [.local: "ALB-LOCAL"])
        let known = MusicAlbumLookup.known(track)
        XCTAssertEqual(known?.collectionID, "ALB-LOCAL")
        XCTAssertEqual(known?.title, "My Album")
        XCTAssertEqual(known?.platform, .local)
    }

    func testAlbumLookupBestMatchesArtist() {
        let track = PlaylistTrack(
            videoId: "001", title: "Song", artist: "周杰伦",
            source: .migu, catalogIDs: [.migu: "a_b"], album: "叶惠美")
        let wrongArtist = MusicCollection(kind: .album, platform: .qq, collectionID: "ALB9", title: "叶惠美", subtitle: "别人")
        let rightArtist = MusicCollection(kind: .album, platform: .qq, collectionID: "ALB1", title: "叶惠美", subtitle: "周杰伦")
        XCTAssertEqual(MusicAlbumLookup.best([wrongArtist, rightArtist], for: track)?.collectionID, "ALB1")
        XCTAssertNil(MusicAlbumLookup.best([wrongArtist], for: track))
    }
}
