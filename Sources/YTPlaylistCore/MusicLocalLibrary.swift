import Foundation

#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

// MARK: - Local music library (Yingxia `MusicLocalLibrary`, `Sources/TVCore/MusicLocalLibrary.swift`, 65b207d)
//
// Audio files in folders on this device, indexed in SQLite
// (`MusicOwnLibraries.database`: `local_tracks` + `folders`,
// migrations v1 — Wave 1, `MusicOwnLibraries.swift`). Tags are
// read with AVFoundation once per file, again only when its size
// or date changes. Its songs belong to `MusicPlatform.local`,
// their ID the folder's ID and the file's path inside it
// (`MusicLocalLibrary.swift:39-43`, 65b207d).
//
// Adaptations for Aloha (Wave 2B):
// - NO automatic "On This Device" Documents row. Yingxia inserts
//   one on iOS (`MusicLocalLibrary.swift:81-84`, id `documents`,
//   the app's own Documents folder). The plugin has no Documents
//   folder of its own, so that row cannot be ported (plan §7).
//   Folders come ONLY from the picker. Nothing here reaches into
//   the host app's Documents. `isDocuments` and `documentsID`
//   survive as the identity check only.
// - Aloha has no `MusicTrack` / `MusicLyrics` /
//   `MusicPlaybackSelection` / `AVFoundationMusicInspector` /
//   `MusicProviderError` / `L10n`. Reads return
//   Aloha `PlaylistTrack`s; lyrics return Aloha `Lyrics` (built
//   from `LyricParser.parseLRCWithSync`); errors are Aloha
//   `SourceError`; failures to index a folder are swallowed per
//   folder (the index is left unchanged) and recorded in
//   `MusicDiagnostics` (`Database.swift`).
// - AVFoundation does NOT exist on Linux Swift, so every
//   AVFoundation-dependent read is gated with
//   `#if canImport(AVFoundation)` and falls back to the filename
//   guess (tags/artwork/duration stay empty) — see
//   `MusicLocalTags`. The file MUST keep compiling under
//   `swift build` on Linux; on iOS the gated branches run.
// - `url(of:)` delegates to Wave 1's `LocalFolders.url(of:)`,
//   which owns the security-scoped access and the stale-bookmark
//   renewal; this library re-saves a renewed bookmark through
//   the `LocalFolders.renewedBookmark(for:)` seam
//   (`LocalFolders.swift`, Wave 1).
// - Background indexing dies if the host is backgrounded or
//   killed; scans run while a page or settings is open. No
//   background-task invention (plan §7).
// - Wave 4 wiring: there is no Aloha equivalent of Yingxia's
//   `MusicPlaybackSelection` yet, so `selection(for:track:id:)`
//   returns the plain data Wave 4 needs — `MusicLocalSelection`
//   (file URL + codec + duration + byte length + completeness) —
//   and `lyrics(id:)` / `artworkData(id:)` return Aloha `Lyrics` /
//   `Data`. The intended Wave 4 call sites are the ones Wave 1
//   spelled out in `MusicOwnLibraries.swift`:
//   `MusicOwnPlayback.selection(for:download:)` local branch
//   (`download == true` → nil: local files cannot be
//   downloaded/cached, `MusicOwnLibraries.swift:66-67`, 65b207d)
//   and `MusicOwnArtwork.data(for:)` local branch.

// MARK: - Folder

/// A folder of music on this device (Yingxia `MusicLocalFolder`,
/// `MusicLocalLibrary.swift:7-20`, 65b207d): one picked in Files
/// (iCloud Drive and external drives included) or Finder, kept
/// with a bookmark.
public struct MusicLocalFolder: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// Where it was when last opened.
    public var path: String
    /// The system's bookmark: the picker's permission ends with the launch, and the bookmark carries it on.
    public var bookmark: Data?
    public var added: Date
    /// When its files were last indexed, and how many songs it had then.
    public var scanned: Date?
    public var songs: Int
    public init(id: String = UUID().uuidString, name: String, path: String, bookmark: Data?, added: Date = Date(), scanned: Date? = nil, songs: Int = 0) {
        self.id = id; self.name = name; self.path = path; self.bookmark = bookmark; self.added = added; self.scanned = scanned; self.songs = songs
    }
    public var isDocuments: Bool { id == MusicLocalLibrary.documentsID }
}

/// An artist in the local index: the songs credited to them.
/// (Yingxia `MusicLocalArtist`, `MusicLocalLibrary.swift:23-28`, 65b207d.)
public struct MusicLocalArtist: Identifiable, Hashable, Sendable {
    public var name: String
    public var songs: Int
    public var albums: Int
    public var id: String { name }
}

/// How an index run went. (Yingxia `MusicLocalScanProgress`,
/// `MusicLocalLibrary.swift:31-37`, 65b207d.)
public struct MusicLocalScanProgress: Equatable, Sendable {
    /// Audio files found so far, and those whose tags were read (new or changed ones only).
    public var found = 0
    public var read = 0
    public var toRead = 0
    public var finished = false
    public init() {}
}

/// What Wave 4 needs to play a local file: the file itself, what
/// it is, and how long it is. There is no Aloha equivalent of
/// Yingxia's `MusicPlaybackSelection` yet (Wave 4 defines it), so
/// this plain struct is the handoff — it is NOT an invented
/// selection type, only the data the selection is built from.
/// (`MusicLocalLibrary.selection`, `MusicLocalLibrary.swift:396-415`,
/// 65b207d: file URL + inspector probe, completeness `.complete`.)
public struct MusicLocalSelection: Sendable {
    public var fileURL: URL
    public var codec: MusicOwnCodec
    public var duration: Double?
    public var byteLength: Int?
    /// Local files are complete by definition — the whole file is on disk.
    public var isComplete: Bool

    public init(fileURL: URL, codec: MusicOwnCodec, duration: Double? = nil, byteLength: Int? = nil, isComplete: Bool = true) {
        self.fileURL = fileURL; self.codec = codec; self.duration = duration; self.byteLength = byteLength; self.isComplete = isComplete
    }
}

/// The local folders and an index of their audio files in SQLite
/// (`MusicOwnLibraries.database`): tags read with AVFoundation
/// once per file, again only when its size or date changes.
/// Indexing runs in the background, a few files at a time, writing
/// a batch per transaction, so a library of 10,000 files takes
/// neither the main thread nor much memory.
/// (Yingxia `MusicLocalLibrary`, `MusicLocalLibrary.swift:40-43`, 65b207d.)
public final class MusicLocalLibrary: @unchecked Sendable {
    public static let shared = MusicLocalLibrary(database: MusicOwnLibraries.database)
    /// Posted on the main queue after a folder is added or removed, or an index run changed the songs.
    /// (Yingxia `MusicLocalLibrary.swift:45`.)
    public static let changed = Notification.Name("MusicLocalLibraryChanged")
    public static let documentsID = "documents"

    let database: Database?
    private let lock = NSLock()
    private var loaded: [MusicLocalFolder]?
    /// Folders opened this launch; the access itself is kept by
    /// `LocalFolders` (`LocalFolders.url(of:)`), which owns the
    /// security-scoped resource — this dict only remembers where
    /// the folder is now, since the player reads a file long
    /// after it was indexed. (Yingxia `:52-54`.)
    private var opened: [String: URL] = [:]
    private var scanning: Task<Void, Never>?
    private var lastScan: Date?

    init(database: Database?) { self.database = database }

    /// Whether this device can have local folders: not Apple TV.
    /// The plugin is iOS-only, so this is true wherever it runs.
    /// (Yingxia `MusicLocalLibrary.swift:61-67`, 65b207d.)
    public static var isAvailable: Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }

    /// `NSLock.withLock` is not reliably available on Linux, so
    /// the lock is taken explicitly here (as in Wave 1's
    /// `LocalFolders.withOpened`).
    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: Folders

    /// The folders, oldest first. No Documents row is inserted:
    /// the plugin has no Documents folder of its own (see the file
    /// header). (Yingxia `MusicLocalLibrary.swift:70-94`, minus
    /// the `:81-84` Documents insert and the `L10n` rename.)
    public var folders: [MusicLocalFolder] {
        withLock {
            if loaded == nil {
                let rows = (try? database?.read { db in try db.query("SELECT folder FROM folders ORDER BY ord, id") { $0.data(0) } }) ?? nil
                loaded = (rows ?? []).compactMap { $0.flatMap { try? JSONDecoder().decode(MusicLocalFolder.self, from: $0) } }
            }
            return loaded ?? []
        }
    }

    public func folder(_ id: String) -> MusicLocalFolder? { folders.first { $0.id == id } }

    /// Adds a folder picked in the system's picker (picking a saved one again renews its bookmark) and indexes it.
    /// (Yingxia `MusicLocalLibrary.swift:99-110`, 65b207d. The
    /// scan itself is the caller's — Yingxia's `MusicOwnModel`
    /// scans after adding; this library does not scan here.)
    /// On Linux `LocalFolders.bookmarkData` throws `.unsupported`:
    /// folders from bookmarks simply can't resolve there.
    @discardableResult
    public func add(_ url: URL) throws -> MusicLocalFolder {
        #if os(iOS) || os(macOS)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #endif
        let bookmark = try LocalFolders.bookmarkData(url)
        let path = url.standardizedFileURL.path
        let name = (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? url.lastPathComponent
        var folder = folders.first { $0.path == path } ?? MusicLocalFolder(name: name, path: path, bookmark: bookmark)
        folder.bookmark = bookmark
        try save(folder)
        release(folder.id)
        return folder
    }

    /// Removes a folder and deletes its tracks. (Yingxia
    /// `MusicLocalLibrary.swift:112-122`, 65b207d. The Documents
    /// guard stays: a `documents` row can never be created here,
    /// but one must never be removable if it ever appears.)
    public func remove(_ id: String) {
        guard id != Self.documentsID else { return }
        withLock {
            try? database?.write { db in
                try db.execute("DELETE FROM folders WHERE id = ?", [.text(id)])
                try db.execute("DELETE FROM local_tracks WHERE folder = ?", [.text(id)])
            }
            loaded = loaded?.filter { $0.id != id }
        }
        release(id)
        notify()
    }

    private func save(_ folder: MusicLocalFolder) throws {
        let data = try JSONEncoder().encode(folder)
        try withLock {
            var list = loaded ?? []
            if let index = list.firstIndex(where: { $0.id == folder.id }) { list[index] = folder } else { list.append(folder) }
            try database?.write { db in
                try db.execute("INSERT OR REPLACE INTO folders(id, ord, folder) VALUES (?, ?, ?)",
                               [.text(folder.id), .init(list.firstIndex { $0.id == folder.id } ?? 0), .blob(data)])
            }
            loaded = list
        }
        notify()
    }

    private func release(_ id: String) {
        _ = withLock { opened.removeValue(forKey: id) }
        LocalFolders.release(id)
    }

    private func notify() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }

    /// Where the folder is now, its access started.
    /// (Yingxia `MusicLocalLibrary.swift:146-173`, 65b207d,
    /// delegated to Wave 1's `LocalFolders.url(of:)` — which
    /// resolves the bookmark, starts the scoped access, and
    /// keeps a fresh bookmark when the old one was stale — and
    /// re-saving that fresh bookmark here, via the
    /// `renewedBookmark(for:)` seam. A folder with no bookmark
    /// cannot be opened: there is no Documents fallback.)
    func url(of folder: MusicLocalFolder) throws -> URL {
        if let open = withLock({ opened[folder.id] }) { return open }
        let local = LocalFolder(id: folder.id, name: folder.name, path: folder.path, bookmark: folder.bookmark)
        let url: URL
        do {
            url = try LocalFolders.url(of: local)
        } catch {
            throw LocalFoldersError.unopenable(folder.name)
        }
        if let fresh = LocalFolders.renewedBookmark(for: folder.id) {
            var renewed = folder
            renewed.bookmark = fresh
            renewed.path = url.standardizedFileURL.path
            try? save(renewed)
        }
        let kept: URL? = withLock {
            if let other = opened[folder.id] { return other }
            opened[folder.id] = url
            return nil
        }
        return kept ?? url
    }

    // MARK: Indexing

    /// The file types indexed: the ones AVFoundation plays on this device (Ogg and Opus only where it can).
    /// (Yingxia `MusicLocalLibrary.swift:185-191`, 65b207d. On
    /// Linux there is no AVFoundation to ask, so only the always
    /// set is indexed — ogg/oga/opus are left out there, and the
    /// iOS build keeps Yingxia's exact rule.)
    public static let audioExtensions: Set<String> = {
        let always: Set<String> = ["mp3", "m4a", "m4b", "aac", "flac", "wav", "aif", "aiff", "aifc", "caf"]
        #if canImport(AVFoundation) && canImport(UniformTypeIdentifiers)
        let playable = Set(AVURLAsset.audiovisualTypes().map(\.rawValue))
        let maybe = ["ogg", "oga", "opus"].filter { ext in UTType(filenameExtension: ext).map { playable.contains($0.identifier) } ?? false }
        return always.union(maybe)
        #else
        return always
        #endif
    }()

    static let coverNames = ["cover", "folder", "front", "album", "albumart", "albumartsmall"]
    static let imageExtensions = ["jpg", "jpeg", "png", "webp"]
    /// Files whose tags are read at once, and files written per transaction.
    /// (Yingxia `MusicLocalLibrary.swift:195-196`, 65b207d.)
    static let concurrency = 4
    static let batch = 64

    /// Indexes every folder (or those named) unless one did within `minimumInterval`: new and changed files are read,
    /// files gone are dropped. One run at a time; asking during one waits for it. Progress is reported on any queue.
    /// (Yingxia `MusicLocalLibrary.swift:200-220`, 65b207d — a folder that fails to index is recorded in
    /// `MusicDiagnostics`, as Yingxia records it (`:212`), and the index is left unchanged.)
    public func scan(_ ids: [String]? = nil, minimumInterval: TimeInterval = 0,
                     progress: (@Sendable (MusicLocalScanProgress) -> Void)? = nil) async {
        if let running = withLock({ scanning }) { await running.value; return }
        if minimumInterval > 0, let last = withLock({ lastScan }), Date().timeIntervalSince(last) < minimumInterval { return }
        let targets = folders.filter { ids?.contains($0.id) ?? true }
        let task = Task.detached(priority: .utility) { [self] in
            var state = MusicLocalScanProgress()
            var changed = false
            for folder in targets where !Task.isCancelled {
                do {
                    if try await index(folder, state: &state, progress: progress) { changed = true }
                } catch {
                    // A folder that can't be opened (moved drive,
                    // revoked bookmark) is skipped; its index stays.
                    MusicDiagnostics.shared.record(.warning, "music", "local index failed: \(error)")
                }
            }
            state.finished = true
            progress?(state)
            if changed { notify() }
        }
        withLock { scanning = task }
        await task.value
        withLock { scanning = nil; lastScan = Date() }
    }

    public var isScanning: Bool { withLock { scanning != nil } }

    /// One folder; true when its songs changed.
    /// (Yingxia `MusicLocalLibrary.swift:226-287`, 65b207d.)
    private func index(_ folder: MusicLocalFolder, state: inout MusicLocalScanProgress,
                       progress: (@Sendable (MusicLocalScanProgress) -> Void)?) async throws -> Bool {
        guard let database else { return false }
        let root = try url(of: folder).resolvingSymlinksInPath()
        let known: [String: (size: Int, modified: Double)] = try database.read { db in
            var rows: [String: (Int, Double)] = [:]
            _ = try db.query("SELECT path, size, modified FROM local_tracks WHERE folder = ?", [.text(folder.id)]) { row -> Void in
                if let path = row.string(0) { rows[path] = (row.int(1), row.double(2)) }
            }
            return rows
        }
        let listing = Self.list(root)
        var pending: [MusicLocalFile] = []
        for file in listing.files {
            state.found += 1
            if let old = known[file.path], old.size == file.size, abs(old.modified - file.modified) < 1 { continue }
            pending.append(file)
        }
        let gone = Set(known.keys).subtracting(listing.files.map(\.path))
        state.toRead += pending.count
        progress?(state)
        var index = 0
        while index < pending.count, !Task.isCancelled {
            let slice = Array(pending[index..<min(index + Self.batch, pending.count)])
            index += slice.count
            let covers = listing.covers
            let entries = await withTaskGroup(of: MusicLocalEntry.self, returning: [MusicLocalEntry].self) { group in
                var results: [MusicLocalEntry] = [], next = 0
                while next < min(Self.concurrency, slice.count) {
                    let file = slice[next]; next += 1
                    group.addTask { await MusicLocalTags.read(file, root: root, covers: covers) }
                }
                for await entry in group {
                    results.append(entry)
                    if next < slice.count {
                        let file = slice[next]; next += 1
                        group.addTask { await MusicLocalTags.read(file, root: root, covers: covers) }
                    }
                }
                return results
            }
            try database.write { db in
                for entry in entries { try entry.insert(db, folder: folder.id) }
            }
            state.read += entries.count
            progress?(state)
        }
        if !gone.isEmpty {
            try database.write { db in
                for path in gone { try db.execute("DELETE FROM local_tracks WHERE folder = ? AND path = ?", [.text(folder.id), .text(path)]) }
            }
        }
        var updated = folder
        updated.scanned = Date()
        updated.songs = (try database.read { db in try db.scalar("SELECT COUNT(*) FROM local_tracks WHERE folder = ?", [.text(folder.id)]) }) ?? 0
        try save(updated)
        return !pending.isEmpty || !gone.isEmpty
    }

    /// The audio files under `root` (what Files and Finder hide left out), and which folders have a cover image.
    /// (Yingxia `MusicLocalLibrary.swift:289-321`, 65b207d.)
    static func list(_ root: URL) -> (files: [MusicLocalFile], covers: [String: String]) {
        #if canImport(Darwin)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
                                      .ubiquitousItemDownloadingStatusKey, .isUbiquitousItemKey]
        #else
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        #endif
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return ([], [:]) }
        let base = root.pathComponents.count
        var files: [MusicLocalFile] = [], covers: [String: String] = [:]
        for case let url as URL in walker {
            let ext = url.pathExtension.lowercased()
            let parts = url.resolvingSymlinksInPath().pathComponents
            guard parts.count > base else { continue }
            let path = parts.dropFirst(base).joined(separator: "/")
            if imageExtensions.contains(ext) {
                let name = url.deletingPathExtension().lastPathComponent.lowercased()
                let directory = parts.dropFirst(base).dropLast().joined(separator: "/")
                if coverNames.contains(name) || name.hasPrefix("albumart"), covers[directory] == nil { covers[directory] = url.lastPathComponent }
                continue
            }
            guard audioExtensions.contains(ext), let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            #if canImport(Darwin)
            let cloudOnly = values.isUbiquitousItem == true && values.ubiquitousItemDownloadingStatus != .current
            #else
            let cloudOnly = false
            #endif
            files.append(MusicLocalFile(path: path, size: values.fileSize ?? 0,
                                        modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0, downloaded: !cloudOnly))
        }
        return (files, covers)
    }

    // MARK: Reading the index

    static let columns = "id, title, artist, album, album_artist, track, disc, year, duration, artwork"

    /// One indexed row as the track the rest of the app plays:
    /// `videoId` is the local ID (`folder/path`), the `.local`
    /// catalog ID carries the same ID, the album ID is the
    /// `MusicLocalAlbum` encoding, and the cover is the
    /// `yingxia-music://local/` URL when the file (or its folder)
    /// has artwork. (Yingxia `MusicLocalLibrary.track`,
    /// `MusicLocalLibrary.swift:325-340`, 65b207d, over Aloha's
    /// `PlaylistTrack` — Aloha has no `MusicTrack`.)
    static func track(_ row: Database.Row) -> PlaylistTrack? {
        guard let id = row.string(0), let title = row.string(1) else { return nil }
        let artist = row.string(2) ?? "", album = row.string(3) ?? "", albumArtist = row.string(4) ?? ""
        return PlaylistTrack(
            videoId: id, title: title, artist: artist.isEmpty ? nil : artist,
            durationSeconds: row.isNull(8) ? nil : row.double(8),
            coverURLString: row.int(9) != 0 ? MusicOwnArtwork.local(id)?.absoluteString : nil,
            catalogIDs: [.local: id],
            album: album.isEmpty ? nil : album,
            albumIDs: album.isEmpty ? nil : [.local: MusicLocalAlbum.encode(artist: albumArtist, album: album)],
            year: row.isNull(7) ? nil : row.int(7))
    }

    private func query<T>(_ sql: String, _ bindings: [Database.Value] = [], _ map: (Database.Row) -> T?) -> [T] {
        let rows = (try? database?.read { db in try db.query(sql, bindings) { map($0) } }) ?? nil
        return (rows ?? []).compactMap { $0 }
    }

    /// `%text%` for LIKE, its own `%` and `_` escaped.
    /// (Yingxia `MusicLocalLibrary.swift:343-346`, 65b207d.)
    static func pattern(_ text: String) -> Database.Value {
        .text("%" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%")
    }

    public var songCount: Int {
        let count = try? database?.read { db in try db.scalar("SELECT COUNT(*) FROM local_tracks") }
        return (count ?? nil) ?? 0
    }

    /// Every song, by title; or those whose title, artist or album holds `matching`.
    /// (Yingxia `MusicLocalLibrary.swift:355-362`, 65b207d.)
    public func songs(matching text: String = "") -> [PlaylistTrack] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return query("SELECT \(Self.columns) FROM local_tracks ORDER BY title COLLATE NOCASE, path", [], Self.track) }
        let like = Self.pattern(text)
        return query("SELECT \(Self.columns) FROM local_tracks WHERE title LIKE ?1 ESCAPE '\\' OR artist LIKE ?1 ESCAPE '\\' OR album LIKE ?1 ESCAPE '\\' ORDER BY title COLLATE NOCASE, path",
                     [like], Self.track)
    }

    /// Albums (songs that name one), by title.
    /// (Yingxia `MusicLocalLibrary.swift:365-377`, 65b207d.)
    public func albums(matching text: String = "") -> [MusicCollection] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let filter = text.isEmpty ? "" : "AND (album LIKE ?1 ESCAPE '\\' OR album_artist LIKE ?1 ESCAPE '\\')"
        return query("""
            SELECT album_artist, album, COUNT(*), MAX(year), MAX(CASE WHEN artwork = 1 THEN id END) FROM local_tracks
            WHERE album != '' \(filter) GROUP BY album_artist, album ORDER BY album COLLATE NOCASE, album_artist COLLATE NOCASE
            """, text.isEmpty ? [] : [Self.pattern(text)]) { row in
            guard let artist = row.string(0), let album = row.string(1) else { return nil }
            return MusicCollection(kind: .album, platform: .local, collectionID: MusicLocalAlbum.encode(artist: artist, album: album), title: album,
                                   subtitle: artist, artworkURLString: row.string(4).flatMap { MusicOwnArtwork.local($0)?.absoluteString },
                                   trackCount: row.int(2),
                                   year: row.isNull(3) || row.int(3) == 0 ? nil : String(row.int(3)))
        }
    }

    /// Artists, by name. (Yingxia `MusicLocalLibrary.swift:379-387`, 65b207d.)
    public func artists(matching text: String = "") -> [MusicLocalArtist] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return query("""
            SELECT artist, COUNT(*), COUNT(DISTINCT album) FROM local_tracks \(text.isEmpty ? "" : "WHERE artist LIKE ?1 ESCAPE '\\'")
            GROUP BY artist ORDER BY artist = '', artist COLLATE NOCASE
            """, text.isEmpty ? [] : [Self.pattern(text)]) { row in
            MusicLocalArtist(name: row.string(0) ?? "", songs: row.int(1), albums: row.int(2))
        }
    }

    /// The songs of one album, in disc/track order.
    /// (Yingxia `MusicLocalLibrary.swift:389-392`, 65b207d.)
    public func tracks(albumArtist: String, album: String) -> [PlaylistTrack] {
        query("SELECT \(Self.columns) FROM local_tracks WHERE album_artist = ? AND album = ? ORDER BY disc, track, path",
              [.text(albumArtist), .text(album)], Self.track)
    }

    /// The songs of one artist, album by album.
    /// (Yingxia `MusicLocalLibrary.swift:394-396`, 65b207d.)
    public func tracks(artist: String) -> [PlaylistTrack] {
        query("SELECT \(Self.columns) FROM local_tracks WHERE artist = ? ORDER BY album COLLATE NOCASE, disc, track, path", [.text(artist)], Self.track)
    }

    // MARK: Playing

    /// The file of a song in the index, its folder's access started.
    /// (Yingxia `MusicLocalLibrary.swift:398-403`, 65b207d;
    /// `MusicProviderError.noResource` → Aloha `SourceError.noResource`.)
    func file(_ id: String) throws -> URL {
        guard let slash = id.firstIndex(of: "/"), let folder = folder(String(id[..<slash])) else { throw SourceError.noResource }
        let root = try url(of: folder)
        return LocalFolders.place(String(id[id.index(after: slash)...]), in: root)
    }

    /// How a local song plays: its file on disk, downloaded from
    /// iCloud first, probed where AVFoundation exists, complete.
    /// (Yingxia `MusicLocalLibrary.selection`,
    /// `MusicLocalLibrary.swift:405-415`, 65b207d.) Returns the
    /// plain `MusicLocalSelection` Wave 4 builds its selection
    /// from — see the file header. On Linux there is no
    /// AVFoundation inspector: the codec comes from the file
    /// extension and the duration from the index (the track).
    /// Local files cannot be downloaded/cached: the Wave 4
    /// `MusicOwnPlayback.selection(for:download:)` local branch
    /// must return nil when `download == true`
    /// (`MusicOwnLibraries.swift:66-67`, 65b207d) — that guard
    /// lives there, not here.
    public func selection(for track: PlaylistTrack, id: String) async throws -> MusicLocalSelection {
        let url = try file(id)
        try await LocalFolders.download(url)
        guard FileManager.default.fileExists(atPath: url.path) else { throw SourceError.noResource }
        let codec = MusicOwnPlayback.codec(suffix: url.pathExtension)
        #if canImport(AVFoundation)
        let duration: Double?
        do {
            let loaded = try await AVURLAsset(url: url).load(.duration)
            duration = loaded.seconds.isFinite && loaded.seconds > 0 ? loaded.seconds : nil
        } catch {
            duration = nil
        }
        #else
        let duration: Double? = nil
        #endif
        let byteLength = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        guard codec != .unknown || Self.audioExtensions.contains(url.pathExtension.lowercased()) else {
            throw SourceError.invalidResponse("unsupported local format: \(url.pathExtension)")
        }
        return MusicLocalSelection(fileURL: url, codec: codec, duration: duration ?? track.durationSeconds,
                                   byteLength: byteLength, isComplete: true)
    }

    /// An .lrc file beside the song (same name), else lyrics in its tags.
    /// (Yingxia `MusicLocalLibrary.lyrics`,
    /// `MusicLocalLibrary.swift:427-444`, 65b207d, over Aloha's
    /// `Lyrics` — `sourceLabel` is the file the words came from,
    /// as Yingxia's `sourceName` was. On Linux there are no
    /// embedded tags to read, so only the sibling `.lrc` can
    /// answer.)
    public func lyrics(id: String) async -> Lyrics? {
        guard let url = try? file(id) else { return nil }
        let base = url.deletingPathExtension().lastPathComponent
        let siblings = (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) ?? []
        if let name = siblings.first(where: { ($0 as NSString).pathExtension.lowercased() == "lrc" && ($0 as NSString).deletingPathExtension == base }),
           let text = Self.text(url.deletingLastPathComponent().appending(component: name)) {
            let (lines, synced) = LyricParser.parseLRCWithSync(text)
            guard !lines.isEmpty else { return nil }
            return Lyrics(lines: lines, sourceLabel: name, synced: synced)
        }
        guard let text = await MusicLocalTags.lyrics(url) else { return nil }
        let (lines, synced) = LyricParser.parseLRCWithSync(text)
        guard !lines.isEmpty else { return nil }
        return Lyrics(lines: lines, sourceLabel: url.lastPathComponent, synced: synced)
    }

    /// A text file in UTF-8 or UTF-16 (with its mark), else GB 18030, as Chinese .lrc files often are.
    /// (Yingxia `MusicLocalLibrary.text`,
    /// `MusicLocalLibrary.swift:447-454`, 65b207d. GB 18030 needs
    /// CoreFoundation's encoding table, so that branch is Darwin
    /// only — on Linux a GB 18030 file that is not valid UTF-8
    /// reads as nothing.)
    static func text(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), data.count < 1_000_000 else { return nil }
        if let text = String(data: data, encoding: .utf8) { return text }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16) { return text }
        #if canImport(Darwin)
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return String(data: data, encoding: gb)
        #else
        return nil
        #endif
    }

    /// The cover inside the file, else a cover image in its folder.
    /// (Yingxia `MusicLocalLibrary.artworkData`,
    /// `MusicLocalLibrary.swift:452-468`, 65b207d. This is the
    /// method Wave 1's `MusicOwnArtwork.data(for:)` local branch
    /// routes `yingxia-music://local/?id=` to. On Linux there is
    /// no embedded artwork to read, so only the sibling image
    /// can answer.)
    public func artworkData(id: String) async -> Data? {
        guard let url = try? file(id) else { return nil }
        if let data = await MusicLocalTags.artwork(url) { return data }
        let folder = url.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let image = names.first { name in
            let lower = (name as NSString).deletingPathExtension.lowercased()
            return Self.imageExtensions.contains((name as NSString).pathExtension.lowercased()) && (Self.coverNames.contains(lower) || lower.hasPrefix("albumart"))
        }
        return image.flatMap { try? Data(contentsOf: folder.appending(component: $0)) }
    }
}

/// An album's ID in the local index: its album artist and title.
/// (Yingxia `MusicLocalAlbum`, `MusicLocalLibrary.swift:466-479`, 65b207d.)
public enum MusicLocalAlbum {
    public static func encode(artist: String, album: String) -> String { artist + "\u{1F}" + album }
    public static func decode(_ id: String) -> (artist: String, album: String)? {
        let parts = id.components(separatedBy: "\u{1F}")
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }
}

/// The local index's albums for the collection page.
/// (Yingxia `MusicLocalCatalog`, `MusicLocalLibrary.swift:475-494`,
/// 65b207d, conforming to Aloha's `MusicCollectionSource` exactly
/// — see `MusicCollectionCatalogs.swift` for the QQ conformance
/// shape: `searchCollections` albums only, page 1; `tracks(of:)`
/// via the album decode.)
public struct MusicLocalCatalog: MusicCollectionSource {
    public let platform = MusicPlatform.local
    let library: MusicLocalLibrary
    public init(library: MusicLocalLibrary = .shared) { self.library = library }

    public func searchCollections(_ query: String, kind: MusicCollection.Kind, page: Int) async throws -> [MusicCollection] {
        kind == .album && page == 1 ? library.albums(matching: query) : []
    }

    public func tracks(of collection: MusicCollection) async throws -> [PlaylistTrack] {
        guard let (artist, album) = MusicLocalAlbum.decode(collection.collectionID) else { throw SourceError.noResource }
        return library.tracks(albumArtist: artist, album: album)
    }
}

/// An audio file found under a folder: its path there, size and date.
/// (Yingxia `MusicLocalFile`, `MusicLocalLibrary.swift:497-505`, 65b207d.)
struct MusicLocalFile: Sendable {
    var path: String
    var size: Int
    var modified: Double
    /// False for a file iCloud Drive keeps only in the cloud: its name is all the index reads, so indexing doesn't
    /// download the whole library.
    var downloaded: Bool
}

/// What the index keeps of a file.
/// (Yingxia `MusicLocalEntry`, `MusicLocalLibrary.swift:508-530`, 65b207d.)
struct MusicLocalEntry: Equatable, Sendable {
    var path: String
    var size: Int
    var modified: Double
    var title: String
    var artist: String
    var album: String
    var albumArtist: String
    var track: Int?
    var disc: Int?
    var year: Int?
    var duration: Double?
    var codec: String
    var artwork: Bool
    var lyrics: Bool

    func insert(_ db: Database.Connection, folder: String) throws {
        func number(_ value: Int?) -> Database.Value { value.map { .integer(Int64($0)) } ?? .null }
        try db.execute("""
            INSERT OR REPLACE INTO local_tracks(id, folder, path, size, modified, title, artist, album, album_artist, track, disc, year,
                duration, codec, artwork, lyrics) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [.text(folder + "/" + path), .text(folder), .text(path), .init(size), .real(modified), .text(title), .text(artist), .text(album),
                  .text(albumArtist), number(track), number(disc), number(year), duration.map { .real($0) } ?? .null, .text(codec),
                  .init(artwork), .init(lyrics)])
    }
}

/// A file's tags as AVFoundation reads them (ID3, iTunes, Vorbis comments, RIFF/AIFF), and what its name says when it
/// has none. (Yingxia `MusicLocalTags`, `MusicLocalLibrary.swift:533-625`, 65b207d.)
///
/// Linux limit: AVFoundation metadata reading does not exist on
/// Linux Swift, so the whole AVFoundation body is gated and the
/// fallback returns the filename guess with no embedded tags,
/// artwork flag from the folder's cover image only, and no
/// duration. On iOS the gated branches run exactly as Yingxia's.
enum MusicLocalTags {
    enum Field { case title, artist, album, albumArtist, track, disc, year, lyrics, artwork }

    /// The field an item holds, by its common key or by its own key in any format.
    /// (Yingxia `MusicLocalTags.field`, `MusicLocalLibrary.swift:538-566`, 65b207d.)
    static func field(commonKey: String?, identifier: String?) -> Field? {
        switch commonKey {
        case "title": return .title
        case "artist": return .artist
        case "albumName": return .album
        case "artwork": return .artwork
        default: break
        }
        guard let identifier else { return nil }
        // iTunes keys spell © as "%A9", a Latin-1 byte, which percent-decoding as UTF-8 refuses.
        let raw = (identifier.split(separator: "/", maxSplits: 1).last.map(String.init) ?? identifier).replacingOccurrences(of: "%A9", with: "©", options: .caseInsensitive)
        let key = (raw.removingPercentEncoding ?? raw).lowercased()
        switch key {
        case "tit2", "©nam", "title", "inam": return .title
        case "tpe1", "©art", "artist", "iart": return .artist
        case "talb", "©alb", "album", "iprd": return .album
        case "tpe2", "aart", "albumartist", "album artist", "album_artist": return .albumArtist
        case "trck", "trkn", "tracknumber", "track", "itrk": return .track
        case "tpos", "disk", "discnumber", "disc": return .disc
        case "tyer", "tdrc", "tdor", "©day", "date", "year", "icrd": return .year
        case "uslt", "©lyr", "lyrics", "unsyncedlyrics", "unsynced lyrics": return .lyrics
        case "apic", "covr", "metadata_block_picture", "pic": return .artwork
        default: return nil
        }
    }

    /// The first number in "3/12", "2021-05-01", "03".
    /// (Yingxia `MusicLocalTags.number`, `MusicLocalLibrary.swift:568-572`, 65b207d.)
    static func number(_ text: String?) -> Int? {
        guard let text, let range = text.range(of: #"\d+"#, options: .regularExpression) else { return nil }
        return Int(text[range]).flatMap { $0 > 0 ? $0 : nil }
    }

    static func read(_ file: MusicLocalFile, root: URL, covers: [String: String]) async -> MusicLocalEntry {
        let url = LocalFolders.place(file.path, in: root)
        let name = (file.path as NSString).lastPathComponent
        let directory = (file.path as NSString).deletingLastPathComponent
        let guess = MusicLocalNames.guess(fileName: name, folder: (directory as NSString).lastPathComponent)
        var entry = MusicLocalEntry(path: file.path, size: file.size, modified: file.modified, title: guess.title, artist: guess.artist ?? "",
                                    album: guess.album ?? "", albumArtist: "", track: guess.track, disc: nil, year: nil, duration: nil,
                                    codec: url.pathExtension.lowercased(), artwork: covers[directory] != nil, lyrics: false)
        #if canImport(AVFoundation)
        if file.downloaded {
            let asset = AVURLAsset(url: url)
            if let items = try? await asset.load(.metadata) {
                var tags: [Field: String] = [:]
                for item in items {
                    guard let field = field(commonKey: item.commonKey?.rawValue, identifier: item.identifier?.rawValue) else { continue }
                    switch field {
                    case .artwork: entry.artwork = true
                    case .lyrics: entry.lyrics = true
                    case .track where tags[.track] == nil:
                        if let data = try? await item.load(.dataValue), data.count >= 4, item.identifier?.rawValue.hasSuffix("trkn") == true {
                            tags[.track] = String(Int(data[data.startIndex + 2]) << 8 | Int(data[data.startIndex + 3]))
                        } else if let text = try? await item.load(.stringValue) { tags[.track] = text }
                        else if let number = try? await item.load(.numberValue) { tags[.track] = number.stringValue }
                    case .disc where tags[.disc] == nil:
                        if let data = try? await item.load(.dataValue), data.count >= 4, item.identifier?.rawValue.hasSuffix("disk") == true {
                            tags[.disc] = String(Int(data[data.startIndex + 2]) << 8 | Int(data[data.startIndex + 3]))
                        } else if let text = try? await item.load(.stringValue) { tags[.disc] = text }
                    default:
                        if tags[field] == nil, let text = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                            tags[field] = text
                        }
                    }
                }
                if let title = tags[.title] { entry.title = title }
                if let artist = tags[.artist] { entry.artist = artist }
                if let album = tags[.album] { entry.album = album }
                entry.albumArtist = tags[.albumArtist] ?? ""
                entry.track = number(tags[.track]) ?? entry.track
                entry.disc = number(tags[.disc])
                entry.year = number(tags[.year]).flatMap { $0 > 1000 ? $0 : nil }
            }
            if let duration = try? await asset.load(.duration), duration.seconds.isFinite, duration.seconds > 0 { entry.duration = duration.seconds }
        }
        #endif
        if entry.albumArtist.isEmpty { entry.albumArtist = entry.artist }
        return entry
    }

    static func lyrics(_ url: URL) async -> String? {
        #if canImport(AVFoundation)
        guard let items = try? await AVURLAsset(url: url).load(.metadata) else { return nil }
        for item in items where field(commonKey: item.commonKey?.rawValue, identifier: item.identifier?.rawValue) == .lyrics {
            if let text = try? await item.load(.stringValue), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        }
        return nil
        #else
        return nil
        #endif
    }

    static func artwork(_ url: URL) async -> Data? {
        #if canImport(AVFoundation)
        guard let items = try? await AVURLAsset(url: url).load(.metadata) else { return nil }
        for item in items where field(commonKey: item.commonKey?.rawValue, identifier: item.identifier?.rawValue) == .artwork {
            if let data = try? await item.load(.dataValue), !data.isEmpty { return data }
        }
        return nil
        #else
        return nil
        #endif
    }
}

/// A song's title, artist, album and number from its file name, for files without tags: "03. Title.mp3",
/// "Artist - Title.flac", in a folder named after the album.
/// (Yingxia `MusicLocalNames`, `MusicLocalLibrary.swift:632-651`, 65b207d.)
enum MusicLocalNames {
    struct Guess: Equatable { var title: String; var artist: String?; var album: String?; var track: Int? }

    private static let numbered = try! NSRegularExpression(pattern: #"^\s*(?:CD\s*\d+\s*[-_.]\s*)?(\d{1,3})(?:\s*[.\-_)、]\s*|\s+)"#, options: .caseInsensitive)

    static func guess(fileName: String, folder: String) -> Guess {
        var name = (fileName as NSString).deletingPathExtension.trimmingCharacters(in: .whitespaces)
        var track: Int?
        let whole = NSRange(name.startIndex..., in: name)
        if let match = numbered.firstMatch(in: name, range: whole), let digits = Range(match.range(at: 1), in: name), let end = Range(match.range, in: name),
           end.upperBound < name.endIndex {
            track = Int(name[digits])
            name = String(name[end.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        var artist: String?
        let parts = name.components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parts.count == 2 { artist = parts[0]; name = parts[1] }
        let album = folder.isEmpty || folder == "." ? nil : folder
        return Guess(title: name.isEmpty ? (fileName as NSString).deletingPathExtension : name, artist: artist, album: album, track: track)
    }
}
