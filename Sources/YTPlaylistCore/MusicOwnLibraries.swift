import Foundation

#if canImport(Network)
import Network
#endif

// MARK: - Own music libraries (Yingxia `MusicOwnLibraries`, `MusicOwnLibraries.swift`, 65b207d)
//
// Music the listener keeps themselves: songs on their own
// Subsonic-API servers (Navidrome, Airsonic, gonic, LMS, Ampache;
// `MusicServers.swift`, Wave 2) and audio files in folders on this
// device (`MusicLocalLibrary.swift`, Wave 3). Their songs are
// ordinary `PlaylistTrack`s of `MusicPlatform.server` or `.local`,
// so the queue, history, Liked Songs, playlists, lyrics, Lock
// Screen and player styles take them as they take any other; they
// play straight from where they are (`MusicOwnPlayback`), never
// through the channels.
//
// One SQLite file keeps both (`MusicOwnLibraries.database`): the
// servers (their passwords in the Keychain), the songs each server
// had starred when last asked, the folders and the index of their
// files. Application Support; it is never in the App Group
// (Yingxia `MusicOwnLibraries.swift:17-21`).
//
// Wave 4 scope: `MusicOwnPlayback.selection` / `.lyrics` and
// `MusicOwnArtwork.data(for:)` are implemented here now — they
// dispatch to `MusicServerLibrary` and `MusicLocalLibrary`
// (Waves 2 and 3), and the player (`PlayerViewModel`) and the
// cover views call them. Their exact signatures were spelled
// out in the Wave 1 comments below; the implementations
// replace those comments.

public enum MusicOwnLibraries {

    static let migrations = [Database.Migration(1, sql: """
        CREATE TABLE servers(id TEXT PRIMARY KEY, ord INTEGER NOT NULL, server BLOB NOT NULL);

        CREATE TABLE server_stars(server TEXT NOT NULL, song TEXT NOT NULL, PRIMARY KEY(server, song)) WITHOUT ROWID;

        CREATE TABLE folders(id TEXT PRIMARY KEY, ord INTEGER NOT NULL, folder BLOB NOT NULL);

        CREATE TABLE local_tracks(id TEXT PRIMARY KEY, folder TEXT NOT NULL, path TEXT NOT NULL, size INTEGER NOT NULL,
            modified REAL NOT NULL, title TEXT NOT NULL, artist TEXT NOT NULL, album TEXT NOT NULL, album_artist TEXT NOT NULL,
            track INTEGER, disc INTEGER, year INTEGER, duration REAL, codec TEXT, artwork INTEGER NOT NULL DEFAULT 0,
            lyrics INTEGER NOT NULL DEFAULT 0);

        CREATE INDEX local_tracks_folder ON local_tracks(folder);

        CREATE INDEX local_tracks_album ON local_tracks(album_artist, album);

        CREATE INDEX local_tracks_artist ON local_tracks(artist);

        """)]

    public static var url: URL {
        Database.url(name: "MusicLibrary", location: .support)
    }

    /// The plugin's file; nil when it can't be opened, and then nothing is kept between launches.
    /// (Yingxia `MusicOwnLibraries.swift:65-67`: `UserDatabase.open(url, migrations:)`.)
    static let database: Database? = try? Database(url: url, disposable: false, migrations: migrations)

    /// A file of its own, for tests.
    static func open(_ url: URL) -> Database? { try? Database(url: url, disposable: false, migrations: migrations) }
}

extension MusicPlatform {
    /// The listener's own server or folder, not a catalog.
    /// (Yingxia `MusicPlatform.isOwn`, `MusicOwnLibraries.swift:77-83`, 65b207d.)
    public var isOwn: Bool { self == .server || self == .local }
}

extension PlaylistTrack {
    /// A song from the listener's own server or folders: it plays from there and is never matched against the catalogs.
    /// (Yingxia `MusicTrack.isOwn`, `MusicOwnLibraries.swift:86-92`, 65b207d, over `ids`; Aloha's
    /// equivalent of `ids` is `catalogIDs` — see `Models.swift:132`.)
    public var isOwn: Bool { catalogIDs?[.server] != nil || catalogIDs?[.local] != nil }
}

/// A song's provider, as the player names it (Yingxia
/// `MusicProviderID`, `MusicOwnLibraries.swift:95-118`, 65b207d).
/// Aloha has no `MusicProviderID` type of its own; the provider
/// refs themselves ride on `PlaylistTrack.catalogIDs` (see
/// `MusicServerRef` below), and this type is the name a provider
/// carries when the player lists where a song comes from.
public struct MusicProviderID: RawRepresentable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    /// A song on one of the listener's servers, by server ID.
    public static func server(_ id: String) -> MusicProviderID { MusicProviderID(rawValue: "server:" + id) }

    /// A file in one of the listener's folders.
    public static let local = MusicProviderID(rawValue: "local")

    /// The server ID this provider names, or nil when it is not a server provider.
    public var serverID: String? {
        rawValue.hasPrefix("server:") ? String(rawValue.dropFirst("server:".count)) : nil
    }
}

/// A server's item ID in a catalog ID: the server's ID, a slash,
/// the item's own ID (which servers make of anything). (Yingxia
/// `MusicServerRef`, `MusicServers.swift:754-768`, 65b207d.)
/// Aloha stores it as the `.server` catalog ID:
/// `catalogIDs[.server] = MusicServerRef.encode(server:id:)`.
public enum MusicServerRef {
    public static func encode(server: String, id: String) -> String { server + "/" + id }

    public static func decode(_ value: String) -> (server: String, id: String)? {
        guard let slash = value.firstIndex(of: "/") else { return nil }
        let server = String(value[..<slash]), id = String(value[value.index(after: slash)...])
        return server.isEmpty || id.isEmpty ? nil : (server, id)
    }
}

/// A file's codec, by its name, for what the index or a server's
/// `suffix` says. (Yingxia `MusicCodec`, as
/// `MusicOwnPlayback.codec(suffix:)` names it,
/// `MusicOwnLibraries.swift:176-198`, 65b207d. Aloha has no
/// `MusicCodec` type; this is the Wave 1 name for the same set of
/// cases, so a later Yingxia `MusicCodec` port can replace it.)
public enum MusicOwnCodec: String, Sendable {
    case flac, alac, wav, aac, mp3, vorbis, opus, unknown
}

/// How a song from the listener's own server or folder plays: from
/// its address there, with the format the server or file reports.
/// Downloads (Cache) of a server's song take the original file.
/// (Yingxia `MusicOwnPlayback`, `MusicOwnLibraries.swift:125-200`,
/// 65b207d.)
public enum MusicOwnPlayback {

    /// A file's codec by its name, for what the index or a server's `suffix` says.
    public static func codec(suffix: String) -> MusicOwnCodec {
        switch suffix.lowercased() {
        case "flac": .flac
        case "alac": .alac
        case "wav", "wave", "aif", "aiff", "aifc", "caf": .wav
        case "m4a", "aac", "mp4", "m4b": .aac
        case "mp3": .mp3
        case "ogg", "oga": .vorbis
        case "opus": .opus
        default: .unknown
        }
    }

    /// How a song from the listener's own server or folder plays,
    /// as the player's resolve path already returns it: a
    /// `ResolvedSourceStream` — the address, no headers, the
    /// provider's own name as the upstream label (Yingxia
    /// `MusicProviderID.ownName`, `MusicOwnLibraries.swift:106-116`,
    /// 65b207d, for the player's channel list). The player mounts
    /// it with its sourced tail and trusts the track's duration,
    /// as that tail does — both libraries already fall back to
    /// the track's duration when their probe has none.
    /// (Yingxia `MusicOwnPlayback.selection`,
    /// `MusicOwnLibraries.swift:129-158`, 65b207d.)
    /// - server ref → `MusicServerLibrary.selection` (the stream
    ///   at the quality for this network; `download: true` takes
    ///   the original file, for Cache).
    /// - local id → `MusicLocalLibrary.selection` (the file on
    ///   disk); `download: true` returns nil — local files cannot
    ///   be downloaded/cached (`:133-138`).
    /// - neither → nil: the track is not own, and the caller must
    ///   not have asked.
    public static func selection(for track: PlaylistTrack, download: Bool = false) async throws -> ResolvedSourceStream? {
        if let ref = track.catalogIDs?[.server] {
            let selection = try await MusicServerLibrary.shared.selection(for: track, ref: ref, download: download)
            let serverID = MusicServerRef.decode(ref)?.server ?? ""
            let name = MusicProviderID.server(serverID).ownName ?? "Music Server"
            return ResolvedSourceStream(url: selection.url, upstream: name)
        }
        if let id = track.catalogIDs?[.local] {
            guard !download else { return nil }
            let selection = try await MusicLocalLibrary.shared.selection(for: track, id: id)
            return ResolvedSourceStream(url: selection.fileURL, upstream: MusicProviderID.local.ownName)
        }
        return nil
    }

    /// The lyric from where the song itself lives, before any
    /// catalog lookup by title and artist. (Yingxia
    /// `MusicOwnPlayback.lyrics`, `MusicOwnLibraries.swift:150-158`,
    /// 65b207d.)
    /// - server ref → `MusicServerLibrary.lyrics`
    ///   (`getLyricsBySongId` when the server has the OpenSubsonic
    ///   extension, else classic `getLyrics`).
    /// - local id → `MusicLocalLibrary.lyrics` (a sibling `.lrc`
    ///   first, else the tags).
    /// - else nil, and the catalog lookup takes over.
    public static func lyrics(for track: PlaylistTrack) async -> Lyrics? {
        if let ref = track.catalogIDs?[.server] {
            return await MusicServerLibrary.shared.lyrics(for: track, ref: ref)
        }
        if let id = track.catalogIDs?[.local] {
            return await MusicLocalLibrary.shared.lyrics(id: id)
        }
        return nil
    }
}

/// Covers of the listener's own songs, by addresses of the plugin's
/// own: a server's cover needs the password with it, which never
/// goes into an address that is saved (history, Liked Songs,
/// iCloud), and a file's cover is inside it. The artwork loader
/// asks `data(for:)` for them and keeps the answer in its cache
/// like any cover. (Yingxia `MusicOwnArtwork`,
/// `MusicOwnLibraries.swift:209-277`, 65b207d.)
public enum MusicOwnArtwork {

    public static let scheme = "yingxia-music"

    /// `yingxia-music://server/<server ID>/<cover ID>`.
    static func server(_ serverID: String, cover: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = scheme; parts.host = "server"
        parts.path = "/" + serverID + "/" + cover
        return parts.url
    }

    /// `yingxia-music://local/<track ID>`: the cover inside the file, or an image beside it.
    /// (Yingxia builds `yingxia-music://local/?id=<id>`,
    /// `MusicOwnLibraries.swift:231-241` — host `local`, id in the
    /// query — kept verbatim here.)
    static func local(_ trackID: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = scheme; parts.host = "local"
        parts.queryItems = [URLQueryItem(name: "id", value: trackID)]
        return parts.url
    }

    public static func handles(_ url: URL) -> Bool { url.scheme == scheme }

    /// The cover bytes for one of the plugin's own addresses.
    /// (Yingxia `MusicOwnArtwork.data(for:)`,
    /// `MusicOwnLibraries.swift:249-275`, 65b207d.)
    /// - host `server`, path `/<server>/<cover>` →
    ///   `MusicServerLibrary.cover(server:cover:side:)` — an
    ///   authenticated request per load, never a saved URL carrying
    ///   credentials.
    /// - host `local`, query `id` →
    ///   `MusicLocalLibrary.artworkData(id:)` — the bytes inside
    ///   the file, else an image beside it.
    /// - anything else → nil.
    /// The cover pipeline (`CachedCoverImage` / `SavedCoverImage`)
    /// asks `data(for:)` for this scheme; server covers are
    /// fetched with an authenticated request per load, never from
    /// a saved URL carrying credentials.
    public static func data(for url: URL, side: Int = 600) async -> Data? {
        guard url.scheme == scheme else { return nil }
        switch url.host {
        case "server":
            // `/<server>/<cover>`: the cover is the remainder
            // after the first slash, so a cover id carrying a
            // slash still parses.
            let path = url.path.dropFirst()
            guard let slash = path.firstIndex(of: "/") else { return nil }
            let server = String(path[..<slash]), cover = String(path[path.index(after: slash)...])
            guard !server.isEmpty, !cover.isEmpty else { return nil }
            return await MusicServerLibrary.shared.cover(server: server, cover: cover, side: side)
        case "local":
            guard let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return nil }
            return await MusicLocalLibrary.shared.artworkData(id: id)
        default:
            return nil
        }
    }
}

/// Whether this device is on an expensive network (cellular, or a
/// phone's hotspot), for a server's cellular quality. (Yingxia
/// `MusicNetworkPath`, `MusicOwnLibraries.swift:282-308`, 65b207d.
/// On Linux there is no Network framework, so the monitor is a
/// stub that always reports a cheap network; the plugin is iOS,
/// where the real monitor runs.)
public final class MusicNetworkPath: @unchecked Sendable {

    public static let shared = MusicNetworkPath()

#if canImport(Network)
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var expensiveNow = false

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.withLock { self.expensiveNow = path.isExpensive || path.usesInterfaceType(.cellular) }
        }
        monitor.start(queue: DispatchQueue(label: "MusicNetworkPath", qos: .utility))
    }

    public var expensive: Bool { lock.withLock { expensiveNow } }
#else
    private init() {}

    public var expensive: Bool { false }
#endif
}
