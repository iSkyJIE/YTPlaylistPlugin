import XCTest
@testable import AlohaCore

// Own-music groundwork (Wave 1): .server/.local platforms,
// MusicOwnLibraries provider IDs + codec + artwork URLs,
// Database round-trip, LocalFolders path safety, Kuwo/Migu
// playlist parsing. Pure functions and a temp file; no network,
// no Keychain on Linux.

final class OwnLibrariesTests: XCTestCase {

    // MARK: Platforms

    func testOwnPlatformDisplayNames() {
        XCTAssertEqual(MusicPlatform.server.displayName, "Music Server")
        XCTAssertEqual(MusicPlatform.local.displayName, "Local Music")
        XCTAssertTrue(MusicPlatform.server.isOwn)
        XCTAssertTrue(MusicPlatform.local.isOwn)
        XCTAssertFalse(MusicPlatform.qq.isOwn)
        XCTAssertFalse(MusicPlatform.ext.isOwn)
    }

    func testTrackIsOwn() {
        let server = PlaylistTrack(videoId: "s/1", title: "T", catalogIDs: [.server: "s/1"])
        XCTAssertTrue(server.isOwn)
        let local = PlaylistTrack(videoId: "l", title: "T", catalogIDs: [.local: "l"])
        XCTAssertTrue(local.isOwn)
        let catalog = PlaylistTrack(videoId: "q", title: "T", catalogIDs: [.qq: "q"])
        XCTAssertFalse(catalog.isOwn)
    }

    func testMusicServerRef() {
        XCTAssertEqual(MusicServerRef.encode(server: "abc", id: "song/1"), "abc/song/1")
        let decoded = MusicServerRef.decode("abc/song/1")
        XCTAssertEqual(decoded?.server, "abc")
        XCTAssertEqual(decoded?.id, "song/1")
        XCTAssertNil(MusicServerRef.decode("noslash"))
        XCTAssertNil(MusicServerRef.decode("/onlyid"))
        XCTAssertNil(MusicServerRef.decode("server/"))
    }

    func testMusicProviderID() {
        XCTAssertEqual(MusicProviderID.server("abc").rawValue, "server:abc")
        XCTAssertEqual(MusicProviderID.local.rawValue, "local")
        XCTAssertEqual(MusicProviderID.server("abc").serverID, "abc")
        XCTAssertNil(MusicProviderID.local.serverID)
    }

    func testOwnPlaybackCodec() {
        XCTAssertEqual(MusicOwnPlayback.codec(suffix: "flac"), .flac)
        XCTAssertEqual(MusicOwnPlayback.codec(suffix: "ALAC"), .alac)
        XCTAssertEqual(MusicOwnPlayback.codec(suffix: "aiff"), .wav)
        XCTAssertEqual(MusicOwnPlayback.codec(suffix: "m4a"), .aac)
        XCTAssertEqual(MusicOwnPlayback.codec(suffix: "mp3"), .mp3)
        XCTAssertEqual(MusicOwnPlayback.codec(suffix: "ogg"), .vorbis)
        XCTAssertEqual(MusicOwnPlayback.codec(suffix: "opus"), .opus)
        XCTAssertEqual(MusicOwnPlayback.codec(suffix: "xyz"), .unknown)
    }

    func testOwnArtworkURLs() {
        XCTAssertTrue(MusicOwnArtwork.handles(URL(string: "yingxia-music://server/s/c")!))
        XCTAssertFalse(MusicOwnArtwork.handles(URL(string: "https://example.com/c.jpg")!))
        XCTAssertEqual(MusicOwnArtwork.server("s1", cover: "cov")?.absoluteString,
                       "yingxia-music://server/s1/cov")
        XCTAssertEqual(MusicOwnArtwork.local("t1")?.absoluteString,
                       "yingxia-music://local?id=t1")
    }

    // MARK: Matching additions

    func testBaseTitle() {
        XCTAssertEqual(MusicMatching.baseTitle("晴天 (Live)"), "晴天")
        XCTAssertEqual(MusicMatching.baseTitle("晴天 - Live"), "晴天")
        XCTAssertEqual(MusicMatching.baseTitle("晴天"), "晴天")
        // No version parts at all: the folded title itself.
        XCTAssertEqual(MusicMatching.baseTitle("(Live)"), "live")
        // An unspaced dash is part of the title for baseTitle
        // (Yingxia keeps it); the fold drops the dash itself.
        XCTAssertEqual(MusicMatching.baseTitle("冷冬旧梦—粤语男声"), "冷冬旧梦粤语男声")
    }

    func testDurationTolerance() {
        XCTAssertEqual(MusicMatching.durationTolerance(100), 3)
        XCTAssertEqual(MusicMatching.durationTolerance(300), 6)
        XCTAssertEqual(MusicMatching.durationTolerance(0), 3)
    }

    // MARK: Database

    func testDatabaseRoundTripAndRollback() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aloha-test-\(UUID().uuidString).sqlite")
        defer { Database.remove(url) }
        let db = try Database(url: url, disposable: false, migrations: MusicOwnLibraries.migrations)
        // Migration v1 ran: the own-libraries tables exist.
        let tables = try db.read { try $0.query("SELECT name FROM sqlite_master WHERE type='table'") { $0.string(0) ?? "" } }
        XCTAssertTrue(tables.contains("servers"))
        XCTAssertTrue(tables.contains("server_stars"))
        XCTAssertTrue(tables.contains("folders"))
        XCTAssertTrue(tables.contains("local_tracks"))
        XCTAssertEqual(try db.read { try $0.scalar("PRAGMA user_version") }, 1)

        try db.write { conn in
            try conn.execute("INSERT INTO servers(id, ord, server) VALUES (?, ?, ?)",
                             [.text("s1"), .init(0), .blob(Data("{\"id\":\"s1\"}".utf8))])
        }
        let read = try db.read { try $0.query("SELECT server FROM servers") { $0.data(0) } }
        XCTAssertEqual(read.count, 1)
        XCTAssertEqual(read[0].flatMap { String(data: $0, encoding: .utf8) }, "{\"id\":\"s1\"}")

        // A throwing write rolls back.
        struct Boom: Error {}
        XCTAssertThrowsError(try db.write { conn in
            try conn.execute("INSERT INTO servers(id, ord, server) VALUES (?, ?, ?)",
                             [.text("s2"), .init(1), .blob(Data())])
            throw Boom()
        })
        let count = try db.read { try $0.scalar("SELECT COUNT(*) FROM servers") }
        XCTAssertEqual(count, 1)
    }

    // MARK: Local folders

    func testLocalFoldersCleanAndPlace() {
        XCTAssertEqual(LocalFolders.clean("/a/./b/../c"), "/a/b/c")
        XCTAssertEqual(LocalFolders.clean(""), "/")
        let root = URL(fileURLWithPath: "/music")
        XCTAssertEqual(LocalFolders.place("../../etc/passwd", in: root).path, "/music/etc/passwd")
        XCTAssertEqual(LocalFolders.place("/albums/song.mp3", in: root).path, "/music/albums/song.mp3")
    }

    func testLocalFoldersListSkipsHidden() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aloha-list-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("x".utf8).write(to: root.appendingPathComponent("song.mp3"))
        try Data("x".utf8).write(to: root.appendingPathComponent(".hidden"))
        try Data("x".utf8).write(to: root.appendingPathComponent(".song.flac.icloud"))
        let entries = try LocalFolders.list(root, path: "/")
        XCTAssertEqual(entries.map(\.name).sorted(), ["song.flac", "song.mp3"])
        XCTAssertFalse(entries.contains { $0.isFolder })
    }

    // MARK: Kuwo / Migu playlist parsing

    func testKuwoPlaylistSongsAndCover() {
        let root: [String: Any] = ["musiclist": [
            ["id": "123", "name": "晴天", "artist": "周杰伦 & 费玉清", "album": "叶惠美",
             "duration": 269.0, "albumpic": "https://img.kuwo.cn/star/albumcover/120/abc.jpg"],
            ["id": "", "name": "No ID"],
            ["id": "124", "name": "  ", "artist": "X"],
        ]]
        let songs = KuwoMusicCatalog.playlistSongs(root)
        XCTAssertEqual(songs.count, 1)
        XCTAssertEqual(songs[0].videoId, "123")
        XCTAssertEqual(songs[0].artist, "周杰伦")
        XCTAssertEqual(songs[0].durationSeconds, 269)
        XCTAssertEqual(songs[0].catalogIDs?[.kuwo], "123")
        XCTAssertEqual(songs[0].coverURLString, "https://img.kuwo.cn/star/albumcover/500/abc.jpg")
        XCTAssertEqual(KuwoMusicCatalog.kuwoCover("http://img.kuwo.cn/star/albumcover/150/a_150.jpg"),
                       "https://img.kuwo.cn/star/albumcover/500/a_700.jpg")
    }

    func testMiguPlaylistSongsAndSeconds() {
        XCTAssertEqual(MiguMusicCatalog.seconds("3:52"), 232)
        XCTAssertEqual(MiguMusicCatalog.seconds("1:02:03"), 3723)
        XCTAssertNil(MiguMusicCatalog.seconds("nope"))
        XCTAssertNil(MiguMusicCatalog.seconds(nil))
        let root: [String: Any] = ["list": [
            ["contentId": "c1", "copyrightId": "r1", "songName": "晴天",
             "artists": [["name": "周杰伦"]], "album": "叶惠美", "length": "4:29",
             "albumImgs": [["img": "https://small.jpg"], ["img": "https://big.jpg"]]],
            ["contentId": "c2", "copyrightId": "r2", "songName": "夜曲",
             "singer": "周杰伦&方文山", "length": "3:30"],
        ]]
        let songs = MiguMusicCatalog.playlistSongs(root)
        XCTAssertEqual(songs.count, 2)
        XCTAssertEqual(songs[0].videoId, "c1_r1")
        XCTAssertEqual(songs[0].durationSeconds, 269)
        XCTAssertEqual(songs[0].coverURLString, "https://big.jpg")
        XCTAssertEqual(songs[1].artist, "周杰伦")
    }

#if !canImport(Security)
    // MARK: Keychain (Linux: no Security framework)

    func testServerKeychainUnavailableOnLinux() {
        let keychain = MusicServerKeychain()
        XCTAssertTrue(keychain.passwords().isEmpty)
        XCTAssertNil(keychain.password(for: "s1"))
        XCTAssertThrowsError(try keychain.setPassword("pw", for: "s1"))
    }
#endif
}
