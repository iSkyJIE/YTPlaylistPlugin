import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Server library (Yingxia `MusicServerLibrary.swift`, 65b207d)
//
// The music servers the listener added: kept in
// `MusicOwnLibraries.database`, each password in the Keychain.
// This device only: neither iCloud sync nor backups carry them.
// Ported from the fresh pull of
// https://github.com/jo32/tvbox-silicon at commit 65b207d,
// `Sources/TVCore/MusicServerLibrary.swift` (424 lines; the
// plan's "225 lines" was short — every citation below is the
// line measured from that pull).
//
// Aloha adaptations, all noted where they land:
// - Passwords go through `MusicServerPasswordStore`, which
//   `MusicServerKeychain` (Wave 1) already satisfies; the
//   protocol exists so tests can use an in-memory store — on
//   Linux the Keychain throws `.unavailable` and `save()`
//   therefore throws too, which is the honest behavior, not a
//   reason to fall back to plaintext (there is none).
// - Yingxia's `MusicProviderError` is Aloha's `SourceError`
//   (`MusicSourceErrors.swift`); the mapping is `mapError(_:)`,
//   following `MusicProviderError.init(_:)` (`MusicModels.swift:707-731`).
// - Yingxia's `MusicPlaybackSelection` does not exist in Aloha
//   yet (Wave 8 decides its shape — see the Wave 1 note in
//   `MusicOwnLibraries.swift`); `selection` returns
//   `MusicServerSelection` (stream URL + the probe Wave 8 wraps).
// - Yingxia's `MusicLyrics` is Aloha's `Lyrics`.
// - Yingxia's `Diagnostics` logging is Aloha's `MusicDiagnostics`
//   (`Database.swift`): scrobble/star failures and the other
//   fire-and-forget failures are recorded there, retrievable
//   from its snapshot and its log file.
// - `save` with an empty password stores the empty string, as
//   Yingxia does (`MusicServerLibrary.swift:76-77`, HEAD
//   1e1ac37: `all[connected.id] = secret` where the secret may
//   be `""`) — `MusicServerKeychain.setPassword` keeps an
//   empty value instead of removing the entry, so
//   `client(_:)` still finds the server afterwards.
// - Gap (stated, not solved): server Keychain behavior under
//   the Gnoix host's certificate/bundle ID is untested on
//   device; Subsonic servers on plain http:// LAN addresses are
//   expected, and App Transport Security behavior for arbitrary
//   http:// hosts under the Gnoix host must be device-tested.

/// The passwords store: the Keychain in the app, an in-memory
/// dictionary in tests. Same shape as Yingxia's `SecretVault`
/// use in `MusicServerLibrary.swift:11-13` (one item, server ID
/// to password), through the Wave 1 `MusicServerKeychain` API.
public protocol MusicServerPasswordStore: Sendable {
    func passwords() -> [String: String]
    func password(for serverID: String) -> String?
    func setPassword(_ password: String?, for serverID: String) throws
    func removeAll() throws
}

extension MusicServerKeychain: MusicServerPasswordStore {}

/// The song's stream address at the quality chosen for this
/// network (the original file for a download), with its format
/// from the server's own entry. Wave 8 wraps this into the
/// player selection (Yingxia `MusicOwnPlayback.selection`,
/// `MusicOwnLibraries.swift:161-171`, 65b207d).
public struct MusicServerSelection: Sendable {
    public var url: URL
    public var probe: MusicProbeResult

    public init(url: URL, probe: MusicProbeResult) {
        self.url = url; self.probe = probe
    }
}

public final class MusicServerLibrary: @unchecked Sendable {

    public static let shared = MusicServerLibrary(database: MusicOwnLibraries.database,
                                                  passwords: MusicServerKeychain())

    /// Posted on the main queue after a server is added, changed or removed.
    /// (Yingxia `MusicServerLibrary.swift:17`.)
    public static let changed = Notification.Name("MusicServersChanged")

    private let database: Database?

    private let passwords: any MusicServerPasswordStore

    private let transport: any MusicTransport

    private let lock = NSLock()

    private var loaded: [MusicServer]?

    /// Servers kept in memory when the file can't be opened, for this launch.
    private var unsaved: [MusicServer] = []

    init(database: Database?, passwords: any MusicServerPasswordStore, transport: any MusicTransport = URLSessionMusicTransport()) {
        self.database = database; self.passwords = passwords; self.transport = transport
    }

    public var servers: [MusicServer] {
        lock.withLock {
            if let loaded { return loaded }
            var rows: [Data?] = []
            if let database {
                rows = (try? database.read { db in
                    try db.query("SELECT server FROM servers ORDER BY ord, id") { row in row.data(0) }
                }) ?? []
            }
            let servers = rows.compactMap { $0.flatMap { try? JSONDecoder().decode(MusicServer.self, from: $0) } }
            loaded = database == nil ? unsaved : servers
            return loaded ?? []
        }
    }

    public func server(_ id: String) -> MusicServer? { servers.first { $0.id == id } }

    func password(_ id: String) -> String? { passwords.password(for: id) }

    public func client(_ id: String) -> SubsonicClient? {
        guard let server = server(id), let password = password(id) else { return nil }
        return SubsonicClient(server: server, password: password, transport: transport)
    }

    /// Signs in to `server` (with `password`, or the one saved when nil) and saves it as the server describes itself.
    /// Throws what went wrong, saving nothing.
    /// (Yingxia `MusicServerLibrary.swift:86-114`; an un-normalizable address is `SourceError.invalidResponse`,
    /// the Aloha mapping of Yingxia's `TVError.invalidURL`.)
    @discardableResult
    public func save(_ server: MusicServer, password: String?) async throws -> MusicServer {
        guard let address = MusicServer.normalized(address: server.address) else {
            throw SourceError.invalidResponse("Invalid server address")
        }
        var server = server
        server.address = address
        server.username = server.username.trimmingCharacters(in: .whitespacesAndNewlines)
        // A changed address or account is signed in to afresh, the way the server wants it then.
        if let old = self.server(server.id), old.address != server.address || old.username != server.username { server.plainAuth = false }
        let secret = password ?? self.password(server.id) ?? ""
        let connected = try await SubsonicClient(server: server, password: secret, transport: transport).connect()
        try passwords.setPassword(secret, for: connected.id)
        try store(connected)
        return connected
    }

    /// Keeps a change that needs no sign-in (name, qualities).
    public func update(_ server: MusicServer) {
        guard self.server(server.id) != nil else { return }
        try? store(server)
    }

    private func store(_ server: MusicServer) throws {
        let data = try JSONEncoder().encode(server)
        try lock.withLock {
            var list = loaded ?? []
            if let index = list.firstIndex(where: { $0.id == server.id }) { list[index] = server } else { list.append(server) }
            if let database {
                try database.write { db in
                    let order = list.firstIndex { $0.id == server.id } ?? list.count
                    try db.execute("INSERT OR REPLACE INTO servers(id, ord, server) VALUES (?, ?, ?)", [.text(server.id), .init(order), .blob(data)])
                }
            } else {
                unsaved = list
            }
            loaded = list
        }
        notify()
    }

    public func remove(_ id: String) {
        lock.withLock {
            try? database?.write { db in
                try db.execute("DELETE FROM servers WHERE id = ?", [.text(id)])
                try db.execute("DELETE FROM server_stars WHERE server = ?", [.text(id)])
            }
            loaded = (loaded ?? []).filter { $0.id != id }
            unsaved.removeAll { $0.id == id }
        }
        try? passwords.setPassword(nil, for: id)
        notify()
    }

    private func notify() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }

    // MARK: Playing

    /// The song's address at the quality chosen for this network (the original file for a download), with its format
    /// from the server's own entry.
    /// (Yingxia `MusicServerLibrary.swift:202-232`.)
    public func selection(for track: PlaylistTrack, ref: String, download: Bool) async throws -> MusicServerSelection {
        guard let (serverID, id) = MusicServerRef.decode(ref) else { throw SourceError.noResource }
        guard let client = client(serverID) else { throw SourceError.authRequired }
        let quality = download ? .original : MusicNetworkPath.shared.expensive ? client.server.cellularQuality : client.server.quality
        let song: [String: Any]?
        do {
            song = try await client.song(id)
        } catch {
            throw Self.mapError(error)
        }
        let duration = song.flatMap { $0.jsonDouble("duration") } ?? track.durationSeconds
        let probe = MusicProbeResult(format: SubsonicClient.format(song, quality: quality), duration: duration,
                                     byteLength: quality == .original ? song.flatMap { $0.jsonInt("size") } : nil,
                                     completeness: .complete, evidence: [.header])
        return MusicServerSelection(url: client.streamURL(id, quality: quality), probe: probe)
    }

    public func lyrics(for track: PlaylistTrack, ref: String) async -> Lyrics? {
        guard let (serverID, id) = MusicServerRef.decode(ref), let client = client(serverID) else { return nil }
        return await client.lyrics(songID: id, artist: track.artist ?? "", title: track.title)
    }

    public func cover(server: String, cover: String, side: Int) async -> Data? {
        guard let client = client(server) else { return nil }
        // (Yingxia `MusicServerLibrary.swift:151-153`, HEAD 1e1ac37 — the cover request is `MusicHTTP.request` too.)
        let request = MusicHTTP.request(client.coverURL(cover, size: side), timeout: 20)
        guard let response = try? await transport.send(request, limit: 20_000_000), response.status == 200,
              !(response.headers["content-type"] ?? "").contains("xml"),
              !(response.headers["content-type"] ?? "").contains("json") else { return nil }
        return response.body
    }

    /// Tells the server the song is playing (`submission` false) or counts the play. Failures are only logged:
    /// the listener's music goes on. (Yingxia `MusicServerLibrary.swift:161-169`, HEAD 1e1ac37.)
    public func scrobble(_ track: PlaylistTrack, submission: Bool) {
        guard let ref = track.catalogIDs?[.server], let (serverID, id) = MusicServerRef.decode(ref), let client = client(serverID) else { return }
        Task.detached(priority: .utility) {
            do { try await client.scrobble(id, submission: submission) } catch {
                MusicDiagnostics.shared.record(.info, "music", "server scrobble failed: \(error)")
            }
        }
    }

    // MARK: Stars

    /// Stars or unstars a song liked or unliked here, and notes it as the server's.
    /// (Yingxia `MusicServerLibrary.swift:173-185`, HEAD 1e1ac37.)
    public func setStarred(_ ref: String, _ on: Bool) {
        guard let (serverID, id) = MusicServerRef.decode(ref), let client = client(serverID) else { return }
        Task.detached(priority: .utility) { [self] in
            do {
                try await client.star(id, on)
                setKnown(serverID, ref, on)
            } catch {
                MusicDiagnostics.shared.record(.info, "music", "server star failed: \(error)")
            }
        }
    }

    func knownStars(_ serverID: String) -> Set<String> {
        let rows = (try? database?.read { db in
            try db.query("SELECT song FROM server_stars WHERE server = ?", [.text(serverID)]) { $0.string(0) }
        }) ?? nil
        return Set((rows ?? []).compactMap { $0 })
    }

    private func setKnown(_ serverID: String, _ ref: String, _ on: Bool) {
        database?.writeLater { db in
            if on { try db.execute("INSERT OR IGNORE INTO server_stars(server, song) VALUES (?, ?)", [.text(serverID), .text(ref)]) }
            else { try db.execute("DELETE FROM server_stars WHERE server = ? AND song = ?", [.text(serverID), .text(ref)]) }
        }
    }

    private func setKnown(_ serverID: String, _ refs: Set<String>) {
        database?.writeLater { db in
            try db.execute("DELETE FROM server_stars WHERE server = ?", [.text(serverID)])
            for ref in refs { try db.execute("INSERT INTO server_stars(server, song) VALUES (?, ?)", [.text(serverID), .text(ref)]) }
        }
    }

    /// Brings the server's starred songs and Liked Songs together (`MusicServerStars`): stars on the server what
    /// was liked here, and answers what to like and unlike here. `liked` are the server's songs in Liked Songs.
    /// A sync never unstars (Yingxia `MusicServerLibrary.swift:206-220`, HEAD 1e1ac37): only `plan.star` is sent.
    /// (Yingxia `MusicServerLibrary.swift:347-369` at 65b207d.)
    public func syncStars(_ serverID: String, liked: [PlaylistTrack]) async throws -> (like: [PlaylistTrack], unlike: Set<String>) {
        guard let client = client(serverID) else { throw SourceError.authRequired }
        let starred: [PlaylistTrack]
        do {
            starred = try await client.starred().songs
        } catch {
            throw Self.mapError(error)
        }
        let byRef = Dictionary(starred.compactMap { track in track.catalogIDs?[.server].map { ($0, track) } }, uniquingKeysWith: { first, _ in first })
        let plan = MusicServerStars.reconcile(server: Set(byRef.keys), liked: Set(liked.compactMap { $0.catalogIDs?[.server] }), known: knownStars(serverID))
        for ref in plan.star {
            guard let id = MusicServerRef.decode(ref)?.id else { continue }
            try? await client.star(id, true)
        }
        setKnown(serverID, plan.known)
        return (plan.likeHere.compactMap { byRef[$0] }, plan.unlikeHere)
    }

    /// Maps a failure the way Yingxia's `MusicProviderError.init(_:)` does
    /// (`MusicModels.swift:707-731`, 65b207d): a Subsonic error by code,
    /// offline and cancelled never blaming the server.
    static func mapError(_ error: Error) -> SourceError {
        if let error = error as? SourceError { return error }
        if let error = error as? SubsonicError {
            switch error.code {
            case SubsonicError.notFound: return .noResource
            case SubsonicError.wrongCredentials: return .authRequired
            default: return .invalidResponse("server \(error.code)")
            }
        }
        if error is CancellationError { return .cancelled }
        if let url = error as? URLError {
            switch url.code {
            case .cancelled: return .cancelled
            case .timedOut: return .timeout
            default: return .network("URLError \(url.code.rawValue)")
            }
        }
        return .invalidResponse(String(describing: type(of: error)))
    }
}

/// A server's albums and playlists for the collection page, and their search.
/// (Yingxia `MusicServerCatalog`, `MusicServerLibrary.swift:376-422`, 65b207d.)
public struct MusicServerCatalog: MusicCollectionSource {

    public let platform = MusicPlatform.server

    let library: MusicServerLibrary

    public init(library: MusicServerLibrary = .shared) { self.library = library }

    public func searchCollections(_ query: String, kind: MusicCollection.Kind, page: Int) async throws -> [MusicCollection] {
        guard kind == .album, page == 1 else { return [] }
        var found: [MusicCollection] = []
        for server in library.servers {
            guard let client = library.client(server.id) else { continue }
            if let results = try? await client.search(query, songs: 0, albums: 20, artists: 0) { found += results.albums }
        }
        return found
    }

    public func tracks(of collection: MusicCollection) async throws -> [PlaylistTrack] {
        guard let (serverID, id) = MusicServerRef.decode(collection.collectionID) else { throw SourceError.noResource }
        guard let client = library.client(serverID) else { throw SourceError.authRequired }
        do {
            let tracks = collection.kind == .album ? try await client.album(id) : try await client.playlist(id)
            return Array(tracks.prefix(MusicCollections.trackLimit))
        } catch let error as SubsonicError {
            throw SourceError.invalidResponse(error.localizedDescription)
        }
    }
}

extension MusicProviderID {
    /// The server's or folder's own name, for the player's channel list.
    /// (Yingxia `MusicProviderID.ownName`, `MusicOwnLibraries.swift:106-116`, 65b207d; deferred by Wave 1,
    /// implemented here because it needs the server library lookup. "Music Server" / "Local Music" are the
    /// plain-English texts; the core has no localization.)
    public var ownName: String? {
        if let serverID { return MusicServerLibrary.shared.server(serverID)?.displayName ?? "Music Server" }
        if self == .local { return "Local Music" }
        return nil
    }
}
