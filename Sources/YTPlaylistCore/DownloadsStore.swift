import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if canImport(Combine)
import Combine
#endif

// MARK: - Downloads (Yingxia `MusicDownloads`, adapted —
// storage only, no playback)
//
// NOTE (1.0.9 rework): the full-port plan §3 says "downloads are
// NOT ported — the plugin only streams". The 1.0.9 rework reverses
// that for the model layer only: this store saves already-resolved
// audio to the plugin data directory's `Downloads` folder so the
// home page can offer a downloads entry and the player can play
// offline copies. It does not add any new download UI by itself,
// and it never guesses a sandbox path — the caller passes the
// directory in (the plugin layer passes its data directory).
//
// One downloaded track is one audio file plus one entry in the
// `downloads.json` index in the same directory. The index is the
// source of titles/artists/dates; files on disk without an index
// entry are still listed (title = file name, artist empty) so a
// hand-placed or orphaned file is not silently hidden. A missing
// file drops its index entry on `refresh()`.

/// One saved audio file.
public struct DownloadedTrack: Identifiable, Codable, Equatable, Sendable {
    /// The track id (`PlaylistTrack.videoId` / song id).
    public var id: String
    public var title: String
    public var artist: String
    /// The album the listing names, when it names one (sourced
    /// tracks only) — `PlaylistTrack.album`. Added 1.0.75 so the
    /// downloads row can show it in the subtitle, Yingxia
    /// `MusicTrackRow` (`App/MusicView.swift:497-498`).
    public var album: String?
    /// The cover image URL the listing carries —
    /// `PlaylistTrack.coverURLString`. Added 1.0.75 so the
    /// downloads row can draw the 48pt cover, Yingxia
    /// `MusicArtwork(url:size:)` (`App/MusicView.swift:491`).
    public var coverURLString: String?
    /// The playable file, relative to the song's folder — Yingxia
    /// `MusicDownload.media` (`Sources/TVCore/MusicDownloads.swift:31-33`):
    /// "The audio file, relative to the song's folder". An HLS song
    /// is a folder (`index.m3u8` + `parts/…`), so `media` is
    /// `"index.m3u8"` and `fileName` is the folder name; a single
    /// file download has no folder and `media` is nil. Added 1.0.79.
    public var media: String?
    public var fileName: String
    public var size: Int64
    public var date: Date
    public var duration: Double?

    public init(
        id: String,
        title: String,
        artist: String,
        fileName: String,
        size: Int64,
        date: Date,
        duration: Double? = nil,
        album: String? = nil,
        coverURLString: String? = nil,
        media: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.coverURLString = coverURLString
        self.media = media
        self.fileName = fileName
        self.size = size
        self.date = date
        self.duration = duration
    }

    /// The cover URL, when the listing carried one — same shape
    /// as `PlaylistTrack.coverURL`.
    public var coverURL: URL? {
        guard let coverURLString else { return nil }
        return URL(string: coverURLString)
    }

    /// Display artist, nil when the stored artist is blank (a
    /// download saved from a track the listing named no artist
    /// for stores "") — same rule as `PlaylistTrack.displayArtist`
    /// (1.0.12).
    public var displayArtist: String? {
        artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : artist
    }
}

/// The downloads index file (`downloads.json` in the directory).
private struct DownloadsIndex: Codable {
    var tracks: [DownloadedTrack]

    init(tracks: [DownloadedTrack] = []) {
        self.tracks = tracks
    }
}

/// An album or playlist downloaded as a whole: its songs in their
/// order, so Downloaded Songs can list it again. A song kept by
/// two of them is saved once — Yingxia `MusicDownloadedCollection`
/// (`Sources/TVCore/MusicDownloads.swift:37-41`, 36053c0), which
/// keeps the whole `MusicCollection` with it.
public struct DownloadedCollection: Identifiable, Codable, Hashable, Sendable {
    public var collection: MusicCollection
    public var trackIDs: [String]
    public var added: Date

    public var id: String { collection.id }

    public init(collection: MusicCollection, trackIDs: [String], added: Date = Date()) {
        self.collection = collection
        self.trackIDs = trackIDs
        self.added = added
    }
}

/// The downloaded-track store. On Apple platforms it is an
/// `ObservableObject` with a `@Published` track list (the plugin UI
/// observes it); on Linux (no Combine) it is a plain class with a
/// plain stored list, so `swift build` / `swift test` still pass.
/// Callers on Apple platforms should touch it from the main actor.
public final class DownloadsStore {
    /// Audio extensions recognised for orphan files on disk.
    public static let audioExtensions: Set<String> = [
        "m4a", "mp3", "flac", "wav", "aac", "ogg", "opus", "aiff",
    ]

    private static let indexFileName = "downloads.json"
    /// The collections file (`downloads-collections.json` in the
    /// same directory) — Yingxia `music-collections.json`
    /// (`Sources/TVCore/MusicDownloads.swift:335`).
    private static let collectionsFileName = "downloads-collections.json"

    /// The directory holding the audio files and the index.
    public let directory: URL
    private var indexURL: URL { directory.appendingPathComponent(Self.indexFileName) }
    private var collectionsURL: URL { directory.appendingPathComponent(Self.collectionsFileName) }

#if canImport(Combine)
    @Published public private(set) var tracks: [DownloadedTrack] = []
    /// Albums and playlists downloaded from their pages, most
    /// recent first — Yingxia `MusicDownloadLibrary.collections`
    /// (`Sources/TVCore/MusicDownloads.swift:54`).
    @Published public private(set) var collections: [DownloadedCollection] = []
#else
    public private(set) var tracks: [DownloadedTrack] = []
    public private(set) var collections: [DownloadedCollection] = []
#endif

    public var hasDownloads: Bool { !tracks.isEmpty }

    /// Storage used by the downloads against the rest of the
    /// device (1.0.82) — the inputs of Yingxia's `StorageCard`
    /// (`App/DownloadsView.swift:1249-1373`). Refreshed with the
    /// track list, so the card follows every save and delete.
    #if canImport(Combine)
    @Published public private(set) var storageUsage = DownloadStorageUsage(downloads: 0, capacity: nil, available: nil)
    #else
    public private(set) var storageUsage = DownloadStorageUsage(downloads: 0, capacity: nil, available: nil)
    #endif

    /// Create the directory (and the index, when missing) and read
    /// whatever is already there.
    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        collections = loadCollections()
        refresh()
        // (1.0.88) One-time self-check at startup: a cached
        // single file whose content is playlist text / an error
        // page / empty is not audio — it was saved by the
        // pre-1.0.88 URL-string classification (see
        // `pruneDeadFiles`). Runs once per store lifetime, on
        // the files already here — including songs cached under
        // 1.0.87, not only older versions — so they can neither
        // fake-play nor be exported as audio after the upgrade.
        prunedDeadFiles = pruneDeadFiles()
    }

    /// Songs the startup self-check removed (1.0.88) — the
    /// caller can log them. Empty when nothing was dead.
    public private(set) var prunedDeadFiles: [DownloadedTrack] = []

    /// Re-read the directory: index entries whose file is gone are
    /// dropped (and the index rewritten); audio files with no index
    /// entry are listed as orphans. Newest first.
    public func refresh() {
        let indexed = loadIndex().tracks
        let onDisk = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
        let onDiskNames = Set(onDisk.map { $0.lastPathComponent })
        var kept: [DownloadedTrack] = []
        for var entry in indexed where onDiskNames.contains(entry.fileName) {
            // (1.0.79) An HLS entry is a folder: the song is there
            // only when its playlist is — Yingxia `hasMedia`
            // (`MusicDownloads.swift:635-641`) checks the media
            // file itself, not the folder. Its size is the whole
            // folder (playlist + parts).
            if let media = entry.media {
                let mediaURL = directory.appendingPathComponent(entry.fileName).appendingPathComponent(media)
                guard FileManager.default.fileExists(atPath: mediaURL.path) else { continue }
                entry.size = directorySize(of: directory.appendingPathComponent(entry.fileName))
            } else if let size = fileSize(of: directory.appendingPathComponent(entry.fileName)) {
                entry.size = size
            }
            kept.append(entry)
        }
        let keptNames = Set(kept.map { $0.fileName })
        for url in onDisk where !keptNames.contains(url.lastPathComponent) {
            // (1.0.79) A song folder is a directory, never an
            // orphan audio file — an HLS folder's name has no audio
            // extension anyway, but a track id ending in one (say
            // `.mp3`) would otherwise list the whole folder as a
            // file. Directories are skipped outright.
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey])
            guard values?.isDirectory != true else { continue }
            let ext = url.pathExtension.lowercased()
            guard Self.audioExtensions.contains(ext), url.lastPathComponent != Self.indexFileName else { continue }
            kept.append(DownloadedTrack(
                id: url.deletingPathExtension().lastPathComponent,
                title: url.deletingPathExtension().lastPathComponent,
                artist: "",
                fileName: url.lastPathComponent,
                size: Int64(values?.fileSize ?? 0),
                date: values?.contentModificationDate ?? Date(),
                duration: nil
            ))
        }
        kept.sort { $0.date > $1.date }
        let keptNamesOnly = Set(kept.map { $0.fileName })
        if keptNamesOnly != Set(indexed.map { $0.fileName }) {
            // An index entry lost its file: rewrite the index
            // without it (orphans are listed, never indexed).
            try? saveIndex(DownloadsIndex(tracks: kept.filter { indexed.map({ $0.fileName }).contains($0.fileName) }))
        }
        // (1.0.82) The storage card reads from here.
        storageUsage = DownloadStorageUsage.measure(downloadsDirectory: directory)
        // A collection keeps the songs it was downloaded with:
        // drop the ids whose file is gone — Yingxia `load()`
        // (`Sources/TVCore/MusicDownloads.swift:367-372`) — but
        // only ids the index knew: an id never indexed may still
        // be on its way in the queue, and the store cannot tell
        // those apart from a gone file, so they stay. "Gone" is
        // judged by `kept`, not by the folder name being on disk:
        // an HLS entry whose folder is there but whose playlist
        // is gone was already dropped above.
        let keptIDs = Set(kept.map(\.id))
        let droppedIDs = Set(indexed.filter { !keptIDs.contains($0.id) }.map(\.id))
        pruneCollections(dropping: droppedIDs)
        tracks = kept
    }

    /// Download `url`'s data and save it as this track's file.
    /// The file name is the sanitized track id plus `fileExtension`
    /// when the caller knows it (the download response's MIME type,
    /// 1.0.71), else the extension taken from the URL, or `.m4a`
    /// when the URL has none or a non-audio one. The list is
    /// refreshed before returning.
    public func save(track: PlaylistTrack, from url: URL, fileExtension: String? = nil) async throws -> DownloadedTrack {
        let data: Data
        if url.isFileURL {
            data = try Data(contentsOf: url)
        } else {
            let (fetched, _) = try await URLSession.shared.fetchData(for: URLRequest(url: url))
            data = fetched
        }
        let fileName = Self.fileName(for: track.videoId, sourceURL: url, fileExtension: fileExtension)
        let fileURL = directory.appendingPathComponent(fileName)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        let saved = DownloadedTrack(
            id: track.videoId,
            title: track.title,
            artist: track.artist ?? "",
            fileName: fileName,
            size: Int64(data.count),
            date: Date(),
            duration: track.durationSeconds,
            album: track.album,
            coverURLString: track.coverURLString
        )
        var index = loadIndex()
        index.tracks.removeAll { $0.fileName == fileName || $0.id == saved.id }
        index.tracks.append(saved)
        try saveIndex(index)
        refresh()
        return saved
    }

    /// Adopt an HLS song's folder into the index (1.0.79): the
    /// transfer already wrote `index.m3u8` + `parts/…` into
    /// `folder`, so this only records it — Yingxia `finish`
    /// (`Sources/TVCore/MusicDownloads.swift:419-435`) sets `media`
    /// to the playable path inside the folder and `size` to the
    /// folder's allocated size. `fileName` is the folder name, so
    /// `fileURL(for:)` + `media` reads the playlist back. The
    /// folder is already on disk; nothing is copied. The list is
    /// refreshed before returning.
    public func saveHLS(track: PlaylistTrack, folder: URL, media: String) throws -> DownloadedTrack {
        let fileName = folder.lastPathComponent
        let saved = DownloadedTrack(
            id: track.videoId,
            title: track.title,
            artist: track.artist ?? "",
            fileName: fileName,
            size: directorySize(of: folder),
            date: Date(),
            duration: track.durationSeconds,
            album: track.album,
            coverURLString: track.coverURLString,
            media: media
        )
        var index = loadIndex()
        index.tracks.removeAll { $0.fileName == fileName || $0.id == saved.id }
        index.tracks.append(saved)
        try saveIndex(index)
        refresh()
        return saved
    }

    /// Delete a downloaded track's file and its index entry.
    /// A file that is already gone is not an error. Its
    /// collections drop the song, and go once none of their
    /// songs is left — Yingxia `MusicDownloadLibrary.remove(_:)`
    /// (`Sources/TVCore/MusicDownloads.swift:141-148`).
    public func delete(_ track: DownloadedTrack) throws {
        // (1.0.79) An HLS song is a folder: removing it means the
        // whole folder, not just the playlist inside it —
        // `fileURL(for:)` is the playlist for those entries.
        let removal = track.media == nil
            ? fileURL(for: track)
            : directory.appendingPathComponent(track.fileName)
        if FileManager.default.fileExists(atPath: removal.path) {
            try FileManager.default.removeItem(at: removal)
        }
        var index = loadIndex()
        index.tracks.removeAll { $0.fileName == track.fileName || $0.id == track.id }
        try saveIndex(index)
        pruneCollections(dropping: [track.id])
        // (1.0.81) A cover no saved song shows anymore goes too —
        // Yingxia `MusicDownloadLibrary.remove(_:)`
        // (`MusicDownloads.swift:129-138`): keep the covers the
        // remaining songs still show, delete the rest.
        if let coverURLString = track.coverURLString,
           let coverURL = URL(string: coverURLString) {
            let stillShown = Set(index.tracks.compactMap(\.coverURLString))
            if !stillShown.contains(coverURLString) {
                try? FileManager.default.removeItem(at: artworkFile(for: coverURL))
            }
        }
        refresh()
    }

    /// The audio file for a downloaded track — Yingxia
    /// `MusicDownloadLibrary.file(for:)`
    /// (`Sources/TVCore/MusicDownloads.swift:553-561`): `folder(id)`
    /// + `media`, only when the item is completed and the file
    /// exists (the existence check lives in `localFileURL`). An
    /// HLS song's file is its playlist inside its folder; a
    /// single-file download's file is the file itself.
    public func fileURL(for track: DownloadedTrack) -> URL {
        let base = directory.appendingPathComponent(track.fileName)
        guard let media = track.media else { return base }
        return base.appendingPathComponent(media)
    }

    /// The saved file for a track, when it is on this device (1.0.77)
    /// — the player's local-play check. Yingxia
    /// `MusicDownloadLibrary.localSelection(for:)`
    /// (`Sources/TVCore/MusicDownloads.swift:299-306`): the item
    /// must be completed and the file must exist; a missing file
    /// plays from the network again (`forgetMissing`, :157-162).
    /// Nil when the track was never saved, or its file is gone.
    ///
    /// (1.0.88) A saved single file is also probed before it is
    /// mounted: a file whose content is playlist text / an error
    /// page / empty is refused here (nil), so the player falls
    /// through to the network instead of fake-playing a dead
    /// file. Yingxia's `localSelection` never mounts a dead file
    /// either — it requires the download's recorded `candidate`
    /// AND `probe` (`:301`), and a probe is only recorded for
    /// media that sniffed as audio (`MusicDownloads.swift:247`).
    /// Only single files are probed: an HLS entry's media IS a
    /// playlist by design. A file the probe cannot place
    /// (`.unknown` binary) still mounts — the local branch's
    /// watchdog / status KVO fails it loudly if it really is
    /// dead, and the startup self-check never deletes it.
    public func localFileURL(for track: PlaylistTrack) -> URL? {
        guard let saved = tracks.first(where: { $0.id == track.videoId }) else { return nil }
        let url = fileURL(for: saved)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if saved.media == nil, !Self.isPlayableSavedFile(at: url) { return nil }
        return url
    }

    /// Whether a saved single file may be mounted for local
    /// playback (1.0.88): read the first 16 KB and classify the
    /// content (`MusicProber.classifySavedFileHead`). Known audio
    /// and unplaceable binary mount; playlist text, error pages
    /// and empty files do not. A missing or unreadable file does
    /// not mount either — the caller falls through to the
    /// network, as for a missing file.
    public static func isPlayableSavedFile(at url: URL) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: url.path) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: MusicProber.probeBytes)) ?? Data()
        switch MusicProber.classifySavedFileHead(head) {
        case .audio, .unknown: return true
        case .playlist, .notMedia: return false
        }
    }

    /// Delete every cached single file whose content is not
    /// audio (1.0.88) — the startup self-check, run once from
    /// `init`. A file saved as playlist text / an error page /
    /// empty by the pre-1.0.88 URL-string classification is
    /// removed with its index entry, so it can neither
    /// fake-play nor be exported as audio after the upgrade;
    /// the song itself is still in the user's playlists and
    /// search, and re-downloading it now caches real audio.
    /// Only positive evidence deletes: `.unknown` binary is
    /// kept, and HLS entries (`media != nil`) are never probed
    /// — their media IS a playlist. The lyric sidecar and the
    /// shared cover are left alone, as `delete(_:)` leaves the
    /// lyric: a re-download re-fetches the lyric, and a cover
    /// another song still shows must stay. Returns the removed
    /// entries, so the caller can log them; empty when nothing
    /// was dead.
    @discardableResult
    public func pruneDeadFiles() -> [DownloadedTrack] {
        var removed: [DownloadedTrack] = []
        var index = loadIndex()
        for track in tracks where track.media == nil {
            let url = fileURL(for: track)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            guard !Self.isPlayableSavedFile(at: url) else { continue }
            try? FileManager.default.removeItem(at: url)
            index.tracks.removeAll { $0.fileName == track.fileName || $0.id == track.id }
            removed.append(track)
        }
        if !removed.isEmpty {
            try? saveIndex(index)
            pruneCollections(dropping: Set(removed.map(\.id)))
            refresh()
        }
        return removed
    }

    // MARK: - Lyrics and cover saved with the song (1.0.81)

    /// The lyric file name inside a song's folder — Yingxia
    /// `MusicDownloads.swift:224-225`: the finished download
    /// writes the fetched lyric, JSON-encoded, to
    /// `folder/lyrics.json`.
    public static let lyricsFileName = "lyrics.json"
    /// The shared cover directory inside the downloads
    /// directory — Yingxia `MusicDownloadLibrary.artworkFile`
    /// (`MusicDownloads.swift:333-336`) keeps covers under the
    /// library root's `Artwork` folder, not inside a song's
    /// folder, so songs of one album share one file.
    public static let artworkDirectoryName = "Artwork"

    /// Where a saved song's lyric lives. An HLS song is a folder,
    /// so its lyric is `folder/lyrics.json`, exactly Yingxia's
    /// path; a single-file download has no folder, so its lyric
    /// is the sidecar `<stem>.lyrics.json` beside the audio file
    /// in the same directory (the flat-layout analogue of
    /// `folder/lyrics.json` — the file name and the JSON shape
    /// are Yingxia's, only the folder is flattened away).
    public func lyricsURL(for track: DownloadedTrack) -> URL {
        if track.media != nil {
            return directory.appendingPathComponent(track.fileName)
                .appendingPathComponent(Self.lyricsFileName)
        }
        let stem = URL(fileURLWithPath: track.fileName).deletingPathExtension().lastPathComponent
        return directory.appendingPathComponent(stem + ".lyrics.json")
    }

    /// The lyric saved with a song, if it had any — Yingxia
    /// `MusicDownloadLibrary.lyrics(for:)`
    /// (`MusicDownloads.swift:325-328`): read `lyrics.json` from
    /// the song's folder and decode it. A song cached before
    /// 1.0.81 has no file and reads nil — old caches are kept,
    /// never forced to re-download.
    public func lyrics(for track: DownloadedTrack) -> Lyrics? {
        guard let data = try? Data(contentsOf: lyricsURL(for: track)) else { return nil }
        return try? JSONDecoder().decode(Lyrics.self, from: data)
    }

    /// The lyric saved with a track, by its id — nil when the
    /// track was never saved, or its lyric file is gone.
    public func lyrics(for track: PlaylistTrack) -> Lyrics? {
        guard let saved = tracks.first(where: { $0.id == track.videoId }) else { return nil }
        return lyrics(for: saved)
    }

    /// Write a lyric beside its song. A failure only logs — the
    /// song is saved without it, exactly Yingxia's "Lyrics and
    /// the cover are extras" (`MusicDownloads.swift:222`).
    public func saveLyrics(_ lyrics: Lyrics, for track: DownloadedTrack) {
        guard let data = try? JSONEncoder().encode(lyrics) else { return }
        let url = lyricsURL(for: track)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// Where a saved song's cover is kept, by its address —
    /// Yingxia `MusicDownloadLibrary.artworkFile`
    /// (`MusicDownloads.swift:333-336`): the shared `Artwork`
    /// folder under the library root, named by the first 16
    /// bytes of the address's SHA-256 as hex, with no extension.
    /// Songs of one album share it.
    public static func artworkFile(for coverURL: URL, in directory: URL) -> URL {
        let digest = SHA256.hex(Data(coverURL.absoluteString.utf8)).prefix(32)
        return directory.appendingPathComponent(artworkDirectoryName)
            .appendingPathComponent(String(digest))
    }

    /// Where a saved song's cover is kept, in this store.
    public func artworkFile(for coverURL: URL) -> URL {
        Self.artworkFile(for: coverURL, in: directory)
    }

    /// Save a cover beside the songs, unless it is already there
    /// — Yingxia `saveArtwork` (`MusicDownloads.swift:340-346`):
    /// skip when the file exists, write atomically. A failure
    /// only logs — the song is saved without it.
    public func saveArtwork(_ data: Data, for coverURL: URL) {
        let file = artworkFile(for: coverURL)
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// The saved cover file for a cover address, when it is on
    /// this device — the artwork loader's first look, before the
    /// network (Yingxia `PosterLoader`,
    /// `App/GlassKit.swift:1471`).
    public func localArtworkURL(forCoverURL coverURL: URL?) -> URL? {
        guard let coverURL else { return nil }
        let file = artworkFile(for: coverURL)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// The saved cover file for a downloaded track, when it is
    /// on this device.
    public func localArtworkURL(for track: DownloadedTrack) -> URL? {
        localArtworkURL(forCoverURL: track.coverURL)
    }

    /// The saved cover file for a track, when it is on this
    /// device.
    public func localArtworkURL(for track: PlaylistTrack) -> URL? {
        localArtworkURL(forCoverURL: track.coverURL)
    }

    /// The downloaded album/playlist with this id, if any —
    /// Yingxia `MusicDownloadLibrary.collection(id:)`
    /// (`Sources/TVCore/MusicDownloads.swift:94`).
    public func collection(id: String) -> DownloadedCollection? {
        collections.first { $0.id == id }
    }

    /// Records an album/playlist downloaded from its page —
    /// Yingxia `MusicDownloadLibrary.download(_:from:)`
    /// (`Sources/TVCore/MusicDownloads.swift:106-110`): the old
    /// record for the same collection is replaced and the new
    /// one goes first, most recent first. The songs themselves
    /// are queued by the caller; this only remembers the
    /// collection they belong to.
    public func recordCollection(_ collection: MusicCollection, trackIDs: [String]) {
        collections.removeAll { $0.id == collection.id }
        collections.insert(DownloadedCollection(collection: collection, trackIDs: trackIDs), at: 0)
        try? saveCollections(collections)
    }

    /// Removes an album/playlist record and returns its songs
    /// that no other downloaded collection keeps — Yingxia
    /// `MusicDownloadLibrary.remove(collection:)`
    /// (`Sources/TVCore/MusicDownloads.swift:150-156`). The
    /// caller deletes those songs' files (and cancels their
    /// transfers); shared songs stay.
    public func removeCollection(id: String) -> [String] {
        guard let entry = collection(id: id) else { return [] }
        collections.removeAll { $0.id == id }
        try? saveCollections(collections)
        let shared = Set(collections.flatMap(\.trackIDs))
        return entry.trackIDs.filter { !shared.contains($0) }
    }

    /// Drops ids from every collection record and drops records
    /// left empty — Yingxia `MusicDownloadLibrary.remove(_:)`
    /// (`Sources/TVCore/MusicDownloads.swift:141-148`): an album
    /// or playlist goes once none of its songs is left.
    private func pruneCollections(dropping ids: Set<String>) {
        guard !ids.isEmpty else { return }
        let before = collections
        collections = collections.compactMap { entry in
            var entry = entry
            entry.trackIDs.removeAll { ids.contains($0) }
            return entry.trackIDs.isEmpty ? nil : entry
        }
        if collections != before { try? saveCollections(collections) }
    }

    /// The file name a track id + source URL maps to: the id with
    /// every non-filename character replaced by `_`, plus the URL's
    /// extension (or `.m4a`). Pure, covered by tests.
    ///
    /// (1.0.71) The extension is `fileExtension` when the caller
    /// knows it (the download response's MIME type); otherwise it
    /// is the URL's extension — but only when it is an audio
    /// extension. A download temp file is `CFNetworkDownload_*.tmp`
    /// and its `.tmp` used to be kept verbatim, so every cached
    /// file was `<id>.tmp` and the share sheet could not tell its
    /// type (Jack 2026-12-09 09:32 HST: export opens a blank page).
    /// A non-audio extension is treated as no extension.
    public static func fileName(for trackID: String, sourceURL: URL, fileExtension: String? = nil) -> String {
        let safe = trackID.map { ch -> Character in
            if ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == "." { return ch }
            return "_"
        }
        let base = String(safe)
        let stemmed = base.trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        let stem = stemmed.isEmpty ? "track" : stemmed
        let ext: String
        if let fileExtension, Self.audioExtensions.contains(fileExtension.lowercased()) {
            ext = fileExtension.lowercased()
        } else {
            let raw = sourceURL.pathExtension.lowercased()
            ext = (raw.isEmpty || !Self.audioExtensions.contains(raw)) ? "m4a" : raw
        }
        return stem + "." + ext
    }

    /// The audio extension a download response's MIME type stands
    /// for (1.0.71): `download()` keeps the `URLResponse` it used
    /// to throw away and asks here, instead of letting `fileName`
    /// guess from the temp file's URL. `nil` when the type is
    /// unknown or not audio — the caller then falls back to the
    /// URL extension / `.m4a`. Parameters (`; codecs=…`) are
    /// stripped before matching.
    public static func fileExtension(forMimeType mimeType: String?) -> String? {
        guard let mimeType else { return nil }
        let type = mimeType.split(separator: ";").first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
        switch type {
        case "audio/mp4", "audio/m4a", "audio/x-m4a": return "m4a"
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/x-wav", "audio/wav", "audio/wave": return "wav"
        case "audio/aac": return "aac"
        case "audio/ogg": return "ogg"
        case "audio/opus": return "opus"
        case "audio/aiff", "audio/x-aiff": return "aiff"
        default: return nil
        }
    }

    /// A title as a file name everywhere the file may be copied to,
    /// Yingxia `CachedExport.name` (`CachedExport.swift:62-74`): no
    /// separators, Finder's hidden colon, or the characters SMB and
    /// Windows refuse; long titles are cut short so the whole path
    /// stays under the system limit. Empty stays empty — the caller
    /// substitutes its own fallback.
    public static func exportSafeName(_ text: String) -> String {
        var value = text
        for character in ["/", "\\", ":", "?", "%", "*", "|", "\"", "<", ">"] {
            value = value.replacingOccurrences(of: character, with: " ")
        }
        value = value.components(separatedBy: .controlCharacters).joined(separator: " ")
        while value.contains("  ") { value = value.replacingOccurrences(of: "  ", with: " ") }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasPrefix(".") { value.removeFirst() }
        while value.hasSuffix(".") { value.removeLast() }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(value.prefix(120)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A cached song's export file name, Yingxia `CachedExport.songs`
    /// (`CachedExport.swift:46-55`): the song title made file-safe,
    /// plus the saved file's own audio extension — `.m4a` when the
    /// stored name has none (an old `.tmp` cache, whose content type
    /// was never recorded, exports as `.m4a`, the same fallback
    /// Yingxia uses when a file has no extension). An HLS song is a
    /// playlist beside its segments, so it exports as one ZIP —
    /// Yingxia `CachedExport.videos` (`:43-51`): a playlist source
    /// is the folder, suffix `"zip"`, `archive: true`.
    public func exportFileName(for track: DownloadedTrack, untitled: String = "Offline Cache") -> String {
        let name = Self.exportSafeName(track.title)
        let base = name.isEmpty ? untitled : name
        if track.media != nil { return base + ".zip" }
        let stored = URL(fileURLWithPath: track.fileName).pathExtension.lowercased()
        let suffix = Self.audioExtensions.contains(stored) ? stored : "m4a"
        return base + "." + suffix
    }

    /// Copy a cached song into a fresh temporary folder under its
    /// export name, for a share sheet to read — Yingxia
    /// `CachedExportWriter.prepare` (`CachedExport.swift:110-131`):
    /// the share sheet gets the copy, never the cache file itself,
    /// so an old `<id>.tmp` cache still exports under a
    /// correctly-named audio file. The copy is a hard link first
    /// (`materialize`, `CachedExport.swift:155-161`) and a real copy
    /// when the link fails; the caller owns the folder through
    /// `PreparedExport.cleanup()`.
    ///
    /// (1.0.81) Lyrics and cover in an export: Yingxia's song
    /// export is the audio file only — `CachedExport.songs`
    /// (`CachedExport.swift:46-55`) never bundles the lyric or
    /// the cover, so a single-file song still exports as one
    /// audio file. An HLS song exports as one ZIP of its whole
    /// folder (`videos`, `:43-51`), so a `lyrics.json` saved in
    /// the folder rides along in the ZIP on its own; the cover
    /// lives in the shared `Artwork` folder outside it and does
    /// not — Yingxia's archive packs the folder as it is.
    ///
    /// Completed-only guard, Yingxia `exportAction`
    /// (`App/MusicDownloadsView.swift:166-172`): only a finished
    /// file exports. Aloha's list holds finished files only (there
    /// is no in-progress download model), so the guard here is the
    /// file still being on disk — a missing file throws instead of
    /// handing the share sheet a dead URL.
    public func prepareExport(for track: DownloadedTrack, untitled: String = "Offline Cache") throws -> PreparedExport {
        let source = fileURL(for: track)
        guard FileManager.default.fileExists(atPath: source.path) else { throw ExportError.fileMissing }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Aloha Export \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let target = folder.appendingPathComponent(exportFileName(for: track, untitled: untitled))
            // (1.0.79) An HLS song exports as one ZIP of its folder
            // — Yingxia `CachedExportWriter.archive`
            // (`CachedExport.swift:264-284`): the playlist and its
            // relative segment paths survive the trip. `source` is
            // the playlist inside the folder; the folder itself is
            // `directory/fileName`.
            if track.media != nil {
                try ZipArchive.writeZip(
                    folder: directory.appendingPathComponent(track.fileName), to: target)
                return PreparedExport(url: target, folder: folder)
            }
            do {
                try FileManager.default.linkItem(at: source, to: target)
            } catch {
                try FileManager.default.copyItem(at: source, to: target)
            }
            return PreparedExport(url: target, folder: folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private func fileSize(of url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize else { return nil }
        return Int64(size)
    }

    /// The bytes in a folder, recursively — an HLS song's size is
    /// its playlist plus its parts (Yingxia `finish` sets `size =
    /// DownloadLibrary.allocatedSize(folder)`,
    /// `MusicDownloads.swift:419-435`). A missing folder is 0.
    private func directorySize(of url: URL) -> Int64 {
        DownloadStorageUsage.directorySize(of: url)
    }

    private func loadIndex() -> DownloadsIndex {
        guard let data = try? Data(contentsOf: indexURL) else { return DownloadsIndex() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let index = try? decoder.decode(DownloadsIndex.self, from: data) else {
            return DownloadsIndex()
        }
        return index
    }

    private func saveIndex(_ index: DownloadsIndex) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(index)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: indexURL, options: .atomic)
    }

    private func loadCollections() -> [DownloadedCollection] {
        guard let data = try? Data(contentsOf: collectionsURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([DownloadedCollection].self, from: data) else {
            return []
        }
        return decoded
    }

    private func saveCollections(_ collections: [DownloadedCollection]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(collections)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: collectionsURL, options: .atomic)
    }
}

/// A cached song prepared for a share sheet, in a folder of its own
/// that is removed once the sheet has gone — Yingxia
/// `PreparedCachedExport` (`CachedExport.swift:81-96`).
public struct PreparedExport: Identifiable, Sendable {
    public let id = UUID()
    public let url: URL
    private let folder: URL?

    public init(url: URL, folder: URL?) {
        self.url = url
        self.folder = folder
    }

    public func cleanup() {
        guard let folder else { return }
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Why an export cannot be prepared.
public enum ExportError: Error {
    /// The cached file is no longer on disk.
    case fileMissing
}

#if canImport(Combine)
extension DownloadsStore: ObservableObject {}
#endif
