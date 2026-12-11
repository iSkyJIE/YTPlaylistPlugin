import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Channel providers (Yingxia `MusicStreamProvider` + resolver script)
//
// Turns a catalog song ID into a temporary audio address. A
// provider's answer is only a claim: the resolver asks in the
// subscription's order until one answers with a playable URL.
//
// Each provider below is a native Swift reimplementation of one
// channel's PUBLIC HTTP behaviour — the same endpoint, the same
// request shape, the same response parsing as the public resolver
// script the subscription serves (read for endpoint shapes only;
// Yingxia is GPL-3.0, this plugin is AGPL-3.0, so reuse with
// attribution is allowed — these providers happen to be written
// fresh). The endpoints are facts; the code is fresh.
//
// A provider that can't ask for the requested tier plays its best
// instead (nianxin tries its levels in order; migu retunes its
// tiers), and the claimed quality is only ever a label — the player
// trusts the track's own duration, never the provider's claim.

/// A temporary address from a provider. Its URL and headers stay in
/// resolution and playback: they often carry signatures, so logs only
/// ever name the host.
public struct ResolvedSourceStream: Hashable, Sendable {
    public var url: URL
    public var headers: [String: String]
    /// What the provider said the quality is; shown nowhere, since
    /// the player decides from the track itself.
    public var claimedQuality: String?
    /// The service the provider says it used, when it says.
    public var upstream: String?
    /// When the address stops working, when the provider says
    /// (Yingxia `MusicStreamCache` keys by the address + quality
    /// and expires 30 s early; nil means the lifetime is unknown
    /// and the stream is not cached — no provider sets this yet,
    /// 1.0.103).
    public var expiresAt: Date?

    public init(url: URL, headers: [String: String] = [:], claimedQuality: String? = nil, upstream: String? = nil, expiresAt: Date? = nil) {
        self.url = url
        self.headers = headers
        self.claimedQuality = claimedQuality
        self.upstream = upstream
        self.expiresAt = expiresAt
    }
}

/// Turns a catalog song ID into a temporary audio address.
public protocol MusicStreamProvider: Sendable {
    var id: String { get }
    var platforms: Set<MusicPlatform> { get }
    /// Asks for `quality`: lossless, or 320 or 128 kbps lossy audio.
    /// `key` is the user-entered key for keyed channels (HYW);
    /// other channels ignore it.
    func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality, key: String) async throws -> ResolvedSourceStream
    /// The same, for providers that also want the song's title and
    /// artist (LX Music sources, Phase 2). Channels resolve by ID
    /// only, so the default forwards to the base method.
    func resolve(_ songID: String, platform: MusicPlatform, track: PlaylistTrack?, quality: MusicAudioQuality, key: String) async throws -> ResolvedSourceStream
}

extension MusicStreamProvider {
    public func resolve(_ songID: String, platform: MusicPlatform, track: PlaylistTrack?, quality: MusicAudioQuality, key: String) async throws -> ResolvedSourceStream {
        try await resolve(songID, platform: platform, quality: quality, key: key)
    }
}

// MARK: - Shared HTTP

/// The browser user agent the channels' public endpoints expect
/// (the same Chrome-on-Mac string the public resolver script sends).
public let channelUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/129.0 Safari/537.36"

/// Per-request budget, matching the public resolver script.
public let channelRequestTimeout: TimeInterval = 8

/// An http(s) URL string with a host, or nil. Providers only ever
/// return addresses that pass this.
public func playableURL(_ value: Any?) -> URL? {
    guard let text = value as? String,
          let url = URL(string: text),
          let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
          url.host != nil else { return nil }
    return url
}

/// Fetch JSON. Maps HTTP status the way the public resolver script
/// does: 429 → rateLimited, 401/403 → authRequired, other non-2xx →
/// invalidResponse("HTTP n"), unparsable body → invalidResponse.
/// Transport failures → network; cancellation → cancelled.
public func channelFetchJSON(_ request: URLRequest, session: URLSession) async throws -> Any {
    do {
        let (data, response) = try await session.fetchData(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SourceError.invalidResponse("no HTTP response")
        }
        switch http.statusCode {
        case 429: throw SourceError.rateLimited(until: nil)
        case 401, 403: throw SourceError.authRequired
        case 200..<300: break
        default: throw SourceError.invalidResponse("HTTP \(http.statusCode)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            throw SourceError.invalidResponse("not JSON")
        }
        return json
    } catch let error as SourceError {
        throw error
    } catch {
        if Task.isCancelled || (error as? URLError)?.code == .cancelled {
            throw SourceError.cancelled
        }
        throw SourceError.network(error.localizedDescription)
    }
}

/// Build a GET request with query items and the channel user agent.
public func channelGET(_ base: String, query: [(String, String)], headers: [String: String] = [:]) -> URLRequest {
    var components = URLComponents(string: base)!
    components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
    var request = URLRequest(url: components.url!, timeoutInterval: channelRequestTimeout)
    request.setValue(channelUserAgent, forHTTPHeaderField: "User-Agent")
    for (name, value) in headers {
        request.setValue(value, forHTTPHeaderField: name)
    }
    return request
}

// MARK: - vkeys (QQ)

/// QQ Music links, via the public vkeys API.
public struct VKeysProvider: MusicStreamProvider {
    public let id = "vkeys"
    public let platforms: Set<MusicPlatform> = [.qq]
    public let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    static func qualityCode(_ quality: MusicAudioQuality) -> String {
        switch quality {
        case .lossless: return "10"
        case .high: return "8"
        case .standard: return "6"
        }
    }

    public func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality, key: String) async throws -> ResolvedSourceStream {
        let request = channelGET("https://api.vkeys.cn/music/tencent/song/link", query: [
            ("mid", songID), ("quality", Self.qualityCode(quality)),
        ])
        let json = try await channelFetchJSON(request, session: session)
        guard let body = json as? [String: Any] else {
            throw SourceError.invalidResponse("vkeys: not an object")
        }
        return try Self.parse(body)
    }

    /// Parse a vkeys response object. Pure, covered by tests.
    public static func parse(_ body: [String: Any]) throws -> ResolvedSourceStream {
        if body.jsonInt("code") != 0 {
            let message = body.jsonString("message") ?? ""
            if message.contains("风控") || message.contains("風控") { throw SourceError.upstreamRisk }
            if message.contains("频繁") || message.contains("限流") { throw SourceError.rateLimited(until: nil) }
            throw SourceError.noResource
        }
        let data = body.jsonDict("data") ?? [:]
        guard let url = playableURL(data["url"]) else { throw SourceError.noResource }
        return ResolvedSourceStream(
            url: url,
            claimedQuality: data.jsonString("kbps"),
            upstream: "vkeys")
    }
}

// MARK: - gdstudio (NetEase)

/// NetEase Cloud Music links, via the public GD Studio API.
public struct GDStudioProvider: MusicStreamProvider {
    public let id = "gdstudio"
    public let platforms: Set<MusicPlatform> = [.netease]
    public let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    static func bitrate(_ quality: MusicAudioQuality) -> String {
        switch quality {
        case .lossless: return "999"
        case .high: return "320"
        case .standard: return "128"
        }
    }

    public func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality, key: String) async throws -> ResolvedSourceStream {
        let request = channelGET("https://music-api.gdstudio.xyz/api.php", query: [
            ("types", "url"), ("source", "netease"), ("id", songID), ("br", Self.bitrate(quality)),
        ])
        let json = try await channelFetchJSON(request, session: session)
        guard let body = json as? [String: Any] else {
            throw SourceError.invalidResponse("gdstudio: not an object")
        }
        return try Self.parse(body)
    }

    /// Parse a GD Studio response object. Pure, covered by tests.
    public static func parse(_ body: [String: Any]) throws -> ResolvedSourceStream {
        guard let url = playableURL(body["url"]) else {
            if body["error"] != nil || body["msg"] != nil {
                let detail = String((body.jsonString("error") ?? body.jsonString("msg") ?? "").prefix(80))
                throw SourceError.invalidResponse("GD: \(detail)")
            }
            throw SourceError.noResource
        }
        let claimed = body.jsonString("br").map { "br \($0)" }
        return ResolvedSourceStream(url: url, claimedQuality: claimed, upstream: "gdstudio")
    }
}

// MARK: - hyw (QQ, keyed)

/// QQ Music links, via the HYW service. Needs the key from HYW's
/// published script, entered by the user in settings; without it
/// the channel stays off (`authRequired`).
public struct HYWProvider: MusicStreamProvider {
    public let id = "hyw"
    public let platforms: Set<MusicPlatform> = [.qq]
    public let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    static func qualityName(_ quality: MusicAudioQuality) -> String {
        switch quality {
        case .lossless: return "flac"
        case .high: return "320k"
        case .standard: return "128k"
        }
    }

    public func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality, key: String) async throws -> ResolvedSourceStream {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SourceError.authRequired }
        var headers: [String: String] = [:]
        if trimmed.unicodeScalars.allSatisfy({ $0.isASCII }) {
            headers["X-Card-Key"] = trimmed
        }
        let request = channelGET("https://103.79.184.97/api/music/url", query: [
            ("platform", "tx"), ("source", "tx"), ("songId", songID),
            ("quality", Self.qualityName(quality)), ("key", trimmed),
        ], headers: headers)
        let json = try await channelFetchJSON(request, session: session)
        guard let body = json as? [String: Any] else {
            throw SourceError.invalidResponse("hyw: not an object")
        }
        return try Self.parse(body)
    }

    /// Parse a HYW response object. Pure, covered by tests.
    public static func parse(_ body: [String: Any]) throws -> ResolvedSourceStream {
        let code = body.jsonInt("code")
        switch code {
        case 401, 403: throw SourceError.authRequired
        case 429: throw SourceError.rateLimited(until: nil)
        case 404: throw SourceError.noResource
        case 200: break
        default: throw SourceError.invalidResponse("HYW code \(code.map(String.init) ?? "-")")
        }
        let url = playableURL(body["url"])
            ?? playableURL(body.jsonDict("data")?["url"])
            ?? playableURL(body["data"])
        guard let url else { throw SourceError.noResource }
        let claimed = body.jsonString("actualQuality") ?? body.jsonString("quality")
        let source = body.jsonString("source")
        return ResolvedSourceStream(
            url: url,
            claimedQuality: claimed,
            upstream: source.map { "hyw:\($0)" } ?? "hyw")
    }
}

// MARK: - nianxin (Kuwo / NetEase)

/// Kuwo and NetEase links, via the Nianxin service. Tries its
/// levels in order for the requested quality; only a missing song
/// moves on to the next level, other failures throw.
public struct NianxinProvider: MusicStreamProvider {
    public let id = "nianxin"
    public let platforms: Set<MusicPlatform> = [.kuwo, .netease]
    public let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    static func levels(_ quality: MusicAudioQuality) -> [String] {
        switch quality {
        case .lossless: return ["lossless", "exhigh"]
        case .high: return ["exhigh", "standard"]
        case .standard: return ["standard"]
        }
    }

    public func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality, key: String) async throws -> ResolvedSourceStream {
        let base = "https://mcp.nianxinxz.com/share/ceshi/" + (platform == .kuwo ? "kw.php" : "wy.php")
        var last: SourceError = .noResource
        for level in Self.levels(quality) {
            do {
                let request = channelGET(base, query: [("id", songID), ("level", level)])
                let json = try await channelFetchJSON(request, session: session)
                guard let body = json as? [String: Any] else {
                    throw SourceError.invalidResponse("nianxin: not an object")
                }
                return try Self.parse(body, level: level)
            } catch let error as SourceError {
                if error == .noResource { last = error; continue }
                throw error
            }
        }
        throw last
    }

    /// Parse a Nianxin response object for one level. Pure, tested.
    public static func parse(_ body: [String: Any], level: String) throws -> ResolvedSourceStream {
        guard body.jsonInt("code") == 200 else {
            throw SourceError.invalidResponse("Nianxin code \(body.jsonInt("code").map(String.init) ?? "-")")
        }
        let data = body.jsonDict("data") ?? [:]
        guard let url = playableURL(data["url"]) ?? playableURL(body["url"]) else {
            throw SourceError.noResource
        }
        return ResolvedSourceStream(url: url, claimedQuality: level, upstream: "nianxin")
    }
}

// MARK: - xinghai (Kuwo / NetEase, fallback only)

/// Kuwo and NetEase links, via the Xinghai service. The
/// subscription only asks it when the other channels fail (its
/// order entries come last), and it asks to be credited and not
/// overused — the resolver honours both by position and budget.
public struct XinghaiProvider: MusicStreamProvider {
    public let id = "xinghai"
    public let platforms: Set<MusicPlatform> = [.kuwo, .netease]
    public let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    static func qualityName(_ quality: MusicAudioQuality, platform: MusicPlatform) -> String {
        if platform == .kuwo {
            switch quality {
            case .lossless: return "flac"
            case .high: return "320k"
            case .standard: return "128k"
            }
        }
        switch quality {
        case .lossless: return "lossless"
        case .high: return "exhigh"
        case .standard: return "standard"
        }
    }

    public func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality, key: String) async throws -> ResolvedSourceStream {
        let request = channelGET("https://yy.zddyr.top/lx/api/", query: [
            ("source", platform == .kuwo ? "kw" : "netease"),
            ("name", ""),
            ("songmid", songID),
            ("quality", Self.qualityName(quality, platform: platform)),
        ])
        let json = try await channelFetchJSON(request, session: session)
        guard let body = json as? [String: Any] else {
            throw SourceError.invalidResponse("xinghai: not an object")
        }
        return try Self.parse(body)
    }

    /// Parse a Xinghai response object. Pure, covered by tests.
    public static func parse(_ body: [String: Any]) throws -> ResolvedSourceStream {
        guard body.jsonInt("code") == 200 else {
            if body.jsonInt("code") == 429 { throw SourceError.rateLimited(until: nil) }
            throw SourceError.noResource
        }
        let data = body.jsonDict("data") ?? [:]
        guard let url = playableURL(body["url"]) ?? playableURL(data["url"]) else {
            throw SourceError.noResource
        }
        return ResolvedSourceStream(
            url: url,
            claimedQuality: body.jsonString("quality"),
            upstream: "xinghai")
    }
}

// MARK: - migu (Migu)

/// Migu Music links, via Migu's own H5 listen-url endpoint. The
/// answer is a base64 blob: three magic bytes, one offset byte,
/// then JSON with each byte shifted by the offset less a key byte —
/// unscrambled here (the key is the public web-player scrambling
/// key as published in the subscription's resolver script
/// `music.3ff1ea8db53c6223.js` — it is not in Yingxia's Swift
/// repo — and it is a format key, not a credential).
/// The endpoint always answers the 128 kbps tier; higher tiers are
/// the same file under a different folder/extension, verified with
/// a HEAD request before use.
public struct MiguProvider: MusicStreamProvider {
    public let id = "migu"
    public let platforms: Set<MusicPlatform> = [.migu]
    public let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    /// The scrambling key for the listen-url answer (public constant
    /// from Migu's web player, as published in the subscription's
    /// resolver script — a format key, not a credential).
    static let scrambleKey = "Jk8qzuePiJ1qE3mDYhLQ3T73DtDoAhLP"

    /// Tier folders/extensions, best first; the answer is always the
    /// last (PQ). A higher tier is the same file retuned to its own
    /// folder/extension.
    struct Tier {
        let name: String
        let path: String
        let ext: String
    }
    static let tiers: [Tier] = [
        Tier(name: "SQ", path: "歌曲下载/flac", ext: ".flac"),
        Tier(name: "HQ", path: "标清高清/MP3_320_16_Stero", ext: ".mp3"),
        Tier(name: "PQ", path: "标清高清/MP3_128_16_Stero", ext: ".mp3"),
    ]

    /// The tiers above PQ to try for a quality.
    static func wantedTiers(_ quality: MusicAudioQuality) -> [String] {
        switch quality {
        case .lossless: return ["SQ", "HQ"]
        case .high: return ["HQ"]
        case .standard: return []
        }
    }

    /// Split a Migu song ID ("contentId_copyrightId").
    static func splitID(_ songID: String) -> (content: String, copyright: String)? {
        guard let at = songID.firstIndex(of: "_"),
              at != songID.startIndex, songID.index(after: at) != songID.endIndex else { return nil }
        return (String(songID[..<at]), String(songID[songID.index(after: at)...]))
    }

    /// Unscramble a base64 listen-url answer into its JSON object.
    /// Pure, covered by tests (the test scrambles a known payload
    /// with the same documented transform and checks the round trip).
    public static func unscramble(_ base64: String) throws -> [String: Any] {
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else {
            throw SourceError.invalidResponse("Migu answer: not base64")
        }
        let bytes = [UInt8](data)
        guard bytes.count > 4, bytes[0] == 0xAB, bytes[1] == 0xCD, bytes[2] == 0x01 else {
            throw SourceError.invalidResponse("Migu answer format")
        }
        let offset = Int(bytes[3])
        let key = [UInt8](scrambleKey.utf8)
        var plain = [UInt8](repeating: 0, count: bytes.count - 4)
        for i in plain.indices {
            plain[i] = UInt8((Int(bytes[i + 4]) + offset - Int(key[i % key.count]) + 512) % 256)
        }
        guard let text = String(bytes: plain, encoding: .utf8),
              let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw SourceError.invalidResponse("Migu answer not JSON")
        }
        return json
    }

    /// The audio URL inside an unscrambled answer. Pure, tested.
    public static func address(_ body: [String: Any]) throws -> URL {
        guard body.jsonString("code") == "000000" else { throw SourceError.noResource }
        let data = body.jsonDict("data") ?? [:]
        var text = data.jsonString("url") ?? data.jsonString("playUrl") ?? ""
        if text.hasPrefix("//") { text = "https:" + text }
        // A literal "+" in the signed URL must survive as %2B.
        text = text.replacingOccurrences(of: "+", with: "%2B")
        guard let url = playableURL(text) else { throw SourceError.noResource }
        return url
    }

    /// Retune a PQ URL to another tier (same file, other folder and
    /// extension), or nil when the URL is not a tiered Migu address.
    /// Pure, tested.
    public static func retone(_ urlString: String, tierName: String) -> String? {
        guard let target = tiers.first(where: { $0.name == tierName }),
              let source = tiers.last else { return nil }
        let from = source.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? source.path
        let to = target.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? target.path
        let bare = urlString.split(separator: "?", maxSplits: 1).first.map(String.init) ?? urlString
        guard bare.contains(from), bare.hasSuffix(source.ext) else { return nil }
        let retuned = bare.replacingOccurrences(of: from, with: to)
        return String(retuned.dropLast(source.ext.count)) + target.ext
    }

    public func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality, key: String) async throws -> ResolvedSourceStream {
        guard let ids = Self.splitID(songID) else { throw SourceError.noResource }
        let request = channelGET("https://c.musicapp.migu.cn/strategy/listen-url/h5/v2.4", query: [
            ("contentId", ids.content),
            ("copyrightId", ids.copyright),
            ("resourceType", "2"),
            ("netType", "01"),
            ("toneFlag", "PQ"),
            ("scene", ""),
            ("lowerQualityContentId", ids.content),
        ], headers: [
            "birth": "h5page",
            "channel": "014X031",
            "Referer": "https://y.migu.cn/",
            "location-data": "30.6698676660,104.1229614820",
        ])
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.fetchData(for: request)
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                throw SourceError.cancelled
            }
            throw SourceError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SourceError.invalidResponse("Migu HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw SourceError.invalidResponse("Migu answer: not text")
        }
        let base = try Self.address(try Self.unscramble(text))
        for name in Self.wantedTiers(quality) {
            if let better = Self.retone(base.absoluteString, tierName: name),
               let betterURL = URL(string: better),
               await headExists(betterURL) {
                return ResolvedSourceStream(url: betterURL, claimedQuality: name, upstream: "migu")
            }
        }
        return ResolvedSourceStream(url: base, claimedQuality: "PQ", upstream: "migu")
    }

    /// HEAD check for a retuned tier address (2xx/3xx counts).
    /// Any failure means "not there" — never a throw.
    func headExists(_ url: URL) async -> Bool {
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.httpMethod = "HEAD"
        request.setValue(channelUserAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (_, response) = try await session.fetchData(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            return (200..<400).contains(http.statusCode)
        } catch {
            return false
        }
    }
}

// MARK: - Provider factory

/// Build the providers for a listing. Unknown channel ids in a
/// future subscription are skipped (with nothing to log here — the
/// caller logs the listing). Channels are built for every platform
/// they claim; the resolver filters by route and by the user's
/// disabled set.
public enum ChannelProviders {
    public static func build(listing: CloudMusicListing, session: URLSession = .shared) -> [any MusicStreamProvider] {
        var providers: [any MusicStreamProvider] = []
        for channel in listing.channels {
            switch channel.id {
            case "vkeys": providers.append(VKeysProvider(session: session))
            case "gdstudio": providers.append(GDStudioProvider(session: session))
            case "hyw": providers.append(HYWProvider(session: session))
            case "nianxin": providers.append(NianxinProvider(session: session))
            case "xinghai": providers.append(XinghaiProvider(session: session))
            case "migu": providers.append(MiguProvider(session: session))
            default: break
            }
        }
        return providers
    }
}
