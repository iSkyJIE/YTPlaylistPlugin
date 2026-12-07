import Foundation
import XCTest
@testable import YTPlaylistCore

// Browse shelf parsing (pure functions, no network): QQ and
// NetEase browse answers, and the cross-catalog shelf merge.

final class MusicBrowseParsingTests: XCTestCase {

    private func root(_ text: String) throws -> [String: Any] {
        // swiftlint:disable:next force_unwrapping
        let data = text.data(using: .utf8)!
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testQQBrowseParse() throws {
        let sections = QQMusicCatalog.parseBrowse(
            charts: try root("""
            {"req": {"code": 0, "data": {"group": [
              {"groupId": 0, "toplist": [
                {"topId": 4, "title": "巅峰榜·流行指数", "frontPicUrl": "https://example.com/c.jpg", "totalNum": 100}
              ]},
              {"groupId": 1, "toplist": [
                {"topId": 5, "title": "巅峰榜·内地", "totalNum": 100}
              ]}
            ]}}}
            """),
            playlists: try root("""
            {"req": {"code": 0, "data": {"v_playlist": [
              {"tid": "777", "title": "热门歌单", "creator_info": {"nick": "小编"},
               "cover_url_medium": "https://example.com/p.jpg", "song_ids": [1, 2, 3]}
            ]}}}
            """),
            albums: try root("""
            {"req": {"code": 0, "data": {"albums": [
              {"mid": "ALB1", "name": "新专辑", "singers": [{"name": "歌手"}],
               "release_time": "2026-12-01"}
            ]}}}
            """))
        XCTAssertEqual(sections.map(\.id), ["charts", "playlists", "albums", "moreCharts"])
        XCTAssertEqual(sections[0].collections.count, 1)
        XCTAssertEqual(sections[0].collections[0].collectionID, "toplist:4")
        XCTAssertEqual(sections[0].collections[0].title, "巅峰榜·流行指数")
        XCTAssertEqual(sections[1].collections[0].collectionID, "777")
        XCTAssertEqual(sections[1].collections[0].subtitle, "小编")
        XCTAssertEqual(sections[1].collections[0].trackCount, 3)
        XCTAssertEqual(sections[2].collections[0].year, "2026")
        XCTAssertEqual(sections[3].collections[0].collectionID, "toplist:5")
    }

    func testQQBrowseEmptyAnswers() {
        XCTAssertEqual(QQMusicCatalog.parseBrowse(charts: nil, playlists: nil, albums: nil), [])
    }

    func testNeteaseBrowseParse() throws {
        let sections = NeteaseMusicCatalog.parseBrowse(
            charts: try root("""
            {"code": 200, "list": [
              {"id": 19723756, "name": "飙升榜", "coverImgUrl": "https://example.com/c.jpg",
               "ToplistType": "S", "trackCount": 100},
              {"id": 3779629, "name": "新歌榜", "coverImgUrl": "https://example.com/c2.jpg",
               "trackCount": 100}
            ]}
            """),
            playlists: try root("""
            {"code": 200, "result": [
              {"id": 123, "name": "推荐歌单", "creator": {"nickname": "官方"},
               "coverImgUrl": "https://example.com/p.jpg", "trackCount": 30}
            ]}
            """),
            albums: try root("""
            {"code": 200, "albums": [
              {"id": 18909, "name": "Partners 拍档", "artist": {"name": "周杰伦"},
               "picUrl": "https://example.com/a.jpg", "size": 13, "publishTime": 1019750400000}
            ]}
            """))
        XCTAssertEqual(sections.map(\.id), ["charts", "playlists", "albums", "moreCharts"])
        XCTAssertEqual(sections[0].collections[0].collectionID, "19723756")
        XCTAssertEqual(sections[0].collections[0].title, "飙升榜")
        XCTAssertEqual(sections[3].collections[0].collectionID, "3779629")
        XCTAssertEqual(sections[1].collections[0].subtitle, "官方")
        XCTAssertEqual(sections[2].collections[0].year, "2002")
    }

    func testMergeInterleavesCatalogs() {
        let qqCharts = MusicBrowseSection(id: "charts", title: "Top Charts", collections: [
            MusicCollection(kind: .playlist, platform: .qq, collectionID: "toplist:4", title: "QQ Chart A"),
            MusicCollection(kind: .playlist, platform: .qq, collectionID: "toplist:5", title: "QQ Chart B"),
        ])
        let neCharts = MusicBrowseSection(id: "charts", title: "Top Charts", collections: [
            MusicCollection(kind: .playlist, platform: .netease, collectionID: "19723756", title: "NE Chart"),
            // Same chart under both platforms dedupes by collection id.
            MusicCollection(kind: .playlist, platform: .qq, collectionID: "toplist:4", title: "QQ Chart A"),
        ])
        let merged = MusicBrowse.merge([[qqCharts], [neCharts]])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].collections.map(\.collectionID), ["toplist:4", "19723756", "toplist:5"])
    }
}
