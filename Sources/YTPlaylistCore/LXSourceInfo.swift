import Foundation

// MARK: - LX source info (Yingxia `MusicLXSources`)
//
// The LX Music source format: a community `.js` script whose first
// block comment declares its name/version/author/homepage, and which
// talks to the host through a `lx` object (see
// docs/YINGXIA-SOURCES-PLAN.md §3). This file is the pure-logic half:
// header parsing, the LX platform keys, the quality mapping, and the
// `musicInfo` object the host hands a script when asking for an
// audio address. Everything here runs on Linux and is covered by
// tests. The JavaScriptCore half lives in the plugin target
// (`JSCSourceRuntime.swift` + `LXHostAPI.swift`).
//
// License: Yingxia is GPL-3.0, this plugin is AGPL-3.0 — GPL code
// may be reused into the plugin under AGPL with attribution,
// adapted to the plugin's interfaces. The code here happens to be
// written fresh against the public LX Music documentation (the
// header format, the `lx` API contract, and the `musicInfo` field
// layout); the host prelude in `LXHostAPI.swift` is likewise
// written fresh.

// MARK: - LX platform keys

/// The platform keys LX sources use. `tx` = QQ, `wy` = NetEase,
/// `kw` = Kuwo, `mg` = Migu. `kg` (Kugou) has no catalog in this
/// plugin, so a source that only declares `kg` resolves nothing.
public enum LXSourceKey: String, Codable, CaseIterable, Sendable {
    case kw
    case kg
    case tx
    case wy
    case mg

    /// The plugin platform this key plays, or nil when the plugin
    /// has no catalog for it (`kg`).
    public var platform: MusicPlatform? {
        switch self {
        case .tx: return .qq
        case .wy: return .netease
        case .kw: return .kuwo
        case .mg: return .migu
        case .kg: return nil
        }
    }

    /// The LX key for a plugin platform, or nil for `.ext` and the
    /// listener's own platforms (neither is an LX source).
    public static func key(for platform: MusicPlatform) -> LXSourceKey? {
        switch platform {
        case .qq: return .tx
        case .netease: return .wy
        case .kuwo: return .kw
        case .migu: return .mg
        case .ext, .server, .local: return nil
        }
    }
}

/// The quality tiers an LX source declares, in LX Music's own
/// names. The host asks for one of these; the source answers with
/// an audio address for that tier.
public enum LXQuality: String, Codable, CaseIterable, Sendable {
    case q128k = "128k"
    case q320k = "320k"
    case flac
    case flac24bit
}

// MARK: - Source header

/// The header comment at the top of an LX source script
/// (`@name` / `@description` / `@version` / `@author` /
/// `@homepage` / `@updateUrl`). Lengths follow the LX Music limits; longer values
/// are truncated on parse, never rejected — a long name is a
/// display problem, not a reason to refuse a script the user chose
/// to import. `@updateUrl` is where a newer script can be fetched
/// from (the LX Music convention); a script without one can only
/// be updated from the URL it was imported from, if any.
public struct LXSourceInfo: Codable, Hashable, Sendable {
    public var name: String
    public var description: String
    public var version: String
    public var author: String
    public var homepage: String
    /// Declared with a default so records written before 1.0.63
    /// (whose info has no updateURL key) still decode.
    public var updateURL: String = ""

    public static let defaultName = "LX Music Source"

    public init(
        name: String = defaultName,
        description: String = "",
        version: String = "",
        author: String = "",
        homepage: String = "",
        updateURL: String = ""
    ) {
        self.name = name
        self.description = description
        self.version = version
        self.author = author
        self.homepage = homepage
        self.updateURL = updateURL
    }

    /// Decodes, tolerating records written before 1.0.63 (whose
    /// info has no `updateURL` key — the synthesized decoder
    /// would require it despite the default value above).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? Self.defaultName
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        homepage = try c.decodeIfPresent(String.self, forKey: .homepage) ?? ""
        updateURL = try c.decodeIfPresent(String.self, forKey: .updateURL) ?? ""
    }

    /// Parse the first `/* ... */` block at the start of a script
    /// (a BOM or leading whitespace is allowed) for `@key value`
    /// lines. Returns the defaults when there is no header block at
    /// all — the script is still importable; its declared sources
    /// are discovered by loading it (see `JSCSourceRuntime`).
    public static func parseHeader(script: String) -> LXSourceInfo {
        var text = script
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("/*"),
              let end = text.range(of: "*/") else { return LXSourceInfo() }
        let block = String(text[text.index(text.startIndex, offsetBy: 2)..<end.lowerBound])
        var values: [String: String] = [:]
        for line in block.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "*"))
                .trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("@") else { continue }
            let rest = String(trimmed.dropFirst())
            let parts = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2 else { continue }
            values[String(parts[0]).lowercased()] = String(parts[1]).trimmingCharacters(in: .whitespaces)
        }
        func capped(_ key: String, limit: Int, fallback: String) -> String {
            guard let value = values[key], !value.isEmpty else { return fallback }
            return String(value.prefix(limit))
        }
        return LXSourceInfo(
            name: capped("name", limit: 24, fallback: defaultName),
            description: capped("description", limit: 36, fallback: ""),
            version: capped("version", limit: 36, fallback: ""),
            author: capped("author", limit: 56, fallback: ""),
            homepage: capped("homepage", limit: 1024, fallback: ""),
            updateURL: capped("updateurl", limit: 1024, fallback: "")
        )
    }
}

// MARK: - Quality selection

extension LXSourceInfo {
    /// Which LX tier to ask a source for, given the tier the user
    /// wants and the tiers the source declared. `nil` means "do not
    /// ask this source for this tier" (the resolver moves on).
    ///
    /// - lossless: `flac → flac24bit → 320k → 128k`.
    /// - high: `320k → 128k`.
    /// - standard: only `128k` — never ask a source for lossless
    ///   when the user asked for standard.
    /// - A source that declared nothing defaults to `320k` for
    ///   lossless/high and `128k` for standard (the LX Music
    ///   default when a source omits its quality list).
    public static func qualityFor(
        requested: MusicAudioQuality,
        declared: [LXQuality]
    ) -> LXQuality? {
        if declared.isEmpty {
            switch requested {
            case .lossless, .high: return .q320k
            case .standard: return .q128k
            }
        }
        // Yingxia falls back to "320k" when a source declares none
        // of the four tiers for lossless (`MusicLXSources.swift:67-78`):
        // the source is still usable at 320k instead of being
        // skipped outright.
        let order: [LXQuality]
        switch requested {
        case .lossless: order = [.flac, .flac24bit, .q320k, .q128k]
        case .high: order = [.q320k, .q128k]
        case .standard: order = [.q128k]
        }
        if let found = order.first(where: { declared.contains($0) }) { return found }
        return requested == .lossless ? .q320k : nil
    }
}

// MARK: - Version comparison

extension LXSourceInfo {
    /// Whether `new` is a newer version than `old`. Versions are
    /// dot-separated; numeric components compare numerically
    /// ("1.10" beats "1.9"), the rest lexically; a leading "v" is
    /// ignored and a missing component counts as 0 ("1.2" equals
    /// "1.2.0"). An empty old version loses to any non-empty new
    /// one; two empty versions are equal.
    public static func isNewerVersion(_ new: String, than old: String) -> Bool {
        let a = versionComponents(new)
        let b = versionComponents(old)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : "0"
            let y = i < b.count ? b[i] : "0"
            if x == y { continue }
            if let xi = Int(x), let yi = Int(y) { return xi > yi }
            return x > y
        }
        return false
    }

    /// Whether a downloaded script should replace the stored one:
    /// a newer @version, or the same version with different bytes
    /// (the author fixed something without bumping the version).
    public static func isUpdate(
        newVersion: String, newChecksum: String,
        oldVersion: String, oldChecksum: String
    ) -> Bool {
        isNewerVersion(newVersion, than: oldVersion) || newChecksum != oldChecksum
    }

    private static func versionComponents(_ version: String) -> [String] {
        var text = version.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        guard !text.isEmpty else { return [] }
        return text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    }
}

// MARK: - musicInfo

/// The song description a script gets when the host asks for an
/// audio address (`__lx.musicUrl`, see the sources plan §3.3).
/// Field layout follows the LX Music contract; the code is fresh.
/// Migu splits its `"contentId_copyrightId"` song ID: `songmid`
/// carries the copyrightId, with both parts also present.
public enum LXMusicInfo {
    /// Build the `musicInfo` object for a track on a platform.
    /// The result is JSON-shaped (`[String: Any]`): strings,
    /// arrays, and dictionaries only, so it can be passed straight
    /// into the script runtime.
    public static func build(track: PlaylistTrack, platform: MusicPlatform) -> [String: Any] {
        guard let key = LXSourceKey.key(for: platform) else { return [:] }
        let songID = track.songID(for: platform) ?? track.videoId
        // Yingxia `lx.js` L82-106: `singer` joins the artists with
        // "、", `albumName` is the track's album (not ""), and
        // `interval` is always "MM:SS".
        var info: [String: Any] = [
            "source": key.rawValue,
            "songmid": songID,
            "name": track.title,
            "singer": track.artist ?? "",
            "albumName": track.album ?? "",
            "img": track.coverURLString ?? "",
            "interval": intervalString(track.durationSeconds),
            "types": [String](),
            "_types": [String: Any](),
            "typeUrl": [String: Any](),
        ]
        switch platform {
        case .qq:
            info["strMediaMid"] = songID
        case .kuwo:
            info["rid"] = songID
        case .migu:
            if let ids = MiguProvider.splitID(songID) {
                info["songmid"] = ids.copyright
                info["copyrightId"] = ids.copyright
                info["contentId"] = ids.content
            }
        case .netease, .ext, .server, .local:
            break
        }
        return info
    }

    /// `"MM:SS"` always (Yingxia `lx.js` L98-101: `%02d:%02d`
    /// on the total minutes — even past an hour), or `""` with
    /// no duration. Pure, tested.
    public static func intervalString(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds > 0 else { return "" }
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

// MARK: - Stored source

/// One imported LX source, as persisted in `lx-sources.json`.
/// The script itself lives in `LXSources/<id>.js`; this record
/// carries the metadata, the platforms the source declared at load
/// time, and the origin URL for updates. Order in the stored array
/// is the ask order (move-to-top reorders it).
public struct LXSource: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var info: LXSourceInfo
    /// Declared qualities by LX key (`"tx": ["320k", "flac"]`).
    /// Empty before the source has been loaded once.
    public var sources: [String: [String]]
    /// The URL the script was fetched from, for updates. Nil for
    /// pasted / file-imported scripts.
    public var origin: String?
    public var enabled: Bool
    public var added: Date
    /// Checksum of the stored script (FNV-1a hex), so an update
    /// that downloads the same script again is a no-op.
    public var checksum: String
    /// When this source was last updated to a newer script, or
    /// nil when it never was. Shown in the settings detail line.
    /// Defaulted so records written before 1.0.63 still decode.
    public var updatedAt: Date? = nil
    /// When this source was last checked for updates (whether or
    /// not one was found), or nil when never checked.
    public var lastCheckedAt: Date? = nil

    public init(
        id: String,
        info: LXSourceInfo,
        sources: [String: [String]] = [:],
        origin: String? = nil,
        enabled: Bool = true,
        added: Date = Date(),
        checksum: String = "",
        updatedAt: Date? = nil,
        lastCheckedAt: Date? = nil
    ) {
        self.id = id
        self.info = info
        self.sources = sources
        self.origin = origin
        self.enabled = enabled
        self.added = added
        self.checksum = checksum
        self.updatedAt = updatedAt
        self.lastCheckedAt = lastCheckedAt
    }

    /// Where updates come from: the script's own @updateUrl
    /// first, else the URL it was imported from. Empty when the
    /// source has neither — such a source cannot be updated.
    public var updateURL: String {
        if !info.updateURL.isEmpty { return info.updateURL }
        return origin ?? ""
    }

    /// The platforms this source can play, from its declared keys
    /// (in LX key order: kuwo, QQ, NetEase, Migu). `kg` is dropped
    /// — the plugin has no Kugou catalog.
    public var platforms: [MusicPlatform] {
        LXSourceKey.allCases.compactMap { key in
            guard let declared = sources[key.rawValue], !declared.isEmpty,
                  let platform = key.platform else { return nil }
            return platform
        }
    }

    /// The declared qualities for an LX key, as `LXQuality`
    /// values (unknown names dropped).
    public func declaredQualities(for key: LXSourceKey) -> [LXQuality] {
        (sources[key.rawValue] ?? []).compactMap { LXQuality(rawValue: $0) }
    }
}

/// A short deterministic checksum for script bytes (FNV-1a, 64-bit).
/// Not cryptographic — it only detects "the update downloaded the
/// same script again". Pure, tested.
public func lxChecksum(_ data: Data) -> String {
    var hash: UInt64 = 0xcbf29ce484222325
    for byte in data {
        hash ^= UInt64(byte)
        hash &*= 0x100000001b3
    }
    return String(format: "%016llx", hash)
}
