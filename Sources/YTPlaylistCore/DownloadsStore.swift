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
// source of titles/artists/dates — Yingxia `load()`
// (`Sources/TVCore/MusicDownloads.swift:341-372`) reads the
// index only, and files on disk without an index entry are
// ignored (1.0.90: the old orphan listing — title = file name,
// artist empty — had no Yingxia source and is gone). A missing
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
    /// What the download resolved as — Yingxia
    /// `MusicDownload.candidate`
    /// (`Sources/TVCore/MusicDownloads.swift:15`): the winning
    /// route's platform, song id and provider, recorded at
    /// download time (`resolve`, `:247`). Nil for entries saved
    /// before 1.0.90, which record no candidate.
    public var candidate: DownloadCandidate?
    /// What the downloaded bytes are — Yingxia
    /// `MusicDownload.probe` (`:18`), recorded at download time
    /// with the candidate. Nil for entries saved before 1.0.90.
    public var probe: DownloadProbe?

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
        media: String? = nil,
        candidate: DownloadCandidate? = nil,
        probe: DownloadProbe? = nil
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
        self.candidate = candidate
        self.probe = probe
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

/// What a download resolved as — Yingxia `MusicCandidate`
/// (`Sources/TVCore/MusicModels.swift:192-202`, 36053c0): the
/// platform the winning route resolved on, its song id, and
/// the provider that answered. Recorded at download time
/// (`MusicDownloads.resolve`, `MusicDownloads.swift:247`) and
/// checked at playback (`localSelection`, `:299-306`).
/// `platform` is nil for a YouTube/Spotify direct download:
/// Yingxia's candidate always carries a platform, but
/// `MusicPlatform` has no youtube case (qq/netease/migu/kuwo/
/// ext only), so the direct branch records no platform — the
/// provider string (`"youtube"`) names it instead. The
/// provider is the route's id (`MusicRoutes.Route.provider`),
/// the same string the subscription order and the Channels
/// sheet use.
public struct DownloadCandidate: Codable, Equatable, Hashable, Sendable {
    public var platform: MusicPlatform?
    public var songID: String
    public var provider: String

    public init(platform: MusicPlatform?, songID: String, provider: String) {
        self.platform = platform
        self.songID = songID
        self.provider = provider
    }
}

/// What probing the downloaded bytes established — Yingxia
/// `MusicProbeResult` (`Sources/TVCore/MusicModels.swift:154-169`,
/// 36053c0): the format, the byte length and when it was
/// probed. (1.0.104) The full record is kept when the download
/// path had a probe: codec, sample rate, bit depth, bitrate,
/// duration, completeness and evidence, from the resolver's
/// `MusicProbeResult` at download time. Older entries (and
/// entries whose download had no probe) carry only the
/// container from the head sniff, and those fields stay nil;
/// the synthesized `decodeIfPresent` reads them back.
public struct DownloadProbe: Codable, Equatable, Hashable, Sendable {
    /// The audio container the head sniff placed, nil when the
    /// head matched no known container.
    public var container: AudioContainer?
    /// True for an HLS song: the media is a playlist, not a
    /// file, so there is no container to sniff.
    public var isHLS: Bool
    /// Bytes in the whole file, when known (the finished
    /// file's size; nil for HLS, whose size is a folder).
    public var byteLength: Int64?
    public var probedAt: Date
    /// The codec the resolver's probe read, when the download
    /// path had one (1.0.104).
    public var codec: MusicOwnCodec?
    /// Hz, from the resolver's probe.
    public var sampleRate: Int?
    public var bitDepth: Int?
    /// kbps, from the resolver's probe.
    public var bitrate: Int?
    /// Seconds, from the resolver's probe.
    public var duration: Double?
    public var completeness: MusicCompleteness?
    public var evidence: Set<MusicProbeResult.Evidence>?

    public init(container: AudioContainer?, isHLS: Bool, byteLength: Int64? = nil, probedAt: Date = Date(),
                codec: MusicOwnCodec? = nil, sampleRate: Int? = nil, bitDepth: Int? = nil, bitrate: Int? = nil,
                duration: Double? = nil, completeness: MusicCompleteness? = nil,
                evidence: Set<MusicProbeResult.Evidence>? = nil) {
        self.container = container
        self.isHLS = isHLS
        self.byteLength = byteLength
        self.probedAt = probedAt
        self.codec = codec
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.bitrate = bitrate
        self.duration = duration
        self.completeness = completeness
        self.evidence = evidence
    }

    /// Record a resolver probe alongside the head sniff: the
    /// container still comes from the sniff (the probe's codec
    /// alone does not name the container), the rest from the
    /// probe. (1.0.104, wave 2, G18.)
    public init(probe: MusicProbeResult, container: AudioContainer?, isHLS: Bool, byteLength: Int64? = nil) {
        self.container = container
        self.isHLS = isHLS
        self.byteLength = byteLength
        self.probedAt = probe.probedAt
        self.codec = probe.format.codec
        self.sampleRate = probe.format.sampleRate
        self.bitDepth = probe.format.bitDepth
        self.bitrate = probe.format.bitrate
        self.duration = probe.duration
        self.completeness = probe.completeness
        self.evidence = probe.evidence
    }

    /// The codec the container alone implies, when no probe
    /// recorded one: MP4 can hold ALAC or AAC, so it says
    /// unknown rather than guessing.
    public var containerCodec: MusicOwnCodec? {
        switch container {
        case .mp3: return .mp3
        case .flac: return .flac
        case .wav: return .wav
        case .aac: return .aac
        case .ogg: return .vorbis
        case .mp4, nil: return nil
        }
    }

    /// Whether the recorded probe says lossless: the probe's
    /// codec first, else the container's implied codec.
    public var isLossless: Bool {
        (codec ?? containerCodec)?.isLossless ?? false
    }

    /// The full probe record, when the download recorded
    /// enough to rebuild one: the stored codec, else the
    /// container's implied codec. Nil when neither names a
    /// codec (an unplaced head with no resolver probe).
    public func probeResult() -> MusicProbeResult? {
        guard let codec = codec ?? containerCodec else { return nil }
        return MusicProbeResult(
            format: MusicAudioFormat(codec: codec, sampleRate: sampleRate, bitDepth: bitDepth, bitrate: bitrate),
            duration: duration,
            byteLength: byteLength.map(Int.init),
            completeness: completeness ?? .unknown,
            evidence: evidence ?? [],
            probedAt: probedAt)
    }

    /// Whether the recorded probe lets the song mount for
    /// local play — Yingxia `localSelection`
    /// (`MusicDownloads.swift:299-306`) requires a probe; a
    /// probe that placed nothing (and is not HLS) is a dead
    /// recording, not a playable one.
    public var isPlayable: Bool { isHLS || container != nil }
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
    /// Audio extensions recognised when naming a file
    /// (`fileName`): a URL extension outside this set is not
    /// an audio extension. (1.0.90: the set no longer lists
    /// orphan files on disk — see `refresh()`.)
    public static let audioExtensions: Set<String> = [
        "m4a", "mp3", "flac", "wav", "aac", "ogg", "opus", "aiff",
    ]

    /// Container extensions a sniffed download can be saved under
    /// — Yingxia's known list in `fileExtension(url:mime:head:)`
    /// (`Sources/TVCore/DownloadTransfer.swift:481-482`), the
    /// video-inclusive list kept whole so a video extension is
    /// never renamed by accident. Together with
    /// `audioExtensions` this is every extension a stored file
    /// can carry (1.0.100): the stored name keeps them, and the
    /// export keeps the stored name.
    public static let containerExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "webm", "flv", "avi", "ts",
        "iso", "f4v", "wmv", "asf", "rm", "rmvb", "mpg", "mpeg",
        "vob", "divx", "xvid",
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
    }

    /// Re-read the directory: index entries whose file is gone are
    /// dropped (and the index rewritten); files on disk with no
    /// index entry are ignored — Yingxia `load()`
    /// (`Sources/TVCore/MusicDownloads.swift:341-372`) reads the
    /// index only. Newest first.
    public func refresh() {
        let indexed = loadIndex().tracks
        let onDisk = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
        let onDiskNames = Set(onDisk.map { $0.lastPathComponent })
        var kept: [DownloadedTrack] = []
        for var entry in indexed where onDiskNames.contains(entry.fileName) {
            // (1.0.79) An HLS entry is a folder: the song is there
            // only when its playlist is — Yingxia `hasMedia`
            // (`MusicDownloads.swift:336-339`) checks the media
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
        kept.sort { $0.date > $1.date }
        if kept.count != indexed.count {
            // An index entry lost its file: rewrite the index
            // without it.
            try? saveIndex(DownloadsIndex(tracks: kept))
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
    /// when the caller knows it (1.0.90: the content-sniffed
    /// extension — `fileExtension(url:mime:head:)`, Yingxia
    /// `Transfer.fileExtension`, `DownloadTransfer.swift:468-496`
    /// — never the MIME alone), else the extension taken from the
    /// URL, or `.m4a` when the URL has none or a non-audio one.
    /// The download's recorded candidate+probe ride along when
    /// the caller has them (Yingxia `resolve`,
    /// `MusicDownloads.swift:247`): without them the song plays
    /// from the network, never from its file (`localFileURL`).
    /// The list is refreshed before returning.
    public func save(track: PlaylistTrack, from url: URL, fileExtension: String? = nil,
                     candidate: DownloadCandidate? = nil, probe: DownloadProbe? = nil) async throws -> DownloadedTrack {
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
            coverURLString: track.coverURLString,
            candidate: candidate,
            probe: probe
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
    /// `folder`, so this only records it — Yingxia `Transfer.finish`
    /// (`Sources/TVCore/DownloadTransfer.swift:419-457`) returns
    /// the playable path inside the folder (`"index.m3u8"` for
    /// HLS) as `media`, and the library's size is the folder's
    /// allocated size. `fileName` is the folder name, so
    /// `fileURL(for:)` + `media` reads the playlist back. The
    /// folder is already on disk; nothing is copied. The
    /// candidate+probe ride along as in `save`. The list is
    /// refreshed before returning.
    public func saveHLS(track: PlaylistTrack, folder: URL, media: String,
                        candidate: DownloadCandidate? = nil, probe: DownloadProbe? = nil) throws -> DownloadedTrack {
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
            media: media,
            candidate: candidate,
            probe: probe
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
    /// (`Sources/TVCore/MusicDownloads.swift:292-297`): `folder(id)`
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
    /// must be completed, have media, and carry the candidate+probe
    /// recorded at download time (`resolve`, `:247`), and the file
    /// must exist. A missing file plays from the network again
    /// (`forgetMissing`, `:157-162`).
    /// Nil when the track was never saved, its file is gone, or
    /// its record carries no playable probe — that last case is
    /// the 1.0.90 redo: 1.0.89 probed the saved file's head at
    /// playback time, an adaptation; the recorded probe is the
    /// only check now. Entries saved before 1.0.90 record no
    /// candidate+probe, so they play from the network — the
    /// strict Yingxia behaviour, no backfill is invented for
    /// them. They are listed as Cached and `download(track:)`
    /// will not re-download them (1.0.100 G8); the way to a
    /// playable local copy is to delete the entry and download
    /// it again. A dead file stays listed until the user
    /// deletes it.
    public func localFileURL(for track: PlaylistTrack) -> URL? {
        localSelection(for: track)?.url
    }

    /// The full local selection for a track (1.0.104, wave 2,
    /// G17): the saved file plus the candidate and probe
    /// recorded at download time. Yingxia
    /// `MusicDownloadLibrary.localSelection(for:)`
    /// (`Sources/TVCore/MusicDownloads.swift:299-306`): the
    /// item must be completed, have media, and carry the
    /// candidate+probe recorded at download time (`resolve`,
    /// `:247`), and the file must exist. A missing file plays
    /// from the network again (`forgetMissing`, `:157-162`).
    /// Nil when the track was never saved, its file is gone, or
    /// its record carries no playable probe — that last case is
    /// the 1.0.90 redo: 1.0.89 probed the saved file's head at
    /// playback time, an adaptation; the recorded probe is the
    /// only check now. Entries saved before 1.0.90 record no
    /// candidate+probe, so they play from the network — the
    /// strict Yingxia behaviour, no backfill is invented for
    /// them. They are listed as Cached and `download(track:)`
    /// will not re-download them (1.0.100 G8); the way to a
    /// playable local copy is to delete the entry and download
    /// it again. A dead file stays listed until the user
    /// deletes it.
    public func localSelection(for track: PlaylistTrack) -> (url: URL, candidate: DownloadCandidate, probe: DownloadProbe)? {
        guard let saved = tracks.first(where: { $0.id == track.videoId }),
              let candidate = saved.candidate,
              let probe = saved.probe, probe.isPlayable else { return nil }
        let url = fileURL(for: saved)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (url, candidate, probe)
    }

    // MARK: - Lyrics and cover saved with the song (1.0.81)

    /// The lyric file name inside a song's folder — Yingxia
    /// `MusicDownloads.swift:224-225`: the finished download
    /// writes the fetched lyric, JSON-encoded, to
    /// `folder/lyrics.json`.
    public static let lyricsFileName = "lyrics.json"
    /// The shared cover directory inside the downloads
    /// directory — Yingxia `MusicDownloadLibrary.artworkFile`
    /// (`MusicDownloads.swift:317-320`) keeps covers under the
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
    /// (`MusicDownloads.swift:309-313`): read `lyrics.json` from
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
    /// (`MusicDownloads.swift:317-320`): the shared `Artwork`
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
    /// — Yingxia `saveArtwork` (`MusicDownloads.swift:322-328`):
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
    /// (1.0.100) A caller-supplied `fileExtension` is the
    /// content-sniffed extension — Yingxia `Transfer.fileExtension`
    /// (`DownloadTransfer.swift:468-496`) — and is kept verbatim,
    /// container extensions included (`mp4`/`mov`/`mkv`/`webm`/
    /// `ts`, default `mp4`): the old audio-only check renamed
    /// every sniffed container to `.m4a`, so a saved MP4 was
    /// stored as `.m4a` (same bytes, wrong suffix). The
    /// no-extension branch below is unchanged: without a sniffed
    /// extension a URL extension outside the audio set still
    /// falls back to `.m4a` (pinned by
    /// `testFileNameRejectsTmpExtension`).
    ///
    /// (1.0.71) The extension is `fileExtension` when the caller
    /// knows it (1.0.90: the content-sniffed extension from
    /// `fileExtension(url:mime:head:)`); otherwise it is the
    /// URL's extension — but only when it is an audio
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
        if let fileExtension, !fileExtension.isEmpty {
            ext = fileExtension.lowercased()
        } else {
            let raw = sourceURL.pathExtension.lowercased()
            ext = (raw.isEmpty || !Self.audioExtensions.contains(raw)) ? "m4a" : raw
        }
        return stem + "." + ext
    }

    /// The extension a downloaded file is saved under — Yingxia
    /// `Transfer.fileExtension`
    /// (`Sources/TVCore/DownloadTransfer.swift:468-496`, 36053c0):
    /// "The first bytes win over the name" (`:469`). The head
    /// bytes decide first (ftyp → mp4, `qt ` → mov; EBML →
    /// mkv; fLaC → flac; ID3 → mp3; ADTS → aac; MPEG sync →
    /// mp3), then a URL extension in the known list, then the
    /// MIME type, then the default `mp4`. (1.0.90: the old
    /// MIME-only `fileExtension(forMimeType:)` named by the
    /// response type alone and fell back to `.m4a` for anything
    /// unknown — `application/octet-stream` included — so MP3
    /// bytes were saved as `.m4a`. The MIME is now only the
    /// third step, and the fallback is Yingxia's `mp4`, never
    /// `.m4a`.) Parameters (`; codecs=…`) are stripped before
    /// matching. Pure, covered by tests. Two stated gaps
    /// against Yingxia: `DiscImage.handles(head)` (`:470`, an
    /// ISO image) has no Aloha counterpart — an ISO can never
    /// be a music download, so it falls through to the URL /
    /// MIME / default instead; and the known-extension list
    /// below is Yingxia's video-inclusive list verbatim
    /// (`:481-482`), kept whole so a video extension is never
    /// renamed by accident.
    public static func fileExtension(url: URL, mimeType: String?, head: Data) -> String {
        let bytes = [UInt8](head.prefix(12))
        // The first bytes win over the name (`:469-478`).
        if bytes.count >= 12,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 {
            // "ftyp" at offset 4; a "qt  " major brand is QuickTime.
            return bytes[8] == 0x71 && bytes[9] == 0x74 && bytes[10] == 0x20 && bytes[11] == 0x20 ? "mov" : "mp4"
        }
        if bytes.count >= 4,
           bytes[0] == 0x1A, bytes[1] == 0x45, bytes[2] == 0xDF, bytes[3] == 0xA3 {
            return "mkv" // EBML
        }
        if bytes.count >= 4,
           bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 {
            return "flac" // "fLaC"
        }
        if bytes.count >= 3,
           bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            return "mp3" // ID3
        }
        if bytes.count >= 2, bytes[0] == 0xFF, (bytes[1] & 0xF6) == 0xF0 {
            return "aac" // ADTS
        }
        if bytes.count >= 2, bytes[0] == 0xFF, (bytes[1] & 0xE0) == 0xE0 {
            return "mp3" // MPEG frame sync
        }
        // A known URL extension keeps its name (`:481-483`).
        let known = ["mp4", "m4v", "mov", "mkv", "webm", "flv", "avi", "ts", "mp3", "m4a", "aac", "flac",
                     "iso", "f4v", "wmv", "asf", "rm", "rmvb", "mpg", "mpeg", "vob", "divx", "xvid"]
        let named = url.pathExtension.lowercased()
        if known.contains(named) { return named }
        // The MIME type (`:485-494`), parameters stripped.
        let type = (mimeType ?? "").split(separator: ";").first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
        switch type {
        case "video/x-matroska": return "mkv"
        case "video/webm": return "webm"
        case "video/mp2t": return "ts"
        case "video/x-flv": return "flv"
        case "application/x-iso9660-image": return "iso"
        case "audio/mpeg": return "mp3"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/mp4", "audio/x-m4a": return "m4a"
        default: return "mp4"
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
    /// (`CachedExport.swift:34-40`): the song title made file-safe,
    /// plus the saved file's own extension — `.m4a` when the
    /// stored name has none (an old `.tmp` cache, whose content type
    /// was never recorded, exports as `.m4a`, the same fallback
    /// Yingxia uses when a file has no extension). (1.0.100) The
    /// stored extension is kept when it is a media extension
    /// (audio or container): a stored `.mp4` used to export as
    /// `.m4a` here because only `audioExtensions` passed. An HLS song is a
    /// playlist beside its segments, so it exports as one ZIP —
    /// Yingxia `CachedExport.videos` (`:43-51`): a playlist source
    /// is the folder, suffix `"zip"`, `archive: true`.
    public func exportFileName(for track: DownloadedTrack, untitled: String = "Offline Cache") -> String {
        let name = Self.exportSafeName(track.title)
        let base = name.isEmpty ? untitled : name
        if track.media != nil { return base + ".zip" }
        let stored = URL(fileURLWithPath: track.fileName).pathExtension.lowercased()
        let suffix = (Self.audioExtensions.contains(stored) || Self.containerExtensions.contains(stored)) ? stored : "m4a"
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
    /// (`CachedExport.swift:34-40`) never bundles the lyric or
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
            // (`CachedExport.swift:142-151`): the playlist and its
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
    /// `MusicDownloads.swift:228-229`). A missing folder is 0.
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
