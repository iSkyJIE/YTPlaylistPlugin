import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if canImport(FoundationXML)
import FoundationXML
#endif

// MARK: - Subsonic servers (Yingxia `MusicServers.swift`, 65b207d)
//
// Anything that speaks the Subsonic API (Navidrome, Airsonic,
// gonic, LMS, Ampache's Subsonic mode, Subsonic itself). Ported
// from the fresh pull of
// https://github.com/jo32/tvbox-silicon at commit 65b207d,
// `Sources/TVCore/MusicServers.swift` (961 lines; the plan's
// "510 lines" was short — every citation below is the line
// measured from that pull). The companion types
// `MusicAudioFormat` / `MusicProbeResult` / `MusicCompleteness`
// come from Yingxia `Sources/TVCore/MusicModels.swift` at the
// same commit.
//
// Aloha adaptations, all noted where they land:
// - Yingxia's `JSONValue` does not exist here: answers are read
//   as `[String: Any]` (JSONSerialization, as the catalogs do)
//   and Subsonic's "one object or an array of them" rule lives
//   in `subsonicList` / `subsonicOne` / `subsonicBool` below
//   (`MusicServers.swift:838-888`).
// - Yingxia's `MusicTransport` / `MusicHTTPResponse` /
//   `URLSessionMusicTransport` are ported minimally here (same
//   names, same shape) because Aloha has no transport
//   abstraction; the client needs one to be testable and to cap
//   answers at 16 MB.
// - Yingxia's `MusicLyrics` is Aloha's `Lyrics`
//   (`LyricParser.parseLRCWithSync`); `MusicCodec` is Aloha's
//   `MusicOwnCodec` (Wave 1), with `isLossless` / `name` added
//   as an extension here so the Wave 1 file is untouched.
// - Yingxia's `L10n.text` has no core equivalent: user texts
//   are the same English strings, plain.
// - `MusicServerQuality.name` and `SubsonicError`'s 20/30 text
//   keep Yingxia's wording, except the app name, which is
//   Aloha's own now (1.0.93): the client name servers see and
//   the "doesn't work with Aloha" text say "Aloha", matching
//   what Waves 2C/3A already did for the other app-name texts.
// - `PlaylistSource` has no `.server` case (Wave 1 did not add
//   one), so a server track's `source` stays nil; its identity
//   rides on `catalogIDs[.server]` (see `track(_:server:)`).
//   `PlaylistTrack.isOwn` already keys off that.

// MARK: - The server

/// A music server the listener added. Its password is in the
/// Keychain (`MusicServerLibrary`), never here.
/// (Yingxia `MusicServer`, `MusicServers.swift:9-117`, 65b207d.)
public struct MusicServer: Codable, Identifiable, Hashable, Sendable {

    public var id: String

    /// What the listener called it; empty shows the host.
    public var name: String

    /// The address it is reached at, as `http(s)://host[:port][/path]`, without `/rest`.
    public var address: String

    public var username: String

    /// The server refused token authentication (an LDAP account, an older server): the password goes as `p=enc:…`.
    public var plainAuth: Bool

    /// What songs stream as: the original file, or a transcode the server makes.
    public var quality: MusicServerQuality

    /// The same on cellular and on a phone's hotspot.
    public var cellularQuality: MusicServerQuality

    /// What the server said it is, when it last answered: `type` and `serverVersion` (OpenSubsonic), or the API version.
    public var kind: String?

    public var version: String?

    /// It answers `getLyricsBySongId` (OpenSubsonic's songLyrics extension).
    public var lyricsByID: Bool

    public var added: Date

    public init(id: String = UUID().uuidString, name: String = "", address: String, username: String, plainAuth: Bool = false,
                quality: MusicServerQuality = .original, cellularQuality: MusicServerQuality = .original, kind: String? = nil,
                version: String? = nil, lyricsByID: Bool = false, added: Date = Date()) {
        self.id = id; self.name = name; self.address = address; self.username = username; self.plainAuth = plainAuth
        self.quality = quality; self.cellularQuality = cellularQuality; self.kind = kind; self.version = version
        self.lyricsByID = lyricsByID; self.added = added
    }

    public var host: String { URL(string: address)?.host ?? address }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? host : trimmed
    }

    /// "Navidrome 0.65.0", "gonic", or the address's host when it never said.
    /// (Yingxia `MusicServers.swift:76-84`.)
    public var summary: String {
        guard let kind, !kind.isEmpty else { return host }
        let product = kind.prefix(1).uppercased() + kind.dropFirst()
        return [product, version.map { String($0.split(separator: " ").first ?? "") }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// An address as typed: a scheme added when missing (http, as servers at home rarely have certificates), the
    /// trailing slash and a pasted `/rest` (or `/rest/ping.view`) taken off.
    /// (Yingxia `MusicServers.swift:91-115`.)
    public static func normalized(address text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if !text.lowercased().hasPrefix("http://") && !text.lowercased().hasPrefix("https://") { text = "http://" + text }
        guard var parts = URLComponents(string: text), let host = parts.host, !host.isEmpty else { return nil }
        parts.query = nil; parts.fragment = nil
        var path = parts.path
        if let rest = path.range(of: "/rest", options: [.caseInsensitive, .backwards]),
           path[rest.upperBound...].isEmpty || path[rest.upperBound...].hasPrefix("/") { path = String(path[..<rest.lowerBound]) }
        while path.hasSuffix("/") { path.removeLast() }
        parts.path = path
        return parts.url?.absoluteString
    }
}

/// What a server's songs stream as: the original file, or MP3 the server transcodes to, for cellular data.
/// (Yingxia `MusicServerQuality`, `MusicServers.swift:122-179`, 65b207d.)
public enum MusicServerQuality: String, Codable, CaseIterable, Sendable {

    case original, mp3_320, mp3_192, mp3_128

    /// English name; the core has no localization (same pattern as `MusicPlatform.displayName`).
    public var name: String {
        switch self {
        case .original: "Original File"
        case .mp3_320: "MP3 · 320 kbps"
        case .mp3_192: "MP3 · 192 kbps"
        case .mp3_128: "MP3 · 128 kbps"
        }
    }

    /// `format` and `maxBitRate` for `stream`: `raw` asks for the file as it is, whatever the server's player settings.
    /// (Yingxia `MusicServers.swift:146-160`.)
    var parameters: [(String, String)] {
        switch self {
        case .original: [("format", "raw")]
        case .mp3_320: [("format", "mp3"), ("maxBitRate", "320")]
        case .mp3_192: [("format", "mp3"), ("maxBitRate", "192")]
        case .mp3_128: [("format", "mp3"), ("maxBitRate", "128")]
        }
    }

    var bitrate: Int? {
        switch self {
        case .original: nil
        case .mp3_320: 320
        case .mp3_192: 192
        case .mp3_128: 128
        }
    }
}

/// An artist on a server.
/// (Yingxia `MusicServerArtist`, `MusicServers.swift:184-194`, 65b207d.)
public struct MusicServerArtist: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var albumCount: Int?
    public var artwork: URL?
}

/// What a server answered with an error, or why it couldn't be read.
/// (Yingxia `SubsonicError`, `MusicServers.swift:199-237`, 65b207d.)
public struct SubsonicError: LocalizedError, Equatable, Sendable {
    public var code: Int
    public var message: String

    public init(code: Int, message: String) { self.code = code; self.message = message }

    /// The codes the Subsonic API defines.
    public static let wrongCredentials = 40, tokenNotSupported = 41, notAuthorized = 50, notFound = 70

    /// Not one of the API's: no Subsonic answer at all.
    public static let notSubsonic = -1

    public var errorDescription: String? {
        switch code {
        case Self.wrongCredentials: "The user name or password is wrong."
        case Self.notAuthorized: "This account isn't allowed to do that on the server."
        case Self.notFound: "The server no longer has it."
        case 20, 30: "The server's Subsonic API version doesn't work with Aloha."
        case Self.notSubsonic: "No music server answered at this address. Check the address and port."
        default: message.isEmpty ? "The server answered with an error (\(code))." : message
        }
    }
}

// MARK: - Audio format + probe (Yingxia `MusicModels.swift`, 65b207d)

extension MusicOwnCodec {
    /// (Yingxia `MusicCodec.isLossless`, `MusicModels.swift:193`.)
    public var isLossless: Bool { [.flac, .alac, .wav].contains(self) }

    /// (Yingxia `MusicCodec.name`, `MusicModels.swift:203-225`; "Unknown format" is the plain-English text.)
    public var name: String {
        switch self {
        case .flac: "FLAC"
        case .alac: "ALAC"
        case .wav: "WAV"
        case .aac: "AAC"
        case .mp3: "MP3"
        case .vorbis: "Vorbis"
        case .opus: "Opus"
        case .unknown: "Unknown format"
        }
    }
}

/// Yingxia's `MusicCodec` is `Codable` (`MusicModels.swift:189`); the raw-value enum synthesizes it.
extension MusicOwnCodec: Codable {}

/// A stream's audio format as read from the file itself, never from what a provider claims.
/// (Yingxia `MusicAudioFormat`, `MusicModels.swift:232-281`, 65b207d; `MusicCodec` is Aloha's `MusicOwnCodec`.)
public struct MusicAudioFormat: Hashable, Codable, Sendable {

    public var codec: MusicOwnCodec

    /// Hz.
    public var sampleRate: Int?

    public var bitDepth: Int?

    /// kbps, for lossy streams when the header says.
    public var bitrate: Int?

    public init(codec: MusicOwnCodec, sampleRate: Int? = nil, bitDepth: Int? = nil, bitrate: Int? = nil) {
        self.codec = codec; self.sampleRate = sampleRate; self.bitDepth = bitDepth; self.bitrate = bitrate
    }

    public var isLossless: Bool { codec.isLossless }

    /// "FLAC · 16-bit / 44.1 kHz", "MP3 · 320 kbps"; only what was read.
    public var label: String {
        var detail: [String] = []
        if let bitDepth, isLossless { detail.append("\(bitDepth)-bit") }
        if let sampleRate {
            let khz = Double(sampleRate) / 1000
            detail.append((khz.rounded() == khz ? String(format: "%.0f", khz) : String(format: "%.1f", khz)) + " kHz")
        }
        var text = codec.name
        if !detail.isEmpty { text += " · " + detail.joined(separator: " / ") }
        if !isLossless, let bitrate { text += " · \(bitrate) kbps" }
        return text
    }
}

public enum MusicCompleteness: String, Codable, Sendable, Hashable {
    /// As long as the catalog says the recording is.
    case complete
    /// Clearly shorter than the recording: a 30 or 60 second sample.
    case preview
    /// Not enough information to tell; never shown as complete.
    case unknown
}

/// What probing a stream established, and how.
/// (Yingxia `MusicProbeResult`, `MusicModels.swift:303-333`, 65b207d.)
/// Aloha's downloads keep their own narrower `DownloadProbe`
/// (container only); this is the server probe the playback
/// selection carries, built from the server's own entry.
public struct MusicProbeResult: Hashable, Codable, Sendable {

    public enum Evidence: String, Codable, Sendable, Hashable { case header, decoder }

    public var format: MusicAudioFormat

    /// Seconds; nil when neither the header nor the decoder said.
    public var duration: Double?

    /// Bytes in the whole file, from Content-Range or Content-Length.
    public var byteLength: Int?

    public var completeness: MusicCompleteness

    public var evidence: Set<Evidence>

    public var probedAt: Date

    public init(format: MusicAudioFormat, duration: Double?, byteLength: Int? = nil, completeness: MusicCompleteness = .unknown,
                evidence: Set<Evidence>, probedAt: Date = Date()) {
        self.format = format; self.duration = duration; self.byteLength = byteLength
        self.completeness = completeness; self.evidence = evidence; self.probedAt = probedAt
    }
}

// MARK: - Transport (Yingxia `MusicTransport` / `MusicHTTPResponse`, minimal port)
//
// Aloha has no transport abstraction. This is the smallest one
// the Subsonic client needs: a request in, a capped answer out,
// so tests can answer without a network and live answers stop
// at 16 MB. Names and shapes follow Yingxia's.

/// One HTTP answer: status, headers (lowercased names), body.
public struct MusicHTTPResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data) {
        self.status = status; self.headers = headers; self.body = body
    }
}

public protocol MusicTransport: Sendable {
    /// Sends the request; throws when the answer runs past `limit` bytes.
    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse
}

/// The transport over URLSession (`URLSession.fetchData`, the core's compat wrapper).
public struct URLSessionMusicTransport: MusicTransport {
    public var session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        let (data, response) = try await session.fetchData(for: request)
        guard data.count <= limit else { throw SourceError.invalidResponse("Subsonic response over \(limit) bytes") }
        let http = response as? HTTPURLResponse
        var headers: [String: String] = [:]
        http?.allHeaderFields.forEach { key, value in headers["\(key)".lowercased()] = "\(value)" }
        return MusicHTTPResponse(status: http?.statusCode ?? 0, headers: headers, body: data)
    }
}

// MARK: - Request construction (Yingxia `MusicHTTP`, `MusicNetwork.swift:63-86`, HEAD 1e1ac37)

/// How every Subsonic request is built: a browser's User-Agent (a script's default was turned away), no local cache,
/// and `+` percent-encoded (URLComponents leaves it alone, and servers read it as a space).
enum MusicHTTP {
    /// GD Studio turned away a script's default user agent; a browser's works everywhere.
    /// (Yingxia `MusicNetwork.swift:64-65` — the string is Yingxia's verbatim.)
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/129.0 Safari/537.36"

    static func request(_ url: URL, timeout: TimeInterval, headers: [String: String] = [:]) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    static func url(_ base: String, _ query: [(String, String)]) -> URL {
        var components = URLComponents(string: base)!
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        // URLComponents leaves "+" alone, which servers read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }
}

// MARK: - Subsonic client

/// The Subsonic REST API for one server (subsonic.org/pages/api.jsp, opensubsonic.netlify.app): JSON, or the XML that
/// older servers send, read into the same shape. Every request signs in again: a token (MD5 of the password and a
/// new salt) and the salt, or the hex-encoded password when the server refuses tokens.
/// (Yingxia `SubsonicClient`, `MusicServers.swift:246-413`, 65b207d.)
public struct SubsonicClient: Sendable {

    public let server: MusicServer

    let password: String

    let transport: any MusicTransport

    /// A new random salt per request; fixed in tests.
    var salt: @Sendable () -> String = { String(UInt64.random(in: 1 << 40 ... UInt64.max), radix: 36) }

    static let apiVersion = "1.16.1"

    static let clientName = "Aloha"

    static let timeout: TimeInterval = 15

    public init(server: MusicServer, password: String, transport: any MusicTransport = URLSessionMusicTransport()) {
        self.server = server; self.password = password; self.transport = transport
    }

    // MARK: Addresses

    func authentication(plain: Bool) -> [(String, String)] {
        var items = [("u", server.username)]
        if plain {
            items.append(("p", "enc:" + Data(password.utf8).map { String(format: "%02x", $0) }.joined()))
        } else {
            let salt = salt()
            let token = MD5.hex(password + salt)
            items += [("t", token), ("s", salt)]
        }
        return items + [("v", Self.apiVersion), ("c", Self.clientName)]
    }

    /// `<address>/rest/<method>.view?…`: `.view` is what the original Subsonic needs, and every other server takes it.
    /// (Yingxia `SubsonicClient.url`, `MusicServers.swift:160-163`, HEAD 1e1ac37 — through `MusicHTTP.url`, whose
    /// `+` → `%2B` fix URLComponents would otherwise skip.)
    func url(_ method: String, _ query: [(String, String)] = [], plain: Bool? = nil, json: Bool = true) -> URL {
        let base = server.address.hasSuffix("/") ? String(server.address.dropLast()) : server.address
        return MusicHTTP.url(base + "/rest/" + method + ".view",
                             authentication(plain: plain ?? server.plainAuth) + query + (json ? [("f", "json")] : []))
    }

    /// The song's audio at `quality`; for playing, never saved.
    public func streamURL(_ id: String, quality: MusicServerQuality) -> URL {
        url("stream", [("id", id)] + quality.parameters, json: false)
    }

    public func coverURL(_ id: String, size: Int?) -> URL {
        url("getCoverArt", [("id", id)] + (size.map { [("size", String($0))] } ?? []), json: false)
    }

    // MARK: Requests

    /// The `subsonic-response` of `method`; throws `SubsonicError` for an error answer. A server that refuses token
    /// authentication (41) is asked once more with the password.
    public func call(_ method: String, _ query: [(String, String)] = []) async throws -> [String: Any] {
        do {
            return try await send(method, query, plain: server.plainAuth)
        } catch let error as SubsonicError where error.code == SubsonicError.tokenNotSupported && !server.plainAuth {
            return try await send(method, query, plain: true)
        }
    }

    func send(_ method: String, _ query: [(String, String)], plain: Bool) async throws -> [String: Any] {
        // (Yingxia `SubsonicClient.send`, `MusicServers.swift:186-189`, HEAD 1e1ac37 — the request is
        // `MusicHTTP.request`, with its browser User-Agent and `reloadIgnoringLocalCacheData`.)
        let request = MusicHTTP.request(url(method, query, plain: plain), timeout: Self.timeout)
        let response = try await Self.withTimeout(Self.timeout) { [transport] in
            try await transport.send(request, limit: 16_000_000)
        }
        return try Self.parse(response)
    }

    /// Runs `body`, throwing `URLError(.timedOut)` when it takes longer than `seconds`.
    /// (Yingxia `MusicHTTP.withTimeout`; Aloha has no equivalent, so the race lives here.)
    private static func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw URLError(.timedOut)
            }
            guard let value = try await group.next() else { throw URLError(.timedOut) }
            group.cancelAll()
            return value
        }
    }

    static func parse(_ response: MusicHTTPResponse) throws -> [String: Any] {
        let root = try? document(response.body)
        guard let root else {
            if response.status == 401 || response.status == 403 { throw SubsonicError(code: SubsonicError.wrongCredentials, message: "") }
            throw SubsonicError(code: SubsonicError.notSubsonic, message: "HTTP \(response.status)")
        }
        if root.jsonString("status") == "ok" { return root }
        let error = subsonicOne(root["error"])
        throw SubsonicError(code: error?.jsonInt("code") ?? 0, message: error?.jsonString("message") ?? "")
    }

    /// The `subsonic-response` object, from JSON or XML.
    static func document(_ data: Data) throws -> [String: Any]? {
        let start = data.first { !($0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 || $0 == 0xEF || $0 == 0xBB || $0 == 0xBF) }
        if start == UInt8(ascii: "<") { return SubsonicXML.parse(data) }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["subsonic-response"] as? [String: Any]
    }

    /// Signs in: what the server is, whether it takes a token, and whether it has the song lyrics extension. The
    /// server as it should be saved.
    public func connect() async throws -> MusicServer {
        var server = server
        var answer: [String: Any]
        do {
            answer = try await send("ping", [], plain: server.plainAuth)
        } catch let error as SubsonicError where !server.plainAuth && (error.code == SubsonicError.tokenNotSupported || error.code == SubsonicError.wrongCredentials) {
            // LDAP accounts and some servers (LMS, older Ampache) take only the password itself; one with a wrong
            // password still fails here, the same way.
            answer = try await send("ping", [], plain: true)
            server.plainAuth = true
        }
        server.kind = answer.jsonString("type") ?? "subsonic"
        server.version = answer.jsonString("serverVersion") ?? answer.jsonString("version")
        if Self.subsonicBool(answer["openSubsonic"]) == true {
            let client = SubsonicClient(server: server, password: password, transport: transport)
            let extensions = (try? await client.call("getOpenSubsonicExtensions"))
                .map { Self.subsonicList($0["openSubsonicExtensions"]) } ?? []
            server.lyricsByID = extensions.contains { $0.jsonString("name") == "songLyrics" }
        } else {
            server.lyricsByID = false
        }
        return server
    }

    public func artists() async throws -> [MusicServerArtist] {
        Self.artists(try await call("getArtists"), server: server.id)
    }

    public func artist(_ id: String) async throws -> (artist: MusicServerArtist?, albums: [MusicCollection]) {
        let answer = try await call("getArtist", [("id", id)])
        let artist = Self.subsonicOne(answer["artist"])
        return (artist.flatMap { Self.artist($0, server: server.id) },
                Self.subsonicList(artist, "album").compactMap { Self.album($0, server: server.id) })
    }

    public enum AlbumList: String, Sendable { case newest, recent, frequent, random, starred, alphabeticalByName, alphabeticalByArtist }

    public func albums(_ list: AlbumList, size: Int = 60, offset: Int = 0) async throws -> [MusicCollection] {
        let answer = try await call("getAlbumList2", [("type", list.rawValue), ("size", String(size)), ("offset", String(offset))])
        return Self.subsonicList(Self.subsonicOne(answer["albumList2"]), "album").compactMap { Self.album($0, server: server.id) }
    }

    public func album(_ id: String) async throws -> [PlaylistTrack] {
        let answer = try await call("getAlbum", [("id", id)])
        return Self.subsonicList(Self.subsonicOne(answer["album"]), "song").compactMap { Self.track($0, server: server.id) }
    }

    public func playlists() async throws -> [MusicCollection] {
        let answer = try await call("getPlaylists")
        return Self.subsonicList(Self.subsonicOne(answer["playlists"]), "playlist").compactMap { Self.playlist($0, server: server.id) }
    }

    public func playlist(_ id: String) async throws -> [PlaylistTrack] {
        let answer = try await call("getPlaylist", [("id", id)])
        return Self.subsonicList(Self.subsonicOne(answer["playlist"]), "entry").compactMap { Self.track($0, server: server.id) }
    }

    public struct Results: Sendable {
        public var songs: [PlaylistTrack] = []
        public var albums: [MusicCollection] = []
        public var artists: [MusicServerArtist] = []
        public init() {}
    }

    public func starred() async throws -> Results {
        Self.results(Self.subsonicOne(try await call("getStarred2")["starred2"]), server: server.id)
    }

    public func search(_ query: String, songs: Int = 40, albums: Int = 20, artists: Int = 20) async throws -> Results {
        let answer = try await call("search3", [("query", query), ("songCount", String(songs)), ("albumCount", String(albums)), ("artistCount", String(artists))])
        return Self.results(Self.subsonicOne(answer["searchResult3"]), server: server.id)
    }

    public func randomSongs(_ size: Int = 50) async throws -> [PlaylistTrack] {
        let answer = try await call("getRandomSongs", [("size", String(size))])
        return Self.subsonicList(Self.subsonicOne(answer["randomSongs"]), "song").compactMap { Self.track($0, server: server.id) }
    }

    /// The song's own entry: its format, for the player's label.
    public func song(_ id: String) async throws -> [String: Any]? {
        Self.subsonicOne(try await call("getSong", [("id", id)])["song"])
    }

    public func star(_ id: String, _ on: Bool) async throws {
        _ = try await call(on ? "star" : "unstar", [("id", id)])
    }

    /// `submission` false says it is playing now; true counts the play (at about half the song).
    public func scrobble(_ id: String, submission: Bool, at time: Date = Date()) async throws {
        _ = try await call("scrobble", [("id", id), ("submission", submission ? "true" : "false"),
                                        ("time", String(Int64(time.timeIntervalSince1970 * 1000)))])
    }

    /// The server's lyrics for the song: OpenSubsonic's structured ones when it has the extension, else the classic
    /// `getLyrics` by artist and title.
    public func lyrics(songID: String, artist: String, title: String) async -> Lyrics? {
        if server.lyricsByID, let answer = try? await call("getLyricsBySongId", [("id", songID)]),
           let found = Self.structuredLyrics(Self.subsonicOne(answer["lyricsList"]), source: server.displayName) {
            return found
        }
        guard !title.isEmpty, let answer = try? await call("getLyrics", [("artist", artist), ("title", title)]) else { return nil }
        return Self.plainLyrics(Self.subsonicOne(answer["lyrics"]), source: server.displayName)
    }

    // MARK: Reading answers

    /// A server's song as a track. Its song ID is the server's ID and the song's (`MusicServerRef`).
    /// (Yingxia `MusicServers.swift:593-617`; `artists` join with " / " as the catalogs do — Aloha's
    /// `PlaylistTrack.artist` holds one display string, not an array.)
    static func track(_ song: [String: Any], server: String) -> PlaylistTrack? {
        guard let id = song.jsonString("id"), !id.isEmpty,
              let title = song.jsonString("title") ?? song.jsonString("name"), !title.isEmpty else { return nil }
        // Video entries a server lists among songs (Subsonic's `isVideo`) play nowhere here.
        if subsonicBool(song["isVideo"]) == true || subsonicBool(song["isDir"]) == true { return nil }
        let named = subsonicList(song["artists"]).compactMap { $0.jsonString("name") }.filter { !$0.isEmpty }
        let artists = named.isEmpty ? (song.jsonString("artist")).map { [$0] } ?? [] : named
        let ref = MusicServerRef.encode(server: server, id: id)
        var albumIDs: [MusicPlatform: String]?
        if let album = song.jsonString("albumId"), !album.isEmpty { albumIDs = [.server: MusicServerRef.encode(server: server, id: album)] }
        return PlaylistTrack(
            videoId: ref, title: title,
            artist: artists.isEmpty ? nil : artists.joined(separator: " / "),
            durationSeconds: song.jsonDouble("duration").flatMap { $0 > 0 ? $0 : nil },
            coverURLString: song.jsonString("coverArt").flatMap { MusicOwnArtwork.server(server, cover: $0)?.absoluteString },
            catalogIDs: [.server: ref],
            album: song.jsonString("album").flatMap { $0.isEmpty ? nil : $0 },
            albumIDs: albumIDs,
            year: song.jsonInt("year").flatMap { $0 > 0 ? $0 : nil })
    }

    static func album(_ album: [String: Any], server: String) -> MusicCollection? {
        guard let id = album.jsonString("id"), !id.isEmpty,
              let title = album.jsonString("name") ?? album.jsonString("title"), !title.isEmpty else { return nil }
        return MusicCollection(kind: .album, platform: .server, collectionID: MusicServerRef.encode(server: server, id: id), title: title,
                               subtitle: album.jsonString("displayArtist") ?? album.jsonString("artist"),
                               artworkURLString: album.jsonString("coverArt").flatMap { MusicOwnArtwork.server(server, cover: $0)?.absoluteString },
                               trackCount: album.jsonInt("songCount"),
                               year: album.jsonInt("year").flatMap { $0 > 0 ? String($0) : nil })
    }

    static func playlist(_ list: [String: Any], server: String) -> MusicCollection? {
        guard let id = list.jsonString("id"), !id.isEmpty, let title = list.jsonString("name"), !title.isEmpty else { return nil }
        return MusicCollection(kind: .playlist, platform: .server, collectionID: MusicServerRef.encode(server: server, id: id), title: title,
                               subtitle: list.jsonString("owner"),
                               artworkURLString: list.jsonString("coverArt").flatMap { MusicOwnArtwork.server(server, cover: $0)?.absoluteString },
                               trackCount: list.jsonInt("songCount"))
    }

    static func artist(_ artist: [String: Any], server: String) -> MusicServerArtist? {
        guard let id = artist.jsonString("id"), !id.isEmpty, let name = artist.jsonString("name"), !name.isEmpty else { return nil }
        return MusicServerArtist(id: id, name: name, albumCount: artist.jsonInt("albumCount"),
                                 artwork: artist.jsonString("coverArt").flatMap { MusicOwnArtwork.server(server, cover: $0) })
    }

    /// `getArtists`: an index of letters, each with its artists, in the server's order.
    static func artists(_ answer: [String: Any], server: String) -> [MusicServerArtist] {
        subsonicList(subsonicOne(answer["artists"]), "index").flatMap {
            subsonicList($0["artist"]).compactMap { artist($0, server: server) }
        }
    }

    static func results(_ answer: [String: Any]?, server: String) -> Results {
        var results = Results()
        results.songs = subsonicList(answer, "song").compactMap { track($0, server: server) }
        results.albums = subsonicList(answer, "album").compactMap { album($0, server: server) }
        results.artists = subsonicList(answer, "artist").compactMap { artist($0, server: server) }
        return results
    }

    /// OpenSubsonic's `lyricsList`: the first synced entry, else the first; written as LRC and read like any lyrics.
    static func structuredLyrics(_ list: [String: Any]?, source: String) -> Lyrics? {
        let entries = subsonicList(list, "structuredLyrics")
        guard let entry = entries.first(where: { subsonicBool($0["synced"]) == true }) ?? entries.first else { return nil }
        let lines = subsonicList(entry, "line")
        let synced = subsonicBool(entry["synced"]) == true
        // `offset` (ms) moves every line: positive shows them later.
        let offset = entry.jsonDouble("offset") ?? 0
        let text = lines.map { line -> String in
            let value = line.jsonString("value") ?? ""
            guard synced, let start = line.jsonDouble("start") else { return value }
            let ms = max(0, start + offset)
            return String(format: "[%02d:%02d.%02d]", Int(ms) / 60_000, Int(ms) / 1000 % 60, Int(ms) / 10 % 100) + value
        }.joined(separator: "\n")
        let (parsed, parsedSynced) = LyricParser.parseLRCWithSync(text)
        guard !parsed.isEmpty else { return nil }
        return Lyrics(lines: parsed, sourceLabel: source, synced: parsedSynced)
    }

    static func plainLyrics(_ lyrics: [String: Any]?, source: String) -> Lyrics? {
        guard let text = lyrics?.jsonString("value"), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let (parsed, synced) = LyricParser.parseLRCWithSync(text)
        guard !parsed.isEmpty else { return nil }
        return Lyrics(lines: parsed, sourceLabel: source, synced: synced)
    }

    /// The format a song's entry gives, as the player labels it: suffix, sample rate, bit depth, bit rate.
    static func format(_ song: [String: Any]?, quality: MusicServerQuality) -> MusicAudioFormat {
        if let bitrate = quality.bitrate { return MusicAudioFormat(codec: .mp3, bitrate: bitrate) }
        let codec = MusicOwnPlayback.codec(suffix: song?.jsonString("suffix") ?? "")
        let depth = song.flatMap { $0.jsonInt("bitDepth") }.flatMap { $0 > 0 ? $0 : nil }
        return MusicAudioFormat(codec: codec,
                                sampleRate: song.flatMap { $0.jsonInt("samplingRate") }.flatMap { $0 > 0 ? $0 : nil },
                                bitDepth: codec.isLossless ? depth : nil,
                                bitrate: codec.isLossless ? nil : song.flatMap { $0.jsonInt("bitRate") }.flatMap { $0 > 0 ? $0 : nil })
    }

    // MARK: Subsonic value shapes (Yingxia `JSONValue.subsonicList/subsonicOne/subsonicBool`, `MusicServers.swift:838-888`)

    /// A Subsonic list: JSON gives an array (or, from some servers, one object for one item); XML gives elements.
    static func subsonicList(_ value: Any?) -> [[String: Any]] {
        switch value {
        case let items as [Any]: items.compactMap { $0 as? [String: Any] }
        case let item as [String: Any]: [item]
        default: []
        }
    }

    /// A Subsonic list under a key of an object (or [] when the object is missing).
    static func subsonicList(_ dict: [String: Any]?, _ key: String) -> [[String: Any]] {
        guard let dict else { return [] }
        return subsonicList(dict[key])
    }

    /// A Subsonic object, which XML reads as a one-element list.
    static func subsonicOne(_ value: Any?) -> [String: Any]? {
        switch value {
        case let item as [String: Any]: item
        case let items as [Any]: items.first as? [String: Any]
        default: nil
        }
    }

    /// A Subsonic object under a key (or nil when the object is missing).
    static func subsonicOne(_ dict: [String: Any]?, _ key: String) -> [String: Any]? {
        guard let dict else { return nil }
        return subsonicOne(dict[key])
    }

    static func subsonicBool(_ value: Any?) -> Bool? {
        switch value {
        case let value as Bool: value
        case let text as String: text == "true" ? true : text == "false" ? false : nil
        case let number as NSNumber: number.intValue != 0
        default: nil
        }
    }
}

// MARK: - Scrobble timing

/// When a play counts: at half the song, or four minutes into a long one, as Last.fm counts plays.
/// (Yingxia `MusicServerScrobble`, `MusicServers.swift:773-785`, 65b207d.)
public enum MusicServerScrobble {
    public static func isDue(position: Double, duration: Double?) -> Bool {
        guard position.isFinite, position > 0 else { return false }
        guard let duration, duration > 0 else { return position >= 240 }
        return position >= min(duration / 2, 240)
    }
}

// MARK: - Star sync

/// Liked Songs and a server's starred songs kept as one. `known` is what the server had starred when last
/// asked, so a change on either side since then can be told from one on the other: starred elsewhere since is liked
/// here, unstarred elsewhere is unliked here, and a like here that didn't reach the server is sent again.
/// A sync never unstars: a starred song missing from Liked Songs may be another profile's, or Liked Songs from
/// before a reset, and unliking here is sent the moment it happens (`MusicServerLibrary.setStarred`).
/// (Yingxia `MusicServerStars`, `MusicServers.swift:419-443`, HEAD 1e1ac37 — there is no `unstar` in the plan.)
public enum MusicServerStars {

    public struct Plan: Equatable, Sendable {
        public var likeHere: Set<String> = []
        public var unlikeHere: Set<String> = []
        public var star: Set<String> = []
        /// What the server has starred once the plan is carried out.
        public var known: Set<String> = []
    }

    public static func reconcile(server: Set<String>, liked: Set<String>, known: Set<String>) -> Plan {
        var plan = Plan()
        for id in server.subtracting(liked) where !known.contains(id) { plan.likeHere.insert(id) }
        for id in liked.subtracting(server) {
            if known.contains(id) { plan.unlikeHere.insert(id) } else { plan.star.insert(id) }
        }
        plan.known = server.union(plan.star)
        return plan
    }
}

// MARK: - Subsonic XML

/// Subsonic's XML answer in the JSON answer's shape: an element's attributes are its fields, its child elements
/// lists by name, and text content `value` (as `getLyrics` has it).
/// (Yingxia `SubsonicXML`, `MusicServers.swift:895-959`, 65b207d; `FoundationXML` on Linux, Foundation elsewhere.)
enum SubsonicXML {

    static func parse(_ data: Data) -> [String: Any]? {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), let root = reader.root else { return nil }
        return root
    }

    private final class Reader: NSObject, XMLParserDelegate {
        struct Element { var fields: [String: Any]; var children: [String: [[String: Any]]] = [:]; var text = "" }

        var stack: [(name: String, element: Element)] = []

        var root: [String: Any]?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            stack.append((name, Element(fields: attributes.mapValues { $0 as Any })))
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard !stack.isEmpty else { return }
            stack[stack.count - 1].element.text += string
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard let (_, element) = stack.popLast() else { return }
            var fields = element.fields
            for (child, items) in element.children { fields[child] = items }
            let text = element.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { fields["value"] = element.text }
            let value = fields
            if stack.isEmpty { root = value; return }
            stack[stack.count - 1].element.children[name, default: []].append(value)
        }
    }
}
