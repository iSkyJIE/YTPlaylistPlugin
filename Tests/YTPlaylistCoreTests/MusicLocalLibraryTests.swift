import XCTest
@testable import AlohaCore

// Local music library (Wave 2B): Yingxia `MusicLocalLibrary`
// (`Sources/TVCore/MusicLocalLibrary.swift`, 65b207d) ported
// against Aloha's `PlaylistTrack` / `Lyrics` / `SourceError`.
//
// Linux limits, reflected in the tests rather than worked
// around: AVFoundation metadata reading does not exist here, so
// tag/artwork/duration reads fall back to the filename guess;
// `LocalFolders.bookmarkData` throws `.unsupported`, so a folder
// can never be added or opened from a bookmark on Linux —
// `scan` of such a folder finishes with no songs, and `file` /
// `selection` / `lyrics` / `artworkData` fail cleanly. The
// indexing pieces that need no bookmark (`list`, tag-guess
// `read`, entry insert, the read SQL) are tested directly
// against temp dirs and a temp database. Nothing here touches
// a host path.

final class MusicLocalLibraryTests: XCTestCase {

    // MARK: Helpers

    private func tempDir(_ prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aloha-local-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func tempDB() throws -> (Database, URL) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aloha-local-db-\(UUID().uuidString).sqlite")
        let db = try XCTUnwrap(MusicOwnLibraries.open(url))
        return (db, url)
    }

    private func insertFolder(_ db: Database, id: String, name: String, path: String, ord: Int = 0) throws {
        let folder = MusicLocalFolder(id: id, name: name, path: path, bookmark: nil)
        let data = try JSONEncoder().encode(folder)
        try db.write { conn in
            try conn.execute("INSERT INTO folders(id, ord, folder) VALUES (?, ?, ?)",
                             [.text(id), .init(ord), .blob(data)])
        }
    }

    private func insertEntry(_ db: Database, folder: String, path: String, title: String, artist: String,
                             album: String, albumArtist: String, track: Int? = nil, disc: Int? = nil,
                             year: Int? = nil, duration: Double? = nil, artwork: Bool = false) throws {
        let entry = MusicLocalEntry(path: path, size: 100, modified: 1_700_000_000, title: title, artist: artist,
                                    album: album, albumArtist: albumArtist, track: track, disc: disc, year: year,
                                    duration: duration, codec: "mp3", artwork: artwork, lyrics: false)
        try db.write { conn in try entry.insert(conn, folder: folder) }
    }

    // MARK: Filename guess (Yingxia `MusicLocalLibrary.swift:632-651`)

    func testNamesGuessNumbered() {
        let guess = MusicLocalNames.guess(fileName: "03. Title.mp3", folder: "My Album")
        XCTAssertEqual(guess, MusicLocalNames.Guess(title: "Title", artist: nil, album: "My Album", track: 3))
    }

    func testNamesGuessArtistDashTitle() {
        let guess = MusicLocalNames.guess(fileName: "Artist - Title.flac", folder: "")
        XCTAssertEqual(guess.title, "Title")
        XCTAssertEqual(guess.artist, "Artist")
        XCTAssertNil(guess.album)
        XCTAssertNil(guess.track)
    }

    func testNamesGuessNumberedArtistDashTitleAndCDPrefix() {
        let guess = MusicLocalNames.guess(fileName: "CD 2 - 07. Singer - Song.m4a", folder: "Album")
        XCTAssertEqual(guess.title, "Song")
        XCTAssertEqual(guess.artist, "Singer")
        XCTAssertEqual(guess.album, "Album")
        XCTAssertEqual(guess.track, 7)
    }

    func testNamesGuessBareTitleKeepsName() {
        let guess = MusicLocalNames.guess(fileName: "Just A Song.mp3", folder: ".")
        XCTAssertEqual(guess.title, "Just A Song")
        XCTAssertNil(guess.artist)
        XCTAssertNil(guess.album)
        XCTAssertNil(guess.track)
    }

    // MARK: Tag field map + numbers (Yingxia `:538-572`)

    func testTagsFieldMapCommonKeys() {
        XCTAssertEqual(MusicLocalTags.field(commonKey: "title", identifier: nil), .title)
        XCTAssertEqual(MusicLocalTags.field(commonKey: "artist", identifier: nil), .artist)
        XCTAssertEqual(MusicLocalTags.field(commonKey: "albumName", identifier: nil), .album)
        XCTAssertEqual(MusicLocalTags.field(commonKey: "artwork", identifier: nil), .artwork)
    }

    func testTagsFieldMapIdentifiers() {
        XCTAssertEqual(MusicLocalTags.field(commonKey: nil, identifier: "id3/TIT2"), .title)
        XCTAssertEqual(MusicLocalTags.field(commonKey: nil, identifier: "id3/TPE1"), .artist)
        XCTAssertEqual(MusicLocalTags.field(commonKey: nil, identifier: "id3/TALB"), .album)
        XCTAssertEqual(MusicLocalTags.field(commonKey: nil, identifier: "id3/TPE2"), .albumArtist)
        XCTAssertEqual(MusicLocalTags.field(commonKey: nil, identifier: "id3/TRCK"), .track)
        XCTAssertEqual(MusicLocalTags.field(commonKey: nil, identifier: "id3/TPOS"), .disc)
        XCTAssertEqual(MusicLocalTags.field(commonKey: nil, identifier: "id3/TYER"), .year)
        XCTAssertEqual(MusicLocalTags.field(commonKey: nil, identifier: "id3/USLT"), .lyrics)
        XCTAssertEqual(MusicLocalTags.field(commonKey: nil, identifier: "id3/APIC"), .artwork)
        // iTunes keys spell © as "%A9" (Latin-1 byte, not UTF-8 percent-encoding).
        XCTAssertEqual(MusicLocalTags.field(commonKey: nil, identifier: "org.nonexistent/%A9nam"), .title)
        XCTAssertEqual(MusicLocalTags.field(commonKey: nil, identifier: "org.nonexistent/%A9art"), .artist)
        XCTAssertEqual(MusicLocalTags.field(commonKey: nil, identifier: "org.nonexistent/covr"), .artwork)
        XCTAssertEqual(MusicLocalTags.field(commonKey: nil, identifier: "org.nonexistent/metadata_block_picture"), .artwork)
        XCTAssertNil(MusicLocalTags.field(commonKey: nil, identifier: "id3/TCON"))
        XCTAssertNil(MusicLocalTags.field(commonKey: nil, identifier: nil))
    }

    func testTagsNumber() {
        XCTAssertEqual(MusicLocalTags.number("3/12"), 3)
        XCTAssertEqual(MusicLocalTags.number("2021-05-01"), 2021)
        XCTAssertEqual(MusicLocalTags.number("03"), 3)
        XCTAssertNil(MusicLocalTags.number("0"))
        XCTAssertNil(MusicLocalTags.number(""))
        XCTAssertNil(MusicLocalTags.number(nil))
        XCTAssertNil(MusicLocalTags.number("abc"))
    }

    // MARK: Tag read falls back to the filename guess (no AVFoundation on Linux)

    func testTagsReadUsesGuessWhenNoTags() async throws {
        let root = try tempDir("tags")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = MusicLocalFile(path: "Album/02. Artist - Title.mp3", size: 10, modified: 0, downloaded: true)
        let entry = await MusicLocalTags.read(file, root: root, covers: ["Album": "cover.jpg"])
        XCTAssertEqual(entry.title, "Title")
        XCTAssertEqual(entry.artist, "Artist")
        XCTAssertEqual(entry.album, "Album")
        XCTAssertEqual(entry.albumArtist, "Artist")
        XCTAssertEqual(entry.track, 2)
        XCTAssertEqual(entry.codec, "mp3")
        XCTAssertTrue(entry.artwork) // folder cover image
        XCTAssertFalse(entry.lyrics)
        XCTAssertNil(entry.duration) // no AVFoundation on Linux; iOS reads it from the file
    }

    func testTagsReadCloudOnlySkipsTags() async throws {
        let root = try tempDir("cloud")
        defer { try? FileManager.default.removeItem(at: root) }
        // iCloud-only file: listed by name only, tags not read.
        let file = MusicLocalFile(path: "Singer - Cloud Song.flac", size: 10, modified: 0, downloaded: false)
        let entry = await MusicLocalTags.read(file, root: root, covers: [:])
        XCTAssertEqual(entry.title, "Cloud Song")
        XCTAssertEqual(entry.artist, "Singer")
        XCTAssertFalse(entry.artwork)
    }

    // MARK: Formats, album IDs, LIKE escaping

    func testAudioExtensionsAlwaysSet() {
        for ext in ["mp3", "m4a", "m4b", "aac", "flac", "wav", "aif", "aiff", "aifc", "caf"] {
            XCTAssertTrue(MusicLocalLibrary.audioExtensions.contains(ext), ext)
        }
        XCTAssertEqual(MusicLocalLibrary.concurrency, 4)
        XCTAssertEqual(MusicLocalLibrary.batch, 64)
    }

    func testIsAvailable() {
        XCTAssertTrue(MusicLocalLibrary.isAvailable)
    }

    func testAlbumEncodeDecodeRoundTrip() {
        let id = MusicLocalAlbum.encode(artist: "Artist", album: "Album")
        XCTAssertEqual(MusicLocalAlbum.decode(id)?.artist, "Artist")
        XCTAssertEqual(MusicLocalAlbum.decode(id)?.album, "Album")
        XCTAssertNil(MusicLocalAlbum.decode("no-separator"))
        XCTAssertNil(MusicLocalAlbum.decode("a\u{1F}b\u{1F}c"))
    }

    func testPatternEscapesLikeWildcards() {
        XCTAssertEqual(MusicLocalLibrary.pattern("50%_x"), .text("%50\\%\\_x%"))
        XCTAssertEqual(MusicLocalLibrary.pattern("a\\b"), .text("%a\\\\b%"))
        XCTAssertEqual(MusicLocalLibrary.pattern("plain"), .text("%plain%"))
    }

    // MARK: Folder listing (Yingxia `:289-321`)

    func testListWalksFoldersFindsCoversSkipsHidden() throws {
        let root = try tempDir("list")
        defer { try? FileManager.default.removeItem(at: root) }
        let album = root.appendingPathComponent("My Album", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("01. First Song.mp3"))
        try Data("x".utf8).write(to: root.appendingPathComponent("Artist - Second.flac"))
        try Data("x".utf8).write(to: album.appendingPathComponent("03. Third.m4a"))
        try Data("x".utf8).write(to: album.appendingPathComponent("cover.jpg"))
        // A second directory: the `albumart*` prefix counts as a cover name too.
        let other = root.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: other.appendingPathComponent("albumartsmall.webp"))
        try Data("x".utf8).write(to: root.appendingPathComponent(".hidden.mp3"))
        try Data("x".utf8).write(to: root.appendingPathComponent("notes.txt"))
        let listing = MusicLocalLibrary.list(root)
        XCTAssertEqual(listing.files.map(\.path).sorted(),
                       ["01. First Song.mp3", "Artist - Second.flac", "My Album/03. Third.m4a"])
        XCTAssertTrue(listing.files.allSatisfy { $0.downloaded })
        XCTAssertEqual(listing.covers["My Album"], "cover.jpg")
        XCTAssertEqual(listing.covers["Other"], "albumartsmall.webp")
        XCTAssertNil(listing.covers[""])
    }

    // MARK: Folders table + reads (temp DB, no bookmarks)

    func testFoldersLoadFromDatabaseAndRemoveDropsTracks() throws {
        let (db, dbURL) = try tempDB()
        defer { Database.remove(dbURL) }
        try insertFolder(db, id: "f1", name: "Music", path: "/tmp/music")
        try insertEntry(db, folder: "f1", path: "Song.mp3", title: "Song", artist: "A", album: "Al", albumArtist: "A")
        let library = MusicLocalLibrary(database: db)
        XCTAssertEqual(library.folders.map(\.id), ["f1"])
        XCTAssertEqual(library.folder("f1")?.name, "Music")
        XCTAssertFalse(library.folder("f1")?.isDocuments ?? true)
        XCTAssertEqual(library.songCount, 1)
        library.remove("f1")
        XCTAssertTrue(library.folders.isEmpty)
        XCTAssertEqual(library.songCount, 0)
    }

    func testRemoveDocumentsIsANoOp() throws {
        let (db, dbURL) = try tempDB()
        defer { Database.remove(dbURL) }
        let library = MusicLocalLibrary(database: db)
        library.remove(MusicLocalLibrary.documentsID) // never created; must not crash or throw
        XCTAssertTrue(library.folders.isEmpty)
    }

    func testSongsAlbumsArtistsReads() throws {
        let (db, dbURL) = try tempDB()
        defer { Database.remove(dbURL) }
        try insertFolder(db, id: "f1", name: "Music", path: "/tmp/music")
        try insertEntry(db, folder: "f1", path: "a.mp3", title: "Alpha", artist: "Singer", album: "Hits", albumArtist: "Singer",
                        track: 1, disc: 1, year: 2020, duration: 180, artwork: true)
        try insertEntry(db, folder: "f1", path: "b.mp3", title: "Beta", artist: "Singer", album: "Hits", albumArtist: "Singer",
                        track: 2, disc: 1, year: 2020, duration: 200, artwork: false)
        try insertEntry(db, folder: "f1", path: "c.mp3", title: "100%_Cool", artist: "Other", album: "Misc", albumArtist: "Other",
                        track: 1, duration: 90)
        let library = MusicLocalLibrary(database: db)

        let songs = library.songs()
        XCTAssertEqual(songs.map(\.title), ["100%_Cool", "Alpha", "Beta"])
        let alpha = songs.first { $0.title == "Alpha" }
        XCTAssertEqual(alpha?.videoId, "f1/a.mp3")
        XCTAssertEqual(alpha?.catalogIDs, [.local: "f1/a.mp3"])
        XCTAssertTrue(alpha?.isOwn ?? false)
        XCTAssertEqual(alpha?.album, "Hits")
        XCTAssertEqual(alpha?.albumIDs, [.local: MusicLocalAlbum.encode(artist: "Singer", album: "Hits")])
        XCTAssertEqual(alpha?.durationSeconds, 180)
        XCTAssertEqual(alpha?.year, 2020)
        XCTAssertEqual(alpha?.coverURLString, MusicOwnArtwork.local("f1/a.mp3")?.absoluteString)
        XCTAssertNil(songs.first { $0.title == "Beta" }?.coverURLString)

        // LIKE search escapes % and _: "100%" matches the literal name, not everything.
        XCTAssertEqual(library.songs(matching: "100%").map(\.title), ["100%_Cool"])
        XCTAssertEqual(library.songs(matching: "singer").map(\.title), ["Alpha", "Beta"])
        XCTAssertEqual(library.songs(matching: "Hits").map(\.title), ["Alpha", "Beta"])
        XCTAssertTrue(library.songs(matching: "zzz").isEmpty)

        let albums = library.albums()
        XCTAssertEqual(albums.map(\.title), ["Hits", "Misc"])
        let hits = albums.first { $0.title == "Hits" }
        XCTAssertEqual(hits?.platform, .local)
        XCTAssertEqual(hits?.subtitle, "Singer")
        XCTAssertEqual(hits?.trackCount, 2)
        XCTAssertEqual(hits?.year, "2020")
        XCTAssertEqual(hits?.artworkURLString, MusicOwnArtwork.local("f1/a.mp3")?.absoluteString)
        XCTAssertEqual(library.albums(matching: "hit").map(\.title), ["Hits"])
        XCTAssertTrue(library.albums(matching: "zzz").isEmpty)

        let artists = library.artists()
        XCTAssertEqual(artists.map(\.name), ["Other", "Singer"])
        XCTAssertEqual(artists.first { $0.name == "Singer" }?.songs, 2)
        XCTAssertEqual(artists.first { $0.name == "Singer" }?.albums, 1)
        XCTAssertEqual(library.artists(matching: "sing").map(\.name), ["Singer"])

        XCTAssertEqual(library.tracks(albumArtist: "Singer", album: "Hits").map(\.title), ["Alpha", "Beta"])
        XCTAssertEqual(library.tracks(artist: "Other").map(\.title), ["100%_Cool"])
        XCTAssertTrue(library.tracks(albumArtist: "Nobody", album: "Hits").isEmpty)
    }

    func testTrackRowMappingSkipsEmptyArtistAndAlbum() throws {
        let (db, dbURL) = try tempDB()
        defer { Database.remove(dbURL) }
        try insertFolder(db, id: "f1", name: "Music", path: "/tmp/music")
        try insertEntry(db, folder: "f1", path: "x.mp3", title: "Untitled", artist: "", album: "", albumArtist: "")
        let library = MusicLocalLibrary(database: db)
        let song = try XCTUnwrap(library.songs().first)
        XCTAssertNil(song.artist)
        XCTAssertNil(song.album)
        XCTAssertNil(song.albumIDs)
        XCTAssertNil(song.coverURLString)
        XCTAssertNil(song.durationSeconds)
        XCTAssertNil(song.year)
        XCTAssertTrue(library.albums().isEmpty)
    }

    // MARK: Catalog (Yingxia `:475-494`)

    func testLocalCatalogAlbumsOnlyPageOne() async throws {
        let (db, dbURL) = try tempDB()
        defer { Database.remove(dbURL) }
        try insertFolder(db, id: "f1", name: "Music", path: "/tmp/music")
        try insertEntry(db, folder: "f1", path: "a.mp3", title: "Alpha", artist: "Singer", album: "Hits", albumArtist: "Singer", track: 1)
        try insertEntry(db, folder: "f1", path: "b.mp3", title: "Beta", artist: "Singer", album: "Hits", albumArtist: "Singer", track: 2)
        let catalog = MusicLocalCatalog(library: MusicLocalLibrary(database: db))
        XCTAssertEqual(catalog.platform, .local)
        let albums = try await catalog.searchCollections("", kind: .album, page: 1)
        XCTAssertEqual(albums.map(\.title), ["Hits"])
        let noPlaylists = try await catalog.searchCollections("", kind: .playlist, page: 1)
        XCTAssertTrue(noPlaylists.isEmpty)
        let pageTwo = try await catalog.searchCollections("", kind: .album, page: 2)
        XCTAssertTrue(pageTwo.isEmpty)
        let tracks = try await catalog.tracks(of: albums[0])
        XCTAssertEqual(tracks.map(\.title), ["Alpha", "Beta"])
        await XCTAssertThrowsErrorAsync {
            try await catalog.tracks(of: MusicCollection(
                kind: .album, platform: .local, collectionID: "bad-id", title: "Bad"))
        }
    }

    // MARK: Playback / lyrics / artwork without a resolvable folder (Linux: no bookmarks)

    func testFileThrowsForUnknownFolder() throws {
        let (db, dbURL) = try tempDB()
        defer { Database.remove(dbURL) }
        let library = MusicLocalLibrary(database: db)
        XCTAssertThrowsError(try library.file("nope/song.mp3")) { error in
            XCTAssertEqual(error as? SourceError, .noResource)
        }
        XCTAssertThrowsError(try library.file("noslash"))
    }

    func testSelectionLyricsArtworkFailCleanlyWithoutFolder() async throws {
        let (db, dbURL) = try tempDB()
        defer { Database.remove(dbURL) }
        let library = MusicLocalLibrary(database: db)
        let track = PlaylistTrack(videoId: "f1/song.mp3", title: "Song", catalogIDs: [.local: "f1/song.mp3"])
        await XCTAssertThrowsErrorAsync { try await library.selection(for: track, id: "f1/song.mp3") }
        let lyrics = await library.lyrics(id: "f1/song.mp3")
        XCTAssertNil(lyrics)
        let artwork = await library.artworkData(id: "f1/song.mp3")
        XCTAssertNil(artwork)
    }

    func testScanFinishesWithNoSongsWhenFolderUnopenable() async throws {
        let (db, dbURL) = try tempDB()
        defer { Database.remove(dbURL) }
        // A folder row with no bookmark: on Linux (and on iOS, with
        // no Documents fallback) it cannot be opened, so the scan
        // finishes with nothing indexed instead of hanging or crashing.
        try insertFolder(db, id: "f1", name: "Gone", path: "/tmp/nowhere")
        let library = MusicLocalLibrary(database: db)
        let box = ProgressBox()
        await library.scan(progress: { box.value = $0 })
        XCTAssertTrue(box.value.finished)
        XCTAssertEqual(box.value.found, 0)
        XCTAssertEqual(library.songCount, 0)
        XCTAssertFalse(library.isScanning)
    }

    func testScanWithNoFoldersFinishes() async throws {
        let (db, dbURL) = try tempDB()
        defer { Database.remove(dbURL) }
        let library = MusicLocalLibrary(database: db)
        let box = ProgressBox()
        await library.scan(progress: { box.value = $0 })
        XCTAssertTrue(box.value.finished)
        // A second scan inside the minimum interval is skipped.
        await library.scan(minimumInterval: 600, progress: { _ in XCTFail("skipped scan must not report progress") })
    }

    // MARK: Add on Linux (bookmarks unsupported)

    func testAddThrowsUnsupportedOnLinux() throws {
        let (db, dbURL) = try tempDB()
        defer { Database.remove(dbURL) }
        let library = MusicLocalLibrary(database: db)
        let url = FileManager.default.temporaryDirectory
        #if canImport(Darwin)
        // Bookmarks work on Darwin; adding the temp dir would write
        // a real folder row, so this case is Linux-only by design.
        _ = url
        #else
        XCTAssertThrowsError(try library.add(url)) { error in
            guard case LocalFoldersError.unsupported = error else {
                return XCTFail("expected .unsupported, got \(error)")
            }
        }
        #endif
    }

    // MARK: LRC text decoding (Yingxia `:447-454`)

    func testTextReadsUTF8AndUTF16AndRejectsOversize() throws {
        let root = try tempDir("text")
        defer { try? FileManager.default.removeItem(at: root) }
        let utf8 = root.appendingPathComponent("a.lrc")
        try "[00:01.00]Hello\n".write(to: utf8, atomically: true, encoding: .utf8)
        XCTAssertEqual(MusicLocalLibrary.text(utf8), "[00:01.00]Hello\n")
        let utf16 = root.appendingPathComponent("b.lrc")
        var data = Data([0xFF, 0xFE])
        data += "[00:02.00]Hi\n".data(using: .utf16LittleEndian) ?? Data()
        try data.write(to: utf16)
        XCTAssertTrue(MusicLocalLibrary.text(utf16)?.contains("Hi") ?? false)
        let big = root.appendingPathComponent("big.lrc")
        try Data(repeating: 0x61, count: 1_000_000).write(to: big)
        XCTAssertNil(MusicLocalLibrary.text(big))
        XCTAssertNil(MusicLocalLibrary.text(root.appendingPathComponent("missing.lrc")))
    }

    // MARK: Folder codable round-trip

    func testFolderCodableRoundTrip() throws {
        let folder = MusicLocalFolder(id: "f1", name: "Music", path: "/music", bookmark: Data([1, 2, 3]),
                                      added: Date(timeIntervalSince1970: 1000), scanned: nil, songs: 5)
        let decoded = try JSONDecoder().decode(MusicLocalFolder.self, from: try JSONEncoder().encode(folder))
        XCTAssertEqual(decoded, folder)
        XCTAssertFalse(decoded.isDocuments)
        XCTAssertTrue(MusicLocalFolder(id: MusicLocalLibrary.documentsID, name: "", path: "/", bookmark: nil).isDocuments)
    }
}

// `XCTAssertThrowsError` has no async spelling in this toolchain;
// the detached task rethrows so the sync assertion can catch it.
private func XCTAssertThrowsErrorAsync<T>(_ body: @escaping () async throws -> T,
                                         _ message: @autoclosure () -> String = "",
                                         file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await body()
        XCTFail("expected error: \(message())", file: file, line: line)
    } catch {
        // Expected.
    }
}

/// A `@Sendable` holder for the scan-progress closure, which runs
/// on another task: a captured `var` would be a data race.
private final class ProgressBox: @unchecked Sendable {
    var value = MusicLocalScanProgress()
}
