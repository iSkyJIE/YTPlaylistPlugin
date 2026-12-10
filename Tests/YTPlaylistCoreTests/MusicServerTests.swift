import Foundation
import XCTest
@testable import AlohaCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Subsonic engine (Wave 2A): MusicServer / SubsonicClient /
// MusicServerLibrary / MusicServerCatalog. Pure mapping and
// stub-transport tests run everywhere; the two live tests at
// the bottom are gated on YTPLAYLIST_LIVE_SUBSONIC
// (addr|user|pass) exactly like LiveVerificationTests gates
// on its env vars — skipped unless it is set.

final class MusicServerTests: XCTestCase {

    // MARK: Helpers

    /// A transport answering from a handler, recording requests.
    private final class StubTransport: MusicTransport, @unchecked Sendable {
        var handler: @Sendable (URLRequest) throws -> MusicHTTPResponse
        private let lock = NSLock()
        private(set) var requests: [URLRequest] = []

        init(handler: @escaping @Sendable (URLRequest) throws -> MusicHTTPResponse) { self.handler = handler }

        func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
            lock.withLock { requests.append(request) }
            return try handler(request)
        }

        func paths() -> [String] { lock.withLock { requests.compactMap { $0.url?.path } } }
        func queries() -> [String] { lock.withLock { requests.compactMap { $0.url?.query } } }
    }

    /// A counter a stub handler can share across requests.
    private final class CallCount: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func next() -> Int { lock.withLock { count += 1; return count } }
    }

    /// Passwords in memory (the Keychain throws `.unavailable` on Linux).
    private final class MemoryPasswords: MusicServerPasswordStore, @unchecked Sendable {
        private let lock = NSLock()
        private var store: [String: String] = [:]
        func passwords() -> [String: String] { lock.withLock { store } }
        func password(for serverID: String) -> String? { lock.withLock { store[serverID] } }
        func setPassword(_ password: String?, for serverID: String) throws {
            lock.withLock {
                if let password, !password.isEmpty { store[serverID] = password } else { store.removeValue(forKey: serverID) }
            }
        }
        func removeAll() throws { lock.withLock { store.removeAll() } }
    }

    /// A Subsonic "ok" answer body.
    private func subsonicOK(_ inner: [String: Any] = [:]) -> [String: Any] {
        var response: [String: Any] = ["status": "ok", "version": "1.16.1"]
        for (key, value) in inner { response[key] = value }
        return ["subsonic-response": response]
    }

    private func jsonResponse(_ object: [String: Any], status: Int = 200) -> MusicHTTPResponse {
        let data = try! JSONSerialization.data(withJSONObject: object)
        return MusicHTTPResponse(status: status, headers: ["content-type": "application/json"], body: data)
    }

    /// A transport answering `ping` (and, when the ping says
    /// OpenSubsonic, the extensions call) with the given server.
    private func pingTransport(kind: String = "navidrome", version: String = "0.55.0", openSubsonic: Bool = false) -> StubTransport {
        StubTransport { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("ping.view") {
                return self.jsonResponse(self.subsonicOK(["type": kind, "serverVersion": version, "openSubsonic": openSubsonic]))
            }
            if path.hasSuffix("getOpenSubsonicExtensions.view") {
                return self.jsonResponse(self.subsonicOK(["openSubsonicExtensions": [["name": "songLyrics", "versions": [1]]]]))
            }
            throw SourceError.noResource
        }
    }

    private func makeLibrary(transport: any MusicTransport, passwords: MemoryPasswords = MemoryPasswords()) throws -> (MusicServerLibrary, MemoryPasswords, Database, URL) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aloha-server-test-\(UUID().uuidString).sqlite")
        let db = try Database(url: url, disposable: false, migrations: MusicOwnLibraries.migrations)
        return (MusicServerLibrary(database: db, passwords: passwords, transport: transport), passwords, db, url)
    }

    private func queryItems(_ url: URL) -> [URLQueryItem] {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    }

    // MARK: Server model

    func testMusicServerNormalizedAddress() {
        XCTAssertEqual(MusicServer.normalized(address: "192.168.1.2:4533"), "http://192.168.1.2:4533")
        XCTAssertEqual(MusicServer.normalized(address: "http://192.168.1.2:4533/rest"), "http://192.168.1.2:4533")
        XCTAssertEqual(MusicServer.normalized(address: "https://example.com/rest/ping.view"), "https://example.com")
        XCTAssertEqual(MusicServer.normalized(address: "http://example.com/music/"), "http://example.com/music")
        XCTAssertEqual(MusicServer.normalized(address: "  example.com  "), "http://example.com")
        XCTAssertNil(MusicServer.normalized(address: ""))
        XCTAssertNil(MusicServer.normalized(address: "http://exa mple.com"))
        XCTAssertNil(MusicServer.normalized(address: "http:///"))
    }

    func testMusicServerDisplayNameAndSummary() {
        XCTAssertEqual(MusicServer(address: "http://10.0.0.5:4533", username: "u").displayName, "10.0.0.5")
        XCTAssertEqual(MusicServer(name: "Home", address: "http://10.0.0.5:4533", username: "u").displayName, "Home")
        XCTAssertEqual(MusicServer(name: "  ", address: "http://10.0.0.5:4533", username: "u").displayName, "10.0.0.5")
        XCTAssertEqual(MusicServer(address: "http://10.0.0.5:4533", username: "u", kind: "navidrome", version: "0.55.0").summary, "Navidrome 0.55.0")
        XCTAssertEqual(MusicServer(address: "http://10.0.0.5:4533", username: "u", kind: "gonic").summary, "Gonic")
        XCTAssertEqual(MusicServer(address: "http://10.0.0.5:4533", username: "u", kind: "navidrome", version: "0.55.0 (abc)").summary, "Navidrome 0.55.0")
        XCTAssertEqual(MusicServer(address: "http://10.0.0.5:4533", username: "u").summary, "10.0.0.5")
    }

    func testMusicServerQualityParameters() {
        XCTAssertEqual(MusicServerQuality.original.parameters.map { "\($0.0)=\($0.1)" }, ["format=raw"])
        XCTAssertEqual(MusicServerQuality.mp3_320.parameters.map { "\($0.0)=\($0.1)" }, ["format=mp3", "maxBitRate=320"])
        XCTAssertEqual(MusicServerQuality.mp3_192.parameters.map { "\($0.0)=\($0.1)" }, ["format=mp3", "maxBitRate=192"])
        XCTAssertEqual(MusicServerQuality.mp3_128.bitrate, 128)
        XCTAssertNil(MusicServerQuality.original.bitrate)
        XCTAssertEqual(MusicServerQuality.original.name, "Original File")
        XCTAssertEqual(MusicServerQuality.mp3_320.name, "MP3 · 320 kbps")
    }

    func testSubsonicErrorTexts() {
        XCTAssertEqual(SubsonicError(code: 40, message: "").errorDescription, "The user name or password is wrong.")
        XCTAssertEqual(SubsonicError(code: 50, message: "").errorDescription, "This account isn't allowed to do that on the server.")
        XCTAssertEqual(SubsonicError(code: 70, message: "").errorDescription, "The server no longer has it.")
        XCTAssertEqual(SubsonicError(code: -1, message: "").errorDescription, "No music server answered at this address. Check the address and port.")
        XCTAssertEqual(SubsonicError(code: 99, message: "Custom").errorDescription, "Custom")
        XCTAssertEqual(SubsonicError(code: 99, message: "").errorDescription, "The server answered with an error (99).")
    }

    // MARK: Client addresses + auth

    func testSubsonicAuthTokenAndPlain() {
        let server = MusicServer(address: "http://10.0.0.5:4533", username: "jack")
        var client = SubsonicClient(server: server, password: "pw", transport: StubTransport { _ in throw SourceError.noResource })
        client.salt = { "s4lt" }
        let query = queryItems(client.url("ping"))
        XCTAssertEqual(query.first { $0.name == "u" }?.value, "jack")
        XCTAssertEqual(query.first { $0.name == "t" }?.value, MD5.hex("pws4lt"))
        XCTAssertEqual(query.first { $0.name == "s" }?.value, "s4lt")
        XCTAssertEqual(query.first { $0.name == "v" }?.value, "1.16.1")
        XCTAssertEqual(query.first { $0.name == "c" }?.value, "Aloha")
        XCTAssertEqual(query.first { $0.name == "f" }?.value, "json")
        // Plain auth: hex password, no token.
        let plain = queryItems(client.url("ping", plain: true))
        XCTAssertEqual(plain.first { $0.name == "p" }?.value, "enc:7077")
        XCTAssertNil(plain.first { $0.name == "t" })
        XCTAssertNil(plain.first { $0.name == "s" })
    }

    func testSubsonicStreamAndCoverURLs() {
        let client = SubsonicClient(
            server: MusicServer(address: "http://10.0.0.5:4533/music", username: "u"), password: "pw",
            transport: StubTransport { _ in throw SourceError.noResource })
        let stream = client.streamURL("42", quality: .original)
        XCTAssertTrue(stream.absoluteString.contains("/music/rest/stream.view"))
        XCTAssertTrue((stream.query ?? "").contains("format=raw"))
        XCTAssertFalse((stream.query ?? "").contains("f=json"))
        let transcoded = client.streamURL("42", quality: .mp3_192)
        XCTAssertTrue((transcoded.query ?? "").contains("format=mp3"))
        XCTAssertTrue((transcoded.query ?? "").contains("maxBitRate=192"))
        let cover = client.coverURL("cov-1", size: 600)
        XCTAssertTrue(cover.absoluteString.contains("/music/rest/getCoverArt.view"))
        XCTAssertTrue((cover.query ?? "").contains("size=600"))
        XCTAssertFalse((cover.query ?? "").contains("f=json"))
    }

    // MARK: Parsing (JSON + XML into the same shape)

    func testSubsonicParse() throws {
        let ok = try SubsonicClient.parse(jsonResponse(subsonicOK(["type": "navidrome"])))
        XCTAssertEqual(ok.jsonString("type"), "navidrome")
        let failed = jsonResponse(["subsonic-response": ["status": "failed", "version": "1.16.1",
                                                         "error": ["code": 40, "message": "Wrong username or password"]]])
        XCTAssertThrowsError(try SubsonicClient.parse(failed)) { error in
            XCTAssertEqual((error as? SubsonicError)?.code, 40)
            XCTAssertEqual((error as? SubsonicError)?.message, "Wrong username or password")
        }
        // 401 with a body that is not Subsonic at all → wrong credentials.
        let unauthorized = MusicHTTPResponse(status: 401, headers: [:], body: Data("nope".utf8))
        XCTAssertThrowsError(try SubsonicClient.parse(unauthorized)) { error in
            XCTAssertEqual((error as? SubsonicError)?.code, SubsonicError.wrongCredentials)
        }
        // Any other status with a body that is not Subsonic → not Subsonic.
        let serverError = MusicHTTPResponse(status: 500, headers: [:], body: Data("nope".utf8))
        XCTAssertThrowsError(try SubsonicClient.parse(serverError)) { error in
            XCTAssertEqual((error as? SubsonicError)?.code, SubsonicError.notSubsonic)
        }
    }

    func testSubsonicDocumentXML() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <subsonic-response xmlns="http://subsonic.org/restapi" status="ok" version="1.16.1">
          <albumList2><album id="a1" name="Album" artist="Artist" songCount="3" coverArt="al-1"/></albumList2>
        </subsonic-response>
        """
        let root = try SubsonicClient.document(Data(xml.utf8))
        XCTAssertEqual(root?.jsonString("status"), "ok")
        let albums = SubsonicClient.subsonicList(SubsonicClient.subsonicOne(root, "albumList2"), "album")
        XCTAssertEqual(albums.count, 1)
        XCTAssertEqual(albums[0].jsonString("name"), "Album")
        XCTAssertEqual(albums[0].jsonInt("songCount"), 3)
        // The same shape the JSON path reads: the mapped album matches.
        XCTAssertEqual(SubsonicClient.album(albums[0], server: "srv")?.title, "Album")
        // An XML error answer throws the same code as JSON.
        let errorXML = """
        <subsonic-response status="failed" version="1.16.1"><error code="40" message="Wrong username or password"/></subsonic-response>
        """
        let response = MusicHTTPResponse(status: 200, headers: ["content-type": "text/xml"], body: Data(errorXML.utf8))
        XCTAssertThrowsError(try SubsonicClient.parse(response)) { error in
            XCTAssertEqual((error as? SubsonicError)?.code, 40)
        }
    }

    func testSubsonicCallRetriesTokenOnceWithPlainAuth() async throws {
        let count = CallCount()
        let transport = StubTransport { request in
            if count.next() == 1 {
                return self.jsonResponse(["subsonic-response": ["status": "failed", "version": "1.16.1",
                                                                "error": ["code": 41, "message": "Token authentication not supported"]]])
            }
            return self.jsonResponse(self.subsonicOK(["type": "gonic"]))
        }
        let client = SubsonicClient(server: MusicServer(address: "http://10.0.0.5:4533", username: "u"), password: "pw", transport: transport)
        let answer = try await client.call("ping")
        XCTAssertEqual(answer.jsonString("type"), "gonic")
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertFalse(transport.queries()[0].contains("p=enc:"))
        XCTAssertTrue(transport.queries()[1].contains("p=enc:"))
    }

    // MARK: Mapping

    func testSubsonicTrackMapping() {
        let song: [String: Any] = ["id": "42", "title": "Song", "artist": "Solo", "album": "Al", "albumId": "al1",
                                   "duration": 200, "coverArt": "cov-1", "year": 2020]
        let track = SubsonicClient.track(song, server: "srv")
        XCTAssertEqual(track?.videoId, "srv/42")
        XCTAssertEqual(track?.catalogIDs?[.server], "srv/42")
        XCTAssertEqual(track?.artist, "Solo")
        XCTAssertEqual(track?.album, "Al")
        XCTAssertEqual(track?.durationSeconds, 200)
        XCTAssertEqual(track?.coverURLString, "yingxia-music://server/srv/cov-1")
        XCTAssertEqual(track?.year, 2020)
        XCTAssertEqual(track?.albumIDs?[.server], "srv/al1")
        XCTAssertNil(track?.source) // PlaylistSource has no .server case; identity rides on catalogIDs[.server].
        // The artists array wins over the single artist string.
        let duo: [String: Any] = ["id": "43", "title": "Duet", "artists": [["name": "A"], ["name": "B"]]]
        XCTAssertEqual(SubsonicClient.track(duo, server: "srv")?.artist, "A / B")
        // Video and directory entries are skipped.
        XCTAssertNil(SubsonicClient.track(["id": "44", "title": "V", "isVideo": true], server: "srv"))
        XCTAssertNil(SubsonicClient.track(["id": "45", "title": "D", "isDir": true], server: "srv"))
        XCTAssertNil(SubsonicClient.track(["id": "46"], server: "srv"))
    }

    func testSubsonicCollectionMapping() {
        let album = SubsonicClient.album(["id": "al1", "name": "Alb", "displayArtist": "A", "coverArt": "c1", "songCount": 9, "year": 2019], server: "srv")
        XCTAssertEqual(album?.kind, .album)
        XCTAssertEqual(album?.platform, .server)
        XCTAssertEqual(album?.collectionID, "srv/al1")
        XCTAssertEqual(album?.subtitle, "A")
        XCTAssertEqual(album?.trackCount, 9)
        XCTAssertEqual(album?.year, "2019")
        XCTAssertEqual(album?.artworkURLString, "yingxia-music://server/srv/c1")
        let list = SubsonicClient.playlist(["id": "pl1", "name": "Mix", "owner": "jack", "songCount": 4], server: "srv")
        XCTAssertEqual(list?.kind, .playlist)
        XCTAssertEqual(list?.subtitle, "jack")
        XCTAssertEqual(list?.collectionID, "srv/pl1")
        let artist = SubsonicClient.artist(["id": "ar1", "name": "Singer", "albumCount": 3, "coverArt": "c2"], server: "srv")
        XCTAssertEqual(artist?.name, "Singer")
        XCTAssertEqual(artist?.albumCount, 3)
        XCTAssertEqual(artist?.artwork?.absoluteString, "yingxia-music://server/srv/c2")
        XCTAssertNil(SubsonicClient.album(["id": "x"], server: "srv"))
        XCTAssertNil(SubsonicClient.playlist(["id": "x"], server: "srv"))
    }

    func testSubsonicLyricsAndFormat() {
        // The first synced entry wins, offset in ms moves every line later.
        let list: [String: Any] = ["structuredLyrics": [
            ["synced": false, "line": [["value": "Plain"]]],
            ["synced": true, "offset": 500, "line": [["value": "Hello", "start": 1000], ["value": "World", "start": 5000]]],
        ]]
        let lyrics = SubsonicClient.structuredLyrics(list, source: "Home")
        XCTAssertEqual(lyrics?.lines.map(\.text), ["Hello", "World"])
        XCTAssertEqual(lyrics?.lines[0].time, 1.5)
        XCTAssertEqual(lyrics?.lines[1].time, 5.5)
        XCTAssertEqual(lyrics?.sourceLabel, "Home")
        XCTAssertEqual(lyrics?.synced, true)
        XCTAssertNil(SubsonicClient.structuredLyrics([:], source: "Home"))
        let plain = SubsonicClient.plainLyrics(["value": "[00:01.00]Hi\n[00:05.00]There"], source: "Home")
        XCTAssertEqual(plain?.lines.map(\.text), ["Hi", "There"])
        XCTAssertNil(SubsonicClient.plainLyrics(["value": "   "], source: "Home"))

        XCTAssertEqual(SubsonicClient.format(nil, quality: .mp3_320), MusicAudioFormat(codec: .mp3, bitrate: 320))
        let flac = SubsonicClient.format(["suffix": "flac", "samplingRate": 44100, "bitDepth": 16, "bitRate": 900], quality: .original)
        XCTAssertEqual(flac.codec, .flac)
        XCTAssertEqual(flac.sampleRate, 44100)
        XCTAssertEqual(flac.bitDepth, 16)
        XCTAssertNil(flac.bitrate)
        XCTAssertEqual(flac.label, "FLAC · 16-bit / 44.1 kHz")
        let mp3 = SubsonicClient.format(["suffix": "mp3", "bitRate": 192], quality: .original)
        XCTAssertEqual(mp3.label, "MP3 · 192 kbps")
        XCTAssertNil(mp3.bitDepth)
    }

    func testServerScrobbleDue() {
        XCTAssertFalse(MusicServerScrobble.isDue(position: 0, duration: 300))
        XCTAssertFalse(MusicServerScrobble.isDue(position: 100, duration: 300))
        XCTAssertTrue(MusicServerScrobble.isDue(position: 150, duration: 300))
        XCTAssertTrue(MusicServerScrobble.isDue(position: 240, duration: 1000))
        XCTAssertFalse(MusicServerScrobble.isDue(position: 239, duration: nil))
        XCTAssertTrue(MusicServerScrobble.isDue(position: 240, duration: nil))
    }

    func testServerStarsReconcile() {
        // Server-starred but unliked here: unknown → like here, known → nothing
        // (a sync never unstars, Yingxia `MusicServers.swift:424-443`).
        // Liked here but unstarred there: known → unlike here, else star on server.
        var plan = MusicServerStars.reconcile(server: ["a", "b"], liked: ["b", "c"], known: ["a"])
        XCTAssertEqual(plan.likeHere, [])
        XCTAssertEqual(plan.star, ["c"])
        XCTAssertEqual(plan.unlikeHere, [])
        XCTAssertEqual(plan.known, ["a", "b", "c"])
        plan = MusicServerStars.reconcile(server: ["a"], liked: [], known: [])
        XCTAssertEqual(plan.likeHere, ["a"])
        XCTAssertEqual(plan.known, ["a"])
        plan = MusicServerStars.reconcile(server: [], liked: ["a"], known: ["a"])
        XCTAssertEqual(plan.unlikeHere, ["a"])
        XCTAssertEqual(plan.known, [])
        plan = MusicServerStars.reconcile(server: [], liked: [], known: [])
        XCTAssertEqual(plan, MusicServerStars.Plan())
    }

    func testProviderOwnName() {
        XCTAssertEqual(MusicProviderID.local.ownName, "Local Music")
        XCTAssertNil(MusicProviderID(rawValue: "qq").ownName)
        // The server branch reads MusicServerLibrary.shared (the real
        // database); it is not covered here — see the report.
    }
}

extension MusicServerTests {

    // MARK: Library — save / update / remove

    func testLibrarySaveConnectsThenStores() async throws {
        let (library, passwords, _, url) = try makeLibrary(transport: pingTransport(openSubsonic: true))
        defer { Database.remove(url) }
        let server = MusicServer(name: "Home", address: "192.168.1.2:4533/rest", username: " jack ", plainAuth: false)
        let saved = try await library.save(server, password: "secret")
        XCTAssertEqual(saved.address, "http://192.168.1.2:4533")
        XCTAssertEqual(saved.username, "jack")
        XCTAssertEqual(saved.kind, "navidrome")
        XCTAssertEqual(saved.version, "0.55.0")
        XCTAssertTrue(saved.lyricsByID)
        XCTAssertEqual(library.servers.count, 1)
        XCTAssertEqual(passwords.password(for: saved.id), "secret")
        XCTAssertNotNil(library.client(saved.id))
    }

    func testLibrarySaveFallsBackToPlainAuth() async throws {
        let count = CallCount()
        let transport = StubTransport { request in
            let path = request.url?.path ?? ""
            guard path.hasSuffix("ping.view") else { throw SourceError.noResource }
            if count.next() == 1 {
                return self.jsonResponse(["subsonic-response": ["status": "failed", "version": "1.16.1",
                                                                "error": ["code": 41, "message": "Token authentication not supported"]]])
            }
            return self.jsonResponse(self.subsonicOK(["type": "lms", "serverVersion": "1.0"]))
        }
        let (library, _, _, url) = try makeLibrary(transport: transport)
        defer { Database.remove(url) }
        let saved = try await library.save(MusicServer(address: "http://10.0.0.5:4533", username: "u"), password: "pw")
        XCTAssertTrue(saved.plainAuth)
        XCTAssertEqual(saved.kind, "lms")
    }

    func testLibrarySaveFailureSavesNothing() async throws {
        let transport = StubTransport { request in
            guard (request.url?.path ?? "").hasSuffix("ping.view") else { throw SourceError.noResource }
            return self.jsonResponse(["subsonic-response": ["status": "failed", "version": "1.16.1",
                                                            "error": ["code": 40, "message": "Wrong username or password"]]])
        }
        let (library, passwords, _, url) = try makeLibrary(transport: transport)
        defer { Database.remove(url) }
        let server = MusicServer(address: "http://10.0.0.5:4533", username: "u")
        do {
            _ = try await library.save(server, password: "wrong")
            XCTFail("save should throw")
        } catch let error as SubsonicError {
            XCTAssertEqual(error.code, 40)
        }
        XCTAssertTrue(library.servers.isEmpty)
        XCTAssertNil(passwords.password(for: server.id))
        XCTAssertNil(library.client(server.id))
    }

    func testLibrarySaveResetsPlainAuthOnAddressChange() async throws {
        let (library, _, _, url) = try makeLibrary(transport: pingTransport())
        defer { Database.remove(url) }
        let saved = try await library.save(
            MusicServer(address: "http://10.0.0.5:4533", username: "u", plainAuth: true), password: "pw")
        XCTAssertTrue(saved.plainAuth)
        var moved = saved
        moved.address = "http://10.0.0.6:4533"
        let movedSaved = try await library.save(moved, password: "pw")
        XCTAssertFalse(movedSaved.plainAuth)
    }

    func testLibraryUpdateNeedsNoSignIn() async throws {
        let transport = pingTransport()
        let (library, _, _, url) = try makeLibrary(transport: transport)
        defer { Database.remove(url) }
        var saved = try await library.save(MusicServer(address: "http://10.0.0.5:4533", username: "u"), password: "pw")
        XCTAssertEqual(transport.requests.count, 1)
        saved.name = "Renamed"
        saved.quality = .mp3_128
        library.update(saved)
        XCTAssertEqual(library.servers.first?.name, "Renamed")
        XCTAssertEqual(library.servers.first?.quality, .mp3_128)
        XCTAssertEqual(transport.requests.count, 1)
        library.update(MusicServer(id: "nobody", address: "http://10.0.0.9:4533", username: "u"))
        XCTAssertEqual(library.servers.count, 1)
    }

    func testLibraryRemoveDeletesStarsAndPassword() async throws {
        let (library, passwords, db, url) = try makeLibrary(transport: pingTransport())
        defer { Database.remove(url) }
        let saved = try await library.save(MusicServer(address: "http://10.0.0.5:4533", username: "u"), password: "pw")
        let ref = MusicServerRef.encode(server: saved.id, id: "song")
        try db.write { try $0.execute("INSERT INTO server_stars(server, song) VALUES (?, ?)", [.text(saved.id), .text(ref)]) }
        XCTAssertEqual(library.knownStars(saved.id), [ref])
        library.remove(saved.id)
        XCTAssertTrue(library.servers.isEmpty)
        XCTAssertNil(passwords.password(for: saved.id))
        XCTAssertTrue(library.knownStars(saved.id).isEmpty)
    }

    func testLibraryInMemoryFallback() async throws {
        let passwords = MemoryPasswords()
        let library = MusicServerLibrary(database: nil, passwords: passwords, transport: pingTransport())
        let saved = try await library.save(MusicServer(address: "http://10.0.0.5:4533", username: "u"), password: "pw")
        XCTAssertEqual(library.servers.map(\.id), [saved.id])
        XCTAssertEqual(passwords.password(for: saved.id), "pw")
        library.remove(saved.id)
        XCTAssertTrue(library.servers.isEmpty)
        XCTAssertNil(passwords.password(for: saved.id))
    }

    // MARK: Library — playback / lyrics / cover / stars

    func testLibrarySelectionOriginalAndTranscoded() async throws {
        let transport = StubTransport { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("ping.view") { return self.jsonResponse(self.subsonicOK(["type": "navidrome", "serverVersion": "0.55.0"])) }
            if path.hasSuffix("getSong.view") {
                return self.jsonResponse(self.subsonicOK(["song": ["id": "42", "title": "T", "suffix": "flac",
                                                                   "duration": 200, "size": 12345,
                                                                   "samplingRate": 44100, "bitDepth": 16]]))
            }
            throw SourceError.noResource
        }
        let (library, _, _, url) = try makeLibrary(transport: transport)
        defer { Database.remove(url) }
        let saved = try await library.save(
            MusicServer(address: "http://10.0.0.5:4533", username: "u", quality: .mp3_192), password: "pw")
        let ref = MusicServerRef.encode(server: saved.id, id: "42")
        let track = PlaylistTrack(videoId: ref, title: "T", durationSeconds: 199, catalogIDs: [.server: ref])
        // Stream: Linux reports a cheap network, so the server quality (.mp3_192) applies.
        let stream = try await library.selection(for: track, ref: ref, download: false)
        XCTAssertTrue((stream.url.query ?? "").contains("format=mp3"))
        XCTAssertTrue((stream.url.query ?? "").contains("maxBitRate=192"))
        XCTAssertEqual(stream.probe.format.codec, .mp3)
        XCTAssertEqual(stream.probe.format.bitrate, 192)
        XCTAssertEqual(stream.probe.duration, 200)
        XCTAssertNil(stream.probe.byteLength)
        XCTAssertEqual(stream.probe.completeness, .complete)
        XCTAssertTrue(stream.probe.evidence.contains(.header))
        // Download: the original file, with its size.
        let download = try await library.selection(for: track, ref: ref, download: true)
        XCTAssertTrue((download.url.query ?? "").contains("format=raw"))
        XCTAssertEqual(download.probe.format.codec, .flac)
        XCTAssertEqual(download.probe.format.label, "FLAC · 16-bit / 44.1 kHz")
        XCTAssertEqual(download.probe.byteLength, 12345)
    }

    func testLibrarySelectionErrors() async throws {
        let (library, _, _, url) = try makeLibrary(transport: pingTransport())
        defer { Database.remove(url) }
        let track = PlaylistTrack(videoId: "x", title: "T")
        do {
            _ = try await library.selection(for: track, ref: "noslash", download: false)
            XCTFail("bad ref should throw")
        } catch let error as SourceError {
            XCTAssertEqual(error, .noResource)
        }
        do {
            _ = try await library.selection(for: track, ref: "nope/42", download: false)
            XCTFail("unknown server should throw")
        } catch let error as SourceError {
            XCTAssertEqual(error, .authRequired)
        }
    }

    func testLibraryLyricsStructuredThenClassic() async throws {
        let structured = StubTransport { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("ping.view") { return self.jsonResponse(self.subsonicOK(["type": "navidrome", "openSubsonic": true])) }
            if path.hasSuffix("getOpenSubsonicExtensions.view") {
                return self.jsonResponse(self.subsonicOK(["openSubsonicExtensions": [["name": "songLyrics"]]]))
            }
            if path.hasSuffix("getLyricsBySongId.view") {
                return self.jsonResponse(self.subsonicOK(["lyricsList": ["structuredLyrics": ["synced": true, "offset": 0,
                    "line": [["value": "Hello", "start": 1000], ["value": "World", "start": 5000]]]]]))
            }
            throw SourceError.noResource
        }
        let (library, _, _, url) = try makeLibrary(transport: structured)
        defer { Database.remove(url) }
        let saved = try await library.save(MusicServer(address: "http://10.0.0.5:4533", username: "u"), password: "pw")
        XCTAssertTrue(saved.lyricsByID)
        let ref = MusicServerRef.encode(server: saved.id, id: "42")
        let track = PlaylistTrack(videoId: ref, title: "Song", artist: "Artist", catalogIDs: [.server: ref])
        let lyrics = await library.lyrics(for: track, ref: ref)
        XCTAssertEqual(lyrics?.lines.map(\.text), ["Hello", "World"])
        XCTAssertEqual(lyrics?.lines[0].time, 1.0)
        XCTAssertEqual(lyrics?.sourceLabel, saved.displayName)

        // Classic getLyrics when the server has no songLyrics extension.
        let classic = StubTransport { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("ping.view") { return self.jsonResponse(self.subsonicOK(["type": "navidrome"])) }
            if path.hasSuffix("getLyrics.view") {
                return self.jsonResponse(self.subsonicOK(["lyrics": ["value": "[00:01.00]Hi\n[00:05.00]There"]]))
            }
            throw SourceError.noResource
        }
        let (library2, _, _, url2) = try makeLibrary(transport: classic)
        defer { Database.remove(url2) }
        let saved2 = try await library2.save(MusicServer(address: "http://10.0.0.5:4533", username: "u"), password: "pw")
        XCTAssertFalse(saved2.lyricsByID)
        let ref2 = MusicServerRef.encode(server: saved2.id, id: "42")
        let track2 = PlaylistTrack(videoId: ref2, title: "Song", artist: "Artist", catalogIDs: [.server: ref2])
        let classicLyrics = await library2.lyrics(for: track2, ref: ref2)
        XCTAssertEqual(classicLyrics?.lines.map(\.text), ["Hi", "There"])
        let noSlashLyrics = await library2.lyrics(for: track2, ref: "noslash")
        XCTAssertNil(noSlashLyrics)
    }

    func testLibraryCoverRejectsErrorBodies() async throws {
        let transport = StubTransport { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("ping.view") { return self.jsonResponse(self.subsonicOK(["type": "navidrome"])) }
            if path.hasSuffix("getCoverArt.view") {
                if (request.url?.query ?? "").contains("id=good") {
                    return MusicHTTPResponse(status: 200, headers: ["content-type": "image/jpeg"], body: Data([0xFF, 0xD8]))
                }
                return MusicHTTPResponse(status: 200, headers: ["content-type": "application/xml"], body: Data("<error/>".utf8))
            }
            throw SourceError.noResource
        }
        let (library, _, _, url) = try makeLibrary(transport: transport)
        defer { Database.remove(url) }
        let saved = try await library.save(MusicServer(address: "http://10.0.0.5:4533", username: "u"), password: "pw")
        let goodCover = await library.cover(server: saved.id, cover: "good", side: 600)
        XCTAssertEqual(goodCover, Data([0xFF, 0xD8]))
        let badCover = await library.cover(server: saved.id, cover: "bad", side: 600)
        XCTAssertNil(badCover)
        let nobodyCover = await library.cover(server: "nobody", cover: "good", side: 600)
        XCTAssertNil(nobodyCover)
    }

    func testLibrarySyncStars() async throws {
        let transport = StubTransport { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("ping.view") { return self.jsonResponse(self.subsonicOK(["type": "navidrome"])) }
            if path.hasSuffix("getStarred2.view") {
                return self.jsonResponse(self.subsonicOK(["starred2": ["song": [
                    ["id": "1", "title": "One", "artist": "A"],
                    ["id": "2", "title": "Two", "artist": "B"]]]]))
            }
            if path.hasSuffix("star.view") || path.hasSuffix("unstar.view") { return self.jsonResponse(self.subsonicOK()) }
            throw SourceError.noResource
        }
        let (library, _, db, url) = try makeLibrary(transport: transport)
        defer { Database.remove(url) }
        let saved = try await library.save(MusicServer(address: "http://10.0.0.5:4533", username: "u"), password: "pw")
        let refA = MusicServerRef.encode(server: saved.id, id: "1")
        let refB = MusicServerRef.encode(server: saved.id, id: "2")
        let refC = MusicServerRef.encode(server: saved.id, id: "3")
        // Known: only B was starred last time. Server has A+B, Liked has B+C:
        // A is liked here, C is starred on the server, nothing is unstarred/unliked.
        try db.write { try $0.execute("INSERT INTO server_stars(server, song) VALUES (?, ?)", [.text(saved.id), .text(refB)]) }
        let likedB = PlaylistTrack(videoId: refB, title: "Two", catalogIDs: [.server: refB])
        let likedC = PlaylistTrack(videoId: refC, title: "Three", catalogIDs: [.server: refC])
        let (like, unlike) = try await library.syncStars(saved.id, liked: [likedB, likedC])
        XCTAssertEqual(like.map(\.videoId), [refA])
        XCTAssertTrue(unlike.isEmpty)
        XCTAssertTrue(transport.paths().contains(where: { $0.hasSuffix("star.view") }))
        XCTAssertFalse(transport.paths().contains(where: { $0.hasSuffix("unstar.view") }))
        // `known` is written with writeLater (async); wait for the queue, then read.
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(library.knownStars(saved.id), Set([refA, refB, refC]))
    }

    // MARK: Catalog

    func testServerCatalogSearchAndTracks() async throws {
        let transport = StubTransport { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("ping.view") { return self.jsonResponse(self.subsonicOK(["type": "navidrome"])) }
            if path.hasSuffix("search3.view") {
                return self.jsonResponse(self.subsonicOK(["searchResult3": ["album": ["id": "al1", "name": "Alb", "artist": "A", "songCount": 2]]]))
            }
            if path.hasSuffix("getAlbum.view") {
                return self.jsonResponse(self.subsonicOK(["album": ["song": [
                    ["id": "1", "title": "One"],
                    ["id": "2", "title": "Two", "isVideo": true]]]]))
            }
            throw SourceError.noResource
        }
        let (library, _, _, url) = try makeLibrary(transport: transport)
        defer { Database.remove(url) }
        let saved = try await library.save(MusicServer(address: "http://10.0.0.5:4533", username: "u"), password: "pw")
        let catalog = MusicServerCatalog(library: library)
        XCTAssertEqual(catalog.platform, .server)
        let albums = try await catalog.searchCollections("alb", kind: .album, page: 1)
        XCTAssertEqual(albums.count, 1)
        XCTAssertEqual(albums[0].collectionID, MusicServerRef.encode(server: saved.id, id: "al1"))
        let noPlaylists = try await catalog.searchCollections("alb", kind: .playlist, page: 1)
        XCTAssertTrue(noPlaylists.isEmpty)
        let noPageTwo = try await catalog.searchCollections("alb", kind: .album, page: 2)
        XCTAssertTrue(noPageTwo.isEmpty)
        // The video entry is skipped.
        let albumTracks = try await catalog.tracks(of: albums[0])
        XCTAssertEqual(albumTracks.map(\.title), ["One"])
        do {
            _ = try await catalog.tracks(of: MusicCollection(kind: .album, platform: .server, collectionID: "noslash", title: "X"))
            XCTFail("bad collection ID should throw")
        } catch let error as SourceError {
            XCTAssertEqual(error, .noResource)
        }
    }

    // MARK: Live (gated — skipped unless YTPLAYLIST_LIVE_SUBSONIC is set)

    private func liveSubsonicSpec() throws -> (address: String, username: String, password: String) {
        guard let raw = ProcessInfo.processInfo.environment["YTPLAYLIST_LIVE_SUBSONIC"], !raw.isEmpty else {
            throw XCTSkip("Set YTPLAYLIST_LIVE_SUBSONIC to addr|user|pass to run the live Subsonic check.")
        }
        let parts = raw.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty else {
            throw XCTSkip("YTPLAYLIST_LIVE_SUBSONIC must be addr|user|pass.")
        }
        return (parts[0], parts[1], parts[2])
    }

    func testLiveSubsonicConnect() async throws {
        let spec = try liveSubsonicSpec()
        let client = SubsonicClient(server: MusicServer(address: spec.address, username: spec.username), password: spec.password)
        let connected = try await client.connect()
        XCTAssertFalse(connected.kind?.isEmpty ?? true)
    }

    func testLiveSubsonicSearch() async throws {
        let spec = try liveSubsonicSpec()
        let client = SubsonicClient(server: MusicServer(address: spec.address, username: spec.username), password: spec.password)
        // Auth + API shape: the call must succeed; a fresh server may match nothing.
        _ = try await client.search("test")
    }
}
