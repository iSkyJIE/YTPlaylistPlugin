import Foundation
import XCTest
@testable import AlohaCore

// Downloads store: save / refresh / delete / file URLs, all on a
// caller-supplied directory. Network is never touched here: the
// source URLs are local files.

final class DownloadsStoreTests: XCTestCase {

    private func tempDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadsStoreTests-\(UUID().uuidString)")
    }

    private func writeSource(_ name: String, bytes: [UInt8]) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadsStoreTests-src-\(UUID().uuidString)-\(name)")
        try Data(bytes).write(to: url)
        return url
    }

    func testFileNameSanitisation() {
        XCTAssertEqual(
            DownloadsStore.fileName(for: "abc123", sourceURL: URL(string: "https://example.com/a.mp3")!),
            "abc123.mp3")
        XCTAssertEqual(
            DownloadsStore.fileName(for: "a/b?c=d", sourceURL: URL(string: "https://example.com/a")!),
            "a_b_c_d.m4a")
        XCTAssertEqual(
            DownloadsStore.fileName(for: "///", sourceURL: URL(string: "https://example.com/a.FLAC")!),
            "track.flac")
        XCTAssertEqual(
            DownloadsStore.fileName(for: "song-1_2", sourceURL: URL(string: "https://example.com/a.wav")!),
            "song-1_2.wav")
    }

    func testSaveAndList() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        XCTAssertFalse(store.hasDownloads)
        XCTAssertTrue(store.tracks.isEmpty)
        let source = try writeSource("song.m4a", bytes: [1, 2, 3, 4])
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist",
                                  durationSeconds: 180, source: .qq)
        let saved = try await store.save(track: track, from: source)
        XCTAssertEqual(saved.id, "song-1")
        XCTAssertEqual(saved.title, "Song One")
        XCTAssertEqual(saved.artist, "Artist")
        XCTAssertEqual(saved.fileName, "song-1.m4a")
        XCTAssertEqual(saved.size, 4)
        XCTAssertEqual(saved.duration, 180)
        XCTAssertTrue(store.hasDownloads)
        XCTAssertEqual(store.tracks.count, 1)
        XCTAssertEqual(store.fileURL(for: saved), directory.appendingPathComponent("song-1.m4a"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL(for: saved).path))
        // A fresh store on the same directory reads it back.
        let reopened = DownloadsStore(directory: directory)
        XCTAssertEqual(reopened.tracks.count, 1)
        XCTAssertEqual(reopened.tracks.first?.title, "Song One")
    }

    func testSaveOverwritesSameTrack() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        _ = try await store.save(track: track, from: try writeSource("a.m4a", bytes: [1, 2]))
        let again = try await store.save(track: track, from: try writeSource("b.m4a", bytes: [1, 2, 3]))
        XCTAssertEqual(store.tracks.count, 1)
        XCTAssertEqual(again.size, 3)
    }

    func testDeleteRemovesFileAndEntry() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        let saved = try await store.save(track: track, from: try writeSource("a.m4a", bytes: [1]))
        try store.delete(saved)
        XCTAssertFalse(store.hasDownloads)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(for: saved).path))
        XCTAssertEqual(DownloadsStore(directory: directory).tracks.count, 0)
    }

    func testRefreshDropsMissingFiles() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        let saved = try await store.save(track: track, from: try writeSource("a.m4a", bytes: [1]))
        try FileManager.default.removeItem(at: store.fileURL(for: saved))
        store.refresh()
        XCTAssertTrue(store.tracks.isEmpty)
        // And the stale index entry is gone for the next open.
        XCTAssertEqual(DownloadsStore(directory: directory).tracks.count, 0)
    }

    func testRefreshIgnoresOrphanFiles() throws {
        // (1.0.90) Yingxia `load()` (`MusicDownloads.swift:341-372`)
        // reads the index only; an audio file on disk with no index
        // record is not a song. The old behaviour listed it with
        // title = filename and an empty artist.
        let directory = tempDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([9, 9]).write(to: directory.appendingPathComponent("orphan.mp3"))
        try Data([1]).write(to: directory.appendingPathComponent("notes.txt"))
        let store = DownloadsStore(directory: directory)
        XCTAssertTrue(store.tracks.isEmpty)
    }

    func testCorruptIndexReadsEmpty() throws {
        let directory = tempDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appendingPathComponent("downloads.json"))
        let store = DownloadsStore(directory: directory)
        XCTAssertTrue(store.tracks.isEmpty)
    }

    // MARK: - 1.0.71 export fix

    func testFileNameRejectsTmpExtension() {
        // The regression (Jack 2026-12-09 09:32 HST): a download
        // temp file is `CFNetworkDownload_*.tmp` and `fileName`
        // kept `.tmp` verbatim, so every cached file was `<id>.tmp`
        // and the export share sheet opened blank.
        XCTAssertEqual(
            DownloadsStore.fileName(for: "abc123", sourceURL: URL(fileURLWithPath: "/tmp/CFNetworkDownload_abc123.tmp")),
            "abc123.m4a")
        XCTAssertEqual(
            DownloadsStore.fileName(for: "abc123", sourceURL: URL(string: "https://example.com/a.bin")!),
            "abc123.m4a")
        XCTAssertEqual(
            DownloadsStore.fileName(for: "abc123", sourceURL: URL(string: "https://example.com/a.mp3")!),
            "abc123.mp3")
    }

    func testFileExtensionFollowsContentFirst() {
        // (1.0.90) Yingxia `Transfer.fileExtension`
        // (`DownloadTransfer.swift:468-496`): the first bytes win
        // over the name — magic bytes first, then the URL
        // extension, then the MIME type, then the default.
        let url = URL(string: "https://example.com/a.mp3")!
        // ID3 tag -> mp3, whatever the MIME says.
        XCTAssertEqual(DownloadsStore.fileExtension(url: url, mimeType: "application/octet-stream", head: Data([0x49, 0x44, 0x33, 0x03])), "mp3")
        // MPEG frame sync -> mp3.
        XCTAssertEqual(DownloadsStore.fileExtension(url: url, mimeType: nil, head: Data([0xFF, 0xFB])), "mp3")
        // ADTS sync -> aac, NOT mp3 (the 1.0.89 prober mapped all
        // 0xFF 0xE0 to mp3).
        XCTAssertEqual(DownloadsStore.fileExtension(url: url, mimeType: nil, head: Data([0xFF, 0xF1])), "aac")
        XCTAssertEqual(DownloadsStore.fileExtension(url: url, mimeType: nil, head: Data([0xFF, 0xF9])), "aac")
        // fLaC -> flac.
        XCTAssertEqual(DownloadsStore.fileExtension(url: url, mimeType: nil, head: Data([0x66, 0x4C, 0x61, 0x43])), "flac")
        // ftyp box -> mp4, even for an audio URL.
        XCTAssertEqual(DownloadsStore.fileExtension(url: url, mimeType: "audio/mp4", head: Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x4D, 0x34, 0x41, 0x20])), "mp4")
        // EBML -> mkv.
        XCTAssertEqual(DownloadsStore.fileExtension(url: url, mimeType: nil, head: Data([0x1A, 0x45, 0xDF, 0xA3])), "mkv")
        // Octet-stream MIME with MP3 bytes -> mp3, not .m4a (the
        // 1.0.89 MIME-only naming saved these as .m4a).
        XCTAssertEqual(DownloadsStore.fileExtension(url: URL(string: "https://example.com/a")!, mimeType: "application/octet-stream", head: Data([0xFF, 0xFB])), "mp3")
        // Unrecognised bytes fall back to the URL extension, then
        // the MIME type, then the default mp4.
        XCTAssertEqual(DownloadsStore.fileExtension(url: url, mimeType: nil, head: Data([0x00, 0x01])), "mp3")
        XCTAssertEqual(DownloadsStore.fileExtension(url: URL(string: "https://example.com/a")!, mimeType: "audio/mpeg", head: Data([0x00, 0x01])), "mp3")
        XCTAssertEqual(DownloadsStore.fileExtension(url: URL(string: "https://example.com/a")!, mimeType: nil, head: Data([0x00, 0x01])), "mp4")
    }

    func testSaveFromTmpSourceUsesGivenExtension() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        // The download path: a `CFNetworkDownload_*.tmp` source plus
        // the response MIME type.
        let tmpSource = try writeSource("CFNetworkDownload_12345.tmp", bytes: [1, 2, 3])
        let saved = try await store.save(track: track, from: tmpSource, fileExtension: "mp3")
        XCTAssertEqual(saved.fileName, "song-1.mp3")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL(for: saved).path))
        // Without a known type the `.tmp` must still not leak through.
        let directory2 = tempDirectory()
        let store2 = DownloadsStore(directory: directory2)
        let saved2 = try await store2.save(track: track, from: tmpSource)
        XCTAssertEqual(saved2.fileName, "song-1.m4a")
    }

    func testExportFileNameUsesTitle() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "My Song / Live", artist: "Artist")
        let saved = try await store.save(track: track, from: try writeSource("a.m4a", bytes: [1]))
        XCTAssertEqual(store.exportFileName(for: saved), "My Song Live.m4a")
        // An old `.tmp` cache exports under `.m4a` (Yingxia's
        // no-extension fallback), not `.tmp`.
        let old = DownloadedTrack(id: "old-1", title: "Old Song", artist: "", fileName: "old-1.tmp",
                                  size: 1, date: Date())
        XCTAssertEqual(store.exportFileName(for: old), "Old Song.m4a")
        // A title that sanitises to nothing takes the fallback.
        let blank = DownloadedTrack(id: "b-1", title: "...", artist: "", fileName: "b-1.m4a",
                                    size: 1, date: Date())
        XCTAssertEqual(store.exportFileName(for: blank, untitled: "Offline Cache"), "Offline Cache.m4a")
        XCTAssertEqual(DownloadsStore.exportSafeName("a/b:c?d*e\"f<g>h|i"), "a b c d e f g h i")
    }

    func testPrepareExportCopiesWithTitleName() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "My Song", artist: "Artist")
        let saved = try await store.save(track: track, from: try writeSource("a.m4a", bytes: [1, 2, 3]))
        let prepared = try store.prepareExport(for: saved)
        XCTAssertEqual(prepared.url.lastPathComponent, "My Song.m4a")
        XCTAssertEqual(try Data(contentsOf: prepared.url), Data([1, 2, 3]))
        // The copy lives outside the store directory…
        XCTAssertFalse(prepared.url.path.hasPrefix(directory.path))
        let folder = prepared.url.deletingLastPathComponent()
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        prepared.cleanup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        // …and the cache file itself is untouched.
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL(for: saved).path))
    }

    func testPrepareExportThrowsForMissingFile() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        let saved = try await store.save(track: track, from: try writeSource("a.m4a", bytes: [1]))
        try FileManager.default.removeItem(at: store.fileURL(for: saved))
        XCTAssertThrowsError(try store.prepareExport(for: saved)) { error in
            guard case ExportError.fileMissing = error else {
                return XCTFail("expected ExportError.fileMissing, got \(error)")
            }
        }
    }

    // MARK: - 1.0.75 row covers + album subtitle

    func testSaveStoresCoverAndAlbum() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist",
                                  durationSeconds: 180, coverURLString: "https://example.com/cover.jpg",
                                  source: .qq, album: "The Album")
        let saved = try await store.save(track: track, from: try writeSource("a.m4a", bytes: [1]))
        XCTAssertEqual(saved.coverURLString, "https://example.com/cover.jpg")
        XCTAssertEqual(saved.coverURL, URL(string: "https://example.com/cover.jpg"))
        XCTAssertEqual(saved.album, "The Album")
        // A fresh store on the same directory reads them back.
        let reopened = DownloadsStore(directory: directory)
        XCTAssertEqual(reopened.tracks.first?.coverURLString, "https://example.com/cover.jpg")
        XCTAssertEqual(reopened.tracks.first?.album, "The Album")
    }

    func testOldIndexWithoutCoverAndAlbumDecodes() throws {
        // An index written before 1.0.75 has neither key: the
        // synthesized Codable decode must not drop the entry —
        // Optional properties decode missing keys as nil.
        let directory = tempDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([1, 2]).write(to: directory.appendingPathComponent("old-1.m4a"))
        let json = """
        {"tracks":[{"id":"old-1","title":"Old Song","artist":"Old Artist","fileName":"old-1.m4a","size":2,"date":"2026-12-09T00:00:00Z"}]}
        """
        try Data(json.utf8).write(to: directory.appendingPathComponent("downloads.json"))
        let store = DownloadsStore(directory: directory)
        XCTAssertEqual(store.tracks.count, 1)
        XCTAssertNil(store.tracks.first?.coverURLString)
        XCTAssertNil(store.tracks.first?.album)
    }

    func testOldIndexWithoutCandidateAndProbeDecodesButDoesNotMount() throws {
        // An index written before 1.0.90 has neither key: the
        // entry still decodes and still lists, but `localFileURL`
        // is nil — the song plays from the network until it is
        // downloaded again.
        let directory = tempDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([0xFF, 0xFB]).write(to: directory.appendingPathComponent("old-1.mp3"))
        let json = """
        {"tracks":[{"id":"old-1","title":"Old Song","artist":"Old Artist","fileName":"old-1.mp3","size":2,"date":"2026-12-09T00:00:00Z"}]}
        """
        try Data(json.utf8).write(to: directory.appendingPathComponent("downloads.json"))
        let store = DownloadsStore(directory: directory)
        XCTAssertEqual(store.tracks.count, 1)
        XCTAssertNil(store.tracks.first?.candidate)
        XCTAssertNil(store.tracks.first?.probe)
        let track = PlaylistTrack(videoId: "old-1", title: "Old Song", artist: "Old Artist")
        XCTAssertNil(store.localFileURL(for: track))
    }

    // (1.0.77) The player's local-play check: the saved file for a
    // track, nil when it was never saved or its file is gone.
    // These pin the new contract (they call the new method, so old
    // code does not compile); they are not old-code-fails /
    // new-code-passes runtime regressions.
    func testLocalFileURLReturnsSavedFile() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        let saved = try await store.save(
            track: track, from: try writeSource("a.m4a", bytes: [1, 2]),
            candidate: DownloadCandidate(platform: .qq, songID: "song-1", provider: "qq"),
            probe: DownloadProbe(container: .mp3, isHLS: false, byteLength: 2))
        XCTAssertEqual(store.localFileURL(for: track), store.fileURL(for: saved))
    }

    func testLocalFileURLReturnsNilForLegacyEntryWithoutProbe() async throws {
        // (1.0.90) Strict Yingxia `localSelection`
        // (`MusicDownloads.swift:299-306`): no recorded
        // candidate+probe, no local selection — even when the
        // file is there and is valid MP3. The song plays from
        // the network until it is downloaded again.
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        _ = try await store.save(track: track, from: try writeSource("a.mp3", bytes: [0xFF, 0xFB, 0x90, 0x00]))
        XCTAssertNil(store.localFileURL(for: track))
    }

    func testLocalFileURLReturnsNilForUnsavedTrack() {
        let store = DownloadsStore(directory: tempDirectory())
        let track = PlaylistTrack(videoId: "never-saved", title: "Nope", artist: "Nobody")
        XCTAssertNil(store.localFileURL(for: track))
    }

    func testLocalFileURLReturnsNilWhenFileGone() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        let saved = try await store.save(track: track, from: try writeSource("a.m4a", bytes: [1]))
        try FileManager.default.removeItem(at: store.fileURL(for: saved))
        // No refresh() — the lookup itself must notice the file is gone.
        XCTAssertNil(store.localFileURL(for: track))
    }

    // (1.0.90) A download whose recorded probe places nothing
    // (playlist text / error page) must not mount: localFileURL
    // is nil, so the player falls through to the network. The
    // record and the file stay — nothing is deleted — until the
    // user deletes the entry or downloads the song again.
    func testLocalFileURLReturnsNilForDeadRecordedProbe() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        let playlist = Array("#EXTM3U\n#EXTINF:10,\nhttp://x/y.ts\n".utf8)
        _ = try await store.save(
            track: track, from: try writeSource("a.m4a", bytes: playlist),
            candidate: DownloadCandidate(platform: .qq, songID: "song-1", provider: "qq"),
            probe: DownloadProbe(container: nil, isHLS: false, byteLength: Int64(playlist.count)))
        XCTAssertNil(store.localFileURL(for: track))
    }

    // (1.0.78) Downloaded collections: the record a collection
    // page leaves behind, so the downloads page can shelf it
    // and its button can show Cached. These pin the new
    // contract (they call the new methods, so old code does
    // not compile); they are not old-code-fails / new-code-passes
    // runtime regressions.
    private func playlist(_ id: String, title: String) -> MusicCollection {
        MusicCollection(kind: .playlist, platform: .qq, collectionID: id,
                        title: title, subtitle: "Creator")
    }

    func testRecordCollectionPersists() {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let collection = playlist("pl-1", title: "Playlist One")
        store.recordCollection(collection, trackIDs: ["song-1", "song-2"])
        // A fresh store on the same directory reads it back.
        let reopened = DownloadsStore(directory: directory)
        XCTAssertEqual(reopened.collections.count, 1)
        let entry = reopened.collection(id: collection.id)
        XCTAssertEqual(entry?.collection.title, "Playlist One")
        XCTAssertEqual(entry?.trackIDs, ["song-1", "song-2"])
    }

    func testRecordCollectionReplacesSameId() {
        let store = DownloadsStore(directory: tempDirectory())
        let collection = playlist("pl-1", title: "Playlist One")
        store.recordCollection(collection, trackIDs: ["song-1"])
        store.recordCollection(collection, trackIDs: ["song-1", "song-2", "song-3"])
        XCTAssertEqual(store.collections.count, 1)
        XCTAssertEqual(store.collections.first?.trackIDs, ["song-1", "song-2", "song-3"])
    }

    func testRecordCollectionMostRecentFirst() {
        let store = DownloadsStore(directory: tempDirectory())
        store.recordCollection(playlist("pl-1", title: "One"), trackIDs: ["song-1"])
        store.recordCollection(playlist("pl-2", title: "Two"), trackIDs: ["song-2"])
        XCTAssertEqual(store.collections.map(\.id),
                       [playlist("pl-2", title: "Two").id, playlist("pl-1", title: "One").id])
    }

    func testRemoveCollectionReturnsUnsharedTracks() {
        let store = DownloadsStore(directory: tempDirectory())
        store.recordCollection(playlist("pl-1", title: "One"), trackIDs: ["shared", "only-one"])
        store.recordCollection(playlist("pl-2", title: "Two"), trackIDs: ["shared", "only-two"])
        let doomed = store.removeCollection(id: playlist("pl-1", title: "One").id)
        XCTAssertEqual(doomed, ["only-one"])
        XCTAssertEqual(store.collections.count, 1)
        XCTAssertEqual(store.collections.first?.trackIDs, ["shared", "only-two"])
        // Removing an unknown collection removes nothing.
        XCTAssertEqual(store.removeCollection(id: "qq:playlist:nope"), [])
    }

    func testDeletePrunesCollections() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let one = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        let two = PlaylistTrack(videoId: "song-2", title: "Song Two", artist: "Artist")
        let savedOne = try await store.save(track: one, from: try writeSource("a.m4a", bytes: [1]))
        let savedTwo = try await store.save(track: two, from: try writeSource("b.m4a", bytes: [2]))
        store.recordCollection(playlist("pl-1", title: "One"), trackIDs: ["song-1", "song-2"])
        try store.delete(savedOne)
        XCTAssertEqual(store.collection(id: playlist("pl-1", title: "One").id)?.trackIDs, ["song-2"])
        try store.delete(savedTwo)
        XCTAssertNil(store.collection(id: playlist("pl-1", title: "One").id))
        XCTAssertTrue(store.collections.isEmpty)
    }

    func testRefreshPrunesGoneFilesKeepsUnindexedIds() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let one = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        let two = PlaylistTrack(videoId: "song-2", title: "Song Two", artist: "Artist")
        let savedOne = try await store.save(track: one, from: try writeSource("a.m4a", bytes: [1]))
        let savedTwo = try await store.save(track: two, from: try writeSource("b.m4a", bytes: [2]))
        // "never-saved" was never indexed: it may still be on
        // its way in the queue, so refresh must keep it.
        store.recordCollection(playlist("pl-1", title: "One"),
                               trackIDs: ["song-1", "song-2", "never-saved"])
        try FileManager.default.removeItem(at: store.fileURL(for: savedOne))
        store.refresh()
        XCTAssertEqual(store.collection(id: playlist("pl-1", title: "One").id)?.trackIDs,
                       ["song-2", "never-saved"])
        try FileManager.default.removeItem(at: store.fileURL(for: savedTwo))
        store.refresh()
        XCTAssertEqual(store.collection(id: playlist("pl-1", title: "One").id)?.trackIDs,
                       ["never-saved"])
    }

    // MARK: - 1.0.79 HLS caching

    // An HLS song is a folder (`index.m3u8` + `parts/…`); the store
    // records the folder with `media` pointing at the playlist
    // (Yingxia `MusicDownload.media`). These pin the new contract
    // (they call the new methods, so old code does not compile);
    // they are not old-code-fails / new-code-passes runtime
    // regressions.

    /// Builds an HLS song folder under the store directory, as the
    /// transfer leaves it: the folder name is the track id's safe
    /// stem, matching `DownloadQueue.folderURL`.
    private func writeHLSFolder(_ id: String, in directory: URL, segmentBytes: [UInt8] = [0x47, 1, 2]) throws -> URL {
        let folder = DownloadQueue.folderURL(for: id, in: directory)
        let parts = folder.appendingPathComponent("parts", isDirectory: true)
        try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
        try Data("#EXTM3U\nparts/00000.ts\n#EXT-X-ENDLIST\n".utf8)
            .write(to: folder.appendingPathComponent("index.m3u8"))
        try Data(segmentBytes).write(to: parts.appendingPathComponent("00000.ts"))
        return folder
    }

    func testSaveHLSRecordsFolderAndLocalFileURL() throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist",
                                  durationSeconds: 180, source: .qq)
        let folder = try writeHLSFolder("song-1", in: directory)
        let saved = try store.saveHLS(track: track, folder: folder, media: "index.m3u8",
                                      candidate: DownloadCandidate(platform: .qq, songID: "song-1", provider: "qq"),
                                      probe: DownloadProbe(container: nil, isHLS: true, byteLength: nil))
        XCTAssertEqual(saved.media, "index.m3u8")
        XCTAssertEqual(saved.fileName, "song-1")
        // The size is the whole folder, playlist + parts.
        XCTAssertEqual(saved.size, 38 + 3)
        // Local play reads the playlist inside the folder.
        XCTAssertEqual(store.localFileURL(for: track),
                       folder.appendingPathComponent("index.m3u8"))
        // A fresh store on the same directory reads it back.
        let reopened = DownloadsStore(directory: directory)
        XCTAssertEqual(reopened.tracks.count, 1)
        XCTAssertEqual(reopened.tracks.first?.media, "index.m3u8")
        XCTAssertEqual(reopened.localFileURL(for: track),
                       folder.appendingPathComponent("index.m3u8"))
    }

    func testRefreshDropsEntryWhenPlaylistGone() throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        let folder = try writeHLSFolder("song-1", in: directory)
        let saved = try store.saveHLS(track: track, folder: folder, media: "index.m3u8")
        XCTAssertEqual(store.tracks.count, 1)
        // The folder is still there, but the playlist is gone: the
        // song is gone (Yingxia `hasMedia` checks the media file).
        try FileManager.default.removeItem(at: store.fileURL(for: saved))
        store.refresh()
        XCTAssertTrue(store.tracks.isEmpty)
        XCTAssertEqual(DownloadsStore(directory: directory).tracks.count, 0)
    }

    func testRefreshKeepsHLSEntryAndSizesFolder() throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        _ = try store.saveHLS(track: track,
                              folder: try writeHLSFolder("song-1", in: directory),
                              media: "index.m3u8",
                              candidate: DownloadCandidate(platform: .qq, songID: "song-1", provider: "qq"),
                              probe: DownloadProbe(container: nil, isHLS: true, byteLength: nil))
        store.refresh()
        XCTAssertEqual(store.tracks.count, 1)
        XCTAssertEqual(store.tracks.first?.size, 38 + 3)
        XCTAssertEqual(store.localFileURL(for: track)?.lastPathComponent, "index.m3u8")
    }

    func testDeleteRemovesHLSFolder() throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        let folder = try writeHLSFolder("song-1", in: directory)
        let saved = try store.saveHLS(track: track, folder: folder, media: "index.m3u8")
        try store.delete(saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertTrue(store.tracks.isEmpty)
        XCTAssertEqual(DownloadsStore(directory: directory).tracks.count, 0)
    }

    func testExportFileNameForHLSIsZip() {
        let track = DownloadedTrack(id: "song-1", title: "Song One", artist: "Artist",
                                    fileName: "song-1", size: 10, date: Date(), media: "index.m3u8")
        let store = DownloadsStore(directory: tempDirectory())
        XCTAssertEqual(store.exportFileName(for: track), "Song One.zip")
    }

    func testExportHLSProducesValidZip() throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        let folder = try writeHLSFolder("song-1", in: directory)
        let saved = try store.saveHLS(track: track, folder: folder, media: "index.m3u8")
        let prepared = try store.prepareExport(for: saved)
        defer { prepared.cleanup() }
        XCTAssertEqual(prepared.url.lastPathComponent, "Song One.zip")
        // The archive holds the playlist and its segment, with
        // their bytes intact — parsed back here, not just trusted.
        let bytes = [UInt8](try Data(contentsOf: prepared.url))
        func u16(_ at: Int) -> UInt16 { UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> UInt32 {
            UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
        }
        var names: [String] = []
        var offset = 0
        while offset + 30 <= bytes.count, u32(offset) == 0x0403_4b50 {
            let nameLength = Int(u16(offset + 26))
            let extraLength = Int(u16(offset + 28))
            let size = Int(u32(offset + 18))
            let nameStart = offset + 30
            let dataStart = nameStart + nameLength + extraLength
            names.append(String(bytes: bytes[nameStart..<(nameStart + nameLength)], encoding: .utf8) ?? "")
            // Entry names are relative to the song folder.
            XCTAssertEqual(Data(bytes[dataStart..<(dataStart + size)]),
                           try Data(contentsOf: folder.appendingPathComponent(names.last!)))
            offset = dataStart + size
        }
        XCTAssertEqual(names.sorted(), ["index.m3u8", "parts/00000.ts"])
        let end = bytes.count - 22
        XCTAssertEqual(u32(end), 0x0605_4b50)
        XCTAssertEqual(Int(u16(end + 10)), 2)
    }

    func testOldIndexWithoutMediaDecodes() throws {
        // An index written before 1.0.79 has no `media` key: the
        // entry still decodes, as a single-file download.
        let directory = tempDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([1, 2]).write(to: directory.appendingPathComponent("song-1.m4a"))
        let index = """
        {"tracks":[{"id":"song-1","title":"Song One","artist":"Artist","fileName":"song-1.m4a","size":2,"date":"2026-12-09T00:00:00Z"}]}
        """
        try Data(index.utf8).write(to: directory.appendingPathComponent("downloads.json"))
        let store = DownloadsStore(directory: directory)
        XCTAssertEqual(store.tracks.count, 1)
        XCTAssertNil(store.tracks.first?.media)
        XCTAssertEqual(store.fileURL(for: store.tracks[0]),
                       directory.appendingPathComponent("song-1.m4a"))
    }

    func testRefreshNeverListsSongFolderAsOrphan() throws {
        // A folder whose name ends in an audio extension (a track
        // id like `song.mp3`) must not be listed as an orphan file.
        let directory = tempDirectory()
        _ = try writeHLSFolder("song.mp3", in: directory)
        let store = DownloadsStore(directory: directory)
        XCTAssertTrue(store.tracks.isEmpty)
    }

    // MARK: - Lyrics and cover saved with the song (1.0.81)

    private func sampleLyrics() -> Lyrics {
        Lyrics(
            lines: [
                LyricLine(time: 0, text: "hello"),
                LyricLine(time: 5, text: "world", translation: "世界"),
            ],
            sourceLabel: "QQ")
    }

    func testLyricsRoundTripSingleFile() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let source = try writeSource("song.m4a", bytes: [1, 2, 3, 4])
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist",
                                  durationSeconds: 180, source: .qq)
        let saved = try await store.save(track: track, from: source)
        let lyrics = sampleLyrics()
        store.saveLyrics(lyrics, for: saved)
        // The sidecar sits beside the audio file, not inside a
        // folder the single-file layout does not have.
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("song-1.lyrics.json").path))
        XCTAssertEqual(store.lyrics(for: saved), lyrics)
        XCTAssertEqual(store.lyrics(for: track), lyrics)
        // A refresh keeps the song and never lists the sidecar as
        // an orphan file.
        store.refresh()
        XCTAssertEqual(store.tracks.count, 1)
        XCTAssertEqual(store.lyrics(for: saved), lyrics)
        // A fresh store on the same directory reads it back.
        let reopened = DownloadsStore(directory: directory)
        XCTAssertEqual(reopened.lyrics(for: track), lyrics)
    }

    func testLyricsRoundTripHLS() throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist",
                                  durationSeconds: 180, source: .qq)
        let folder = try writeHLSFolder("song-1", in: directory)
        let saved = try store.saveHLS(track: track, folder: folder, media: "index.m3u8")
        let lyrics = sampleLyrics()
        store.saveLyrics(lyrics, for: saved)
        // An HLS song is a folder, so its lyric is folder/lyrics.json,
        // exactly Yingxia's path.
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("lyrics.json").path))
        XCTAssertEqual(store.lyrics(for: saved), lyrics)
        XCTAssertEqual(store.lyrics(for: track), lyrics)
    }

    func testLyricsMissingReturnsNil() async throws {
        // A song cached before 1.0.81 has no lyric file: it reads
        // nil and is kept, never forced to re-download.
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let source = try writeSource("song.m4a", bytes: [1, 2, 3, 4])
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        let saved = try await store.save(track: track, from: source)
        XCTAssertNil(store.lyrics(for: saved))
        XCTAssertNil(store.lyrics(for: track))
        XCTAssertNil(store.lyrics(for: PlaylistTrack(videoId: "never-saved", title: "Nope")))
    }

    func testArtworkFileNameMatchesYingxia() {
        // The shared Artwork folder, named by the first 16 bytes
        // of the address's SHA-256 as hex, with no extension —
        // Yingxia `artworkFile` (`MusicDownloads.swift:317-320`).
        let directory = tempDirectory()
        let url = URL(string: "https://example.com/cover.jpg")!
        let file = DownloadsStore.artworkFile(for: url, in: directory)
        let digest = String(SHA256.hex(Data(url.absoluteString.utf8)).prefix(32))
        XCTAssertEqual(file, directory.appendingPathComponent("Artwork").appendingPathComponent(digest))
        XCTAssertEqual(file.pathExtension, "")
        XCTAssertNotEqual(
            DownloadsStore.artworkFile(for: URL(string: "https://example.com/other.jpg")!, in: directory),
            file)
        XCTAssertEqual(DownloadsStore.artworkFile(for: url, in: directory), file)
    }

    func testSaveArtworkSkipsExisting() throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let url = URL(string: "https://example.com/cover.jpg")!
        store.saveArtwork(Data([1, 2, 3]), for: url)
        let file = store.artworkFile(for: url)
        XCTAssertEqual(try Data(contentsOf: file), Data([1, 2, 3]))
        // A second save does not overwrite the first.
        store.saveArtwork(Data([9, 9, 9]), for: url)
        XCTAssertEqual(try Data(contentsOf: file), Data([1, 2, 3]))
    }

    func testLocalArtworkURL() throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist",
                                  coverURLString: "https://example.com/cover.jpg")
        XCTAssertNil(store.localArtworkURL(for: track))
        store.saveArtwork(Data([1, 2, 3]), for: track.coverURL!)
        let local = store.localArtworkURL(for: track)
        XCTAssertEqual(local, store.artworkFile(for: track.coverURL!))
        XCTAssertEqual(try Data(contentsOf: local!), Data([1, 2, 3]))
    }

    func testDeletePrunesOrphanCover() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let cover = "https://example.com/shared.jpg"
        let one = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "A",
                                coverURLString: cover)
        let two = PlaylistTrack(videoId: "song-2", title: "Song Two", artist: "A",
                                coverURLString: cover)
        let source = try writeSource("song.m4a", bytes: [1])
        let savedOne = try await store.save(track: one, from: source)
        let savedTwo = try await store.save(track: two, from: source)
        store.saveArtwork(Data([1]), for: URL(string: cover)!)
        let file = store.artworkFile(for: URL(string: cover)!)
        // One song still shows the cover: the file stays.
        try store.delete(savedOne)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        // No saved song shows it anymore: the file goes.
        try store.delete(savedTwo)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    /// The entry names inside a stored ZIP, in order.
    private func zipEntryNames(_ url: URL) throws -> [String] {
        let bytes = [UInt8](try Data(contentsOf: url))
        func u16(_ at: Int) -> UInt16 { UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> UInt32 {
            UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
        }
        var names: [String] = []
        var offset = 0
        while offset + 30 <= bytes.count, u32(offset) == 0x0403_4b50 {
            let nameLength = Int(u16(offset + 26))
            let extraLength = Int(u16(offset + 28))
            let size = Int(u32(offset + 18))
            let nameStart = offset + 30
            let dataStart = nameStart + nameLength + extraLength
            names.append(String(bytes: bytes[nameStart..<(nameStart + nameLength)], encoding: .utf8) ?? "")
            offset = dataStart + size
        }
        return names
    }

    func testExportHLSIncludesLyrics() throws {
        // An HLS export zips the whole folder, so a lyrics.json
        // saved in it rides along in the ZIP on its own.
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        let folder = try writeHLSFolder("song-1", in: directory)
        let saved = try store.saveHLS(track: track, folder: folder, media: "index.m3u8")
        store.saveLyrics(sampleLyrics(), for: saved)
        let prepared = try store.prepareExport(for: saved)
        defer { prepared.cleanup() }
        XCTAssertEqual(prepared.url.lastPathComponent, "Song One.zip")
        XCTAssertEqual(
            try zipEntryNames(prepared.url).sorted(),
            ["index.m3u8", "lyrics.json", "parts/00000.ts"])
    }

    func testExportSingleFileIsAudioOnly() async throws {
        // Yingxia's song export is the audio file only
        // (`CachedExport.songs`, `CachedExport.swift:34-40`): the
        // lyric and the cover are not bundled with it.
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let source = try writeSource("song.m4a", bytes: [1, 2, 3, 4])
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist")
        let saved = try await store.save(track: track, from: source)
        store.saveLyrics(sampleLyrics(), for: saved)
        store.saveArtwork(Data([1, 2, 3]), for: URL(string: "https://example.com/cover.jpg")!)
        let prepared = try store.prepareExport(for: saved)
        defer { prepared.cleanup() }
        XCTAssertEqual(prepared.url.lastPathComponent, "Song One.m4a")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: prepared.url.deletingLastPathComponent().path),
            ["Song One.m4a"])
    }

    // MARK: - Full probe record + local selection (1.0.104, wave 2, G17/G18)

    func testDownloadProbeRoundTripFromProbeResult() throws {
        let probe = MusicProbeResult(
            format: MusicAudioFormat(codec: .flac, sampleRate: 44100, bitDepth: 16),
            duration: 200, byteLength: 12345, completeness: .complete, evidence: [.header, .decoder])
        let recorded = DownloadProbe(probe: probe, container: .flac, isHLS: false, byteLength: 12345)
        XCTAssertEqual(recorded.codec, .flac)
        XCTAssertEqual(recorded.sampleRate, 44100)
        XCTAssertEqual(recorded.duration, 200)
        XCTAssertEqual(recorded.completeness, .complete)
        XCTAssertTrue(recorded.isLossless)
        let back = try XCTUnwrap(recorded.probeResult())
        XCTAssertEqual(back.format.codec, .flac)
        XCTAssertEqual(back.duration, 200)
        // JSON round-trip: the full record survives the store.
        let data = try JSONEncoder().encode(recorded)
        let decoded = try JSONDecoder().decode(DownloadProbe.self, from: data)
        XCTAssertEqual(decoded, recorded)
        // Old JSON (container only) still decodes: the new fields stay nil.
        let oldJSON = "{\"container\":\"mp3\",\"isHLS\":false,\"probedAt\":777000000}".data(using: .utf8)!
        let old = try JSONDecoder().decode(DownloadProbe.self, from: oldJSON)
        XCTAssertEqual(old.container, .mp3)
        XCTAssertNil(old.codec)
        XCTAssertNil(old.duration)
        XCTAssertEqual(old.probeResult()?.format.codec, .mp3, "the container implies the codec when no probe recorded one")
        XCTAssertFalse(old.isLossless)
    }

    func testLocalSelectionNeedsCandidateProbeAndFile() async throws {
        let directory = tempDirectory()
        let store = DownloadsStore(directory: directory)
        let track = PlaylistTrack(videoId: "song-1", title: "Song One", artist: "Artist",
                                  durationSeconds: 180, source: .qq)
        XCTAssertNil(store.localSelection(for: track), "never saved")
        let source = try writeSource("song.mp3", bytes: [0xFF, 0xFB, 0x90, 0x00])
        // Saved without candidate+probe: not selectable (the 1.0.90 rule).
        _ = try await store.save(track: track, from: source)
        XCTAssertNil(store.localSelection(for: track))
        // Saved with both: selectable, with the recorded probe.
        let candidate = DownloadCandidate(platform: .qq, songID: "1", provider: "vkeys")
        let probe = DownloadProbe(container: .mp3, isHLS: false, byteLength: 4)
        _ = try await store.save(track: track, from: source, candidate: candidate, probe: probe)
        let selected = try XCTUnwrap(store.localSelection(for: track))
        XCTAssertEqual(selected.candidate, candidate)
        // Field-wise: the store writes ISO8601 dates (whole
        // seconds), so the reloaded probedAt differs from the
        // saved one by a fraction of a second.
        XCTAssertEqual(selected.probe.container, probe.container)
        XCTAssertEqual(selected.probe.isHLS, probe.isHLS)
        XCTAssertEqual(selected.probe.byteLength, probe.byteLength)
        XCTAssertEqual(selected.probe.codec, probe.codec)
        XCTAssertLessThan(abs(selected.probe.probedAt.timeIntervalSince(probe.probedAt)), 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: selected.url.path))
        XCTAssertEqual(store.localFileURL(for: track), selected.url)
        // A deleted file is not selectable.
        try FileManager.default.removeItem(at: selected.url)
        XCTAssertNil(store.localSelection(for: track))
    }
}
