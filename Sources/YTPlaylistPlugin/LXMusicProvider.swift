import Foundation

// MARK: - LX music provider (Yingxia `LXMusicProvider`)
//
// One provider per imported LX source script. It answers the
// `MusicStreamProvider` contract by asking its script for a
// `musicUrl` through `JSCSourceRuntime` — the script does the
// platform-specific work, the provider only translates between
// the plugin's types and the LX contract (see
// docs/YINGXIA-SOURCES-PLAN.md §3.3).
//
// Provider id: `"lx:<source id>"`, so the resolver's route order
// can address each source separately and the list order (with
// move-to-top) is the ask order. The upstream label shown in the
// player is `"lx:<source name>"`.

struct LXMusicProvider: MusicStreamProvider {
    let source: LXSource
    let runtime: JSCSourceRuntime

    /// A script that takes this long to answer is slow, not
    /// cancelled: past it, a cancellation of the ask is reported
    /// as a timeout (Yingxia `MusicLXSources.swift:443-445`,
    /// `slowAnswer = 6 s`).
    static let slowAnswer: TimeInterval = 6

    var id: String { "lx:\(source.id)" }

    /// The platforms this source declared at load time.
    var platforms: Set<MusicPlatform> {
        Set(source.platforms)
    }

    init(source: LXSource, runtime: JSCSourceRuntime) {
        self.source = source
        self.runtime = runtime
    }

    /// Resolve by ID only. LX sources need the title/artist for
    /// `musicInfo`, so without a track this answers nothing — the
    /// resolver always passes the track (see `SourceResolver`),
    /// and this overload exists only for the protocol.
    func resolve(
        _ songID: String, platform: MusicPlatform,
        quality: MusicAudioQuality, key: String
    ) async throws -> ResolvedSourceStream {
        throw SourceError.noResource
    }

    /// Ask the script for an audio address for this track.
    /// Throws `.noResource` when the source does not cover the
    /// platform or the tier, or the script gives no usable address
    /// — the resolver then moves on to the next route.
    func resolve(
        _ songID: String, platform: MusicPlatform, track: PlaylistTrack?,
        quality: MusicAudioQuality, key: String
    ) async throws -> ResolvedSourceStream {
        guard let lxKey = LXSourceKey.key(for: platform) else {
            throw SourceError.noResource
        }
        let declared = source.declaredQualities(for: lxKey)
        guard let lxQuality = LXSourceInfo.qualityFor(requested: quality, declared: declared) else {
            throw SourceError.noResource
        }
        let track = track ?? PlaylistTrack(
            videoId: songID, title: "", source: platformSource(platform))
        let musicInfo = LXMusicInfo.build(track: track, platform: platform)
        // A slow answer is a timeout, not a cancellation: when
        // the resolver's per-route timeout (8 s) cancels this
        // ask after the script has had its `slowAnswer` (6 s) to
        // answer, the route fails as `.timeout` so the resolver
        // records it against the source's health — a source that
        // never answers is not the same as a selection the user
        // cancelled (Yingxia `MusicLXSources.swift:443-445`).
        let start = Date()
        let urlString: String
        do {
            urlString = try await runtime.musicUrl(
                source: source, key: lxKey, quality: lxQuality, musicInfo: musicInfo)
        } catch is CancellationError {
            if Date().timeIntervalSince(start) >= LXMusicProvider.slowAnswer {
                throw SourceError.timeout
            }
            throw SourceError.cancelled
        }
        guard let url = playableURL(urlString) else {
            throw SourceError.noResource
        }
        return ResolvedSourceStream(
            url: url,
            claimedQuality: lxQuality.rawValue,
            upstream: "lx:\(source.info.name)")
    }

    /// The `PlaylistSource` a platform maps to, for the fallback
    /// track built when the resolver has no track object.
    private func platformSource(_ platform: MusicPlatform) -> PlaylistSource? {
        switch platform {
        case .qq: return .qq
        case .netease: return .netease
        case .kuwo: return .kuwo
        case .migu: return .migu
        case .ext, .server, .local: return nil
        }
    }
}
