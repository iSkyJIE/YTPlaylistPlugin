import Foundation

// MARK: - Music platforms (Yingxia `MusicPlatform`)
//
// The catalogs this plugin can search and the channels can resolve.
// `ext` (music extensions) is reserved for Phase 4; no catalog or
// channel claims it in Phase 1. Raw values are the identifiers used
// everywhere a platform is named: `PlaylistTrack.catalogIDs` keys,
// the subscription's `platforms` / `order` entries, and the channel
// providers' `platforms` sets — so they must stay stable.

// A music catalog the plugin searches. Each has its own song IDs;
// one recording can carry an ID in each (Phase 3 merge).
public enum MusicPlatform: String, Codable, Sendable, CaseIterable, Hashable {
    case qq
    case netease
    case migu
    case kuwo
    /// Songs from music extensions the listener imported (Phase 4).
    case ext

    /// English display name (core has no localization; the plugin UI
    /// localizes through `music.platform.<rawValue>` keys instead).
    public var displayName: String {
        switch self {
        case .qq: return "QQ Music"
        case .netease: return "NetEase Cloud Music"
        case .migu: return "Migu Music"
        case .kuwo: return "Kuwo Music"
        case .ext: return "Music Extensions"
        }
    }
}

/// What a channel is asked for: its lossless audio, or lossy audio at
/// 320 or 128 kbps. The raw values are the quality names the channel
/// endpoints themselves use (the public resolver contract), so they
/// must stay exactly these strings.
public enum MusicAudioQuality: String, Codable, Sendable, Equatable {
    case lossless
    case high
    case standard
}

/// The audio-quality setting in the settings page. `auto` asks
/// channels for lossless first (each channel falls back to its own
/// best lossy tier when it has no lossless), and picks the best HLS
/// audio rendition; `high` / `standard` pin both. There is no
/// lossless claim for YouTube HLS audio: its renditions are only
/// HE-AAC (~50 kbps) and LC-AAC (~131 kbps), so the setting never
/// promises lossless there.
public enum AudioQualityPreference: String, Codable, Sendable, CaseIterable {
    case auto
    case high
    case standard

    /// The tier channels are asked for.
    public var channelQuality: MusicAudioQuality {
        switch self {
        case .auto: return .lossless
        case .high: return .high
        case .standard: return .standard
        }
    }

    /// Whether the YouTube HLS master should give its best (LC-AAC)
    /// audio rendition instead of the lightest (HE-AAC) one.
    public var preferHighHLS: Bool {
        self != .standard
    }
}

/// How Now Playing looks. `standard` is the 1.0.4 look (blurred cover
/// + dark gradient); `glass` is a heavier Liquid Glass treatment of
/// the same layout. `studio` is Yingxia's studio skin (console
/// layout: large cover, transport, queue list); `turntable` is
/// Yingxia's vinyl skin (spinning record + tonearm). Both are
/// Phase 4.
public enum PlayerStyle: String, Codable, Sendable, CaseIterable {
    case standard
    case glass
    case studio
    case turntable
}
