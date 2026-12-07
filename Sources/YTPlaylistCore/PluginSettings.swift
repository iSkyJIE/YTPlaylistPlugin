import Foundation

// MARK: - Plugin settings (Yingxia `MusicSettingsView`)
//
// Everything the settings page edits, in one Codable value. The
// plugin layer persists it (host preferences) and reads it at play
// time; the core only defines the shape and the defaults, so the
// logic stays unit-testable on Linux. Unknown keys in stored JSON
// decode to defaults — an old or hand-edited file never breaks the
// plugin.

public struct PluginSettings: Codable, Equatable, Sendable {
    /// Audio quality (channels + YouTube HLS rendition). Default
    /// `auto`: lossless-first for channels, best HLS rendition.
    public var audioQuality: AudioQualityPreference
    /// Now Playing look. Default `standard` (the 1.0.4 look).
    public var playerStyle: PlayerStyle
    /// Auto-sync interval in minutes (15 / 30 / 60); `nil` means
    /// manual only — background auto-sync never runs. Default 30,
    /// the 1.0.0–1.0.4 hardcoded throttle.
    public var autoSyncMinutes: Int?
    /// Channel ids the user switched off in the settings page
    /// (subscription channel ids, e.g. "gdstudio"). The resolver
    /// skips them. Empty by default.
    public var disabledChannels: Set<String>
    /// The HYW key the user entered (empty = channel stays off).
    /// Stored in the host preferences like any other setting; it is
    /// a per-user key for a third-party service, not a credential
    /// for the plugin itself, and is never logged.
    public var hywKey: String
    /// Whether the Now Playing lyrics panel is available (Phase 4).
    /// Default true; when off, no lyric is loaded and the panel
    /// button is hidden.
    public var lyricsEnabled: Bool
    /// Whether a track with a saved position resumes from it
    /// (Phase 4 history). Default true.
    public var resumePlayback: Bool

    public static let `default` = PluginSettings(
        audioQuality: .auto,
        playerStyle: .standard,
        autoSyncMinutes: 30,
        disabledChannels: [],
        hywKey: "",
        lyricsEnabled: true,
        resumePlayback: true
    )

    public init(
        audioQuality: AudioQualityPreference = .auto,
        playerStyle: PlayerStyle = .standard,
        autoSyncMinutes: Int? = 30,
        disabledChannels: Set<String> = [],
        hywKey: String = "",
        lyricsEnabled: Bool = true,
        resumePlayback: Bool = true
    ) {
        self.audioQuality = audioQuality
        self.playerStyle = playerStyle
        self.autoSyncMinutes = autoSyncMinutes
        self.disabledChannels = disabledChannels
        self.hywKey = hywKey
        self.lyricsEnabled = lyricsEnabled
        self.resumePlayback = resumePlayback
    }

    /// The auto-sync interval in seconds, or nil when manual
    /// (auto-sync never runs).
    public var autoSyncInterval: TimeInterval? {
        guard let minutes = autoSyncMinutes, minutes > 0 else { return nil }
        return TimeInterval(minutes * 60)
    }

    /// The tier channels are asked for (`auto` asks lossless first).
    public var qualityTier: MusicAudioQuality {
        audioQuality.channelQuality
    }

    /// Whether the YouTube HLS master should give its best (LC-AAC)
    /// audio rendition instead of the lightest (HE-AAC) one.
    public var preferHighQuality: Bool {
        audioQuality.preferHighHLS
    }

    /// True when a background auto-sync is due (last sync older than
    /// the chosen interval). `nil` interval means manual only, so it
    /// is never due. Pure, so tests can cover it without a clock.
    public func shouldAutoSync(lastSync: Date, now: Date = Date()) -> Bool {
        guard let minutes = autoSyncMinutes, minutes > 0 else { return false }
        return now.timeIntervalSince(lastSync) >= TimeInterval(minutes * 60)
    }

    /// Decode leniently: any missing, wrong-typed, or unknown field
    /// falls back to its default instead of failing the whole
    /// settings file. (Plain `decodeIfPresent` throws on an unknown
    /// enum raw value, so the enums are decoded as strings first.)
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let raw = try? container.decode(String.self, forKey: .audioQuality),
           let quality = AudioQualityPreference(rawValue: raw) {
            audioQuality = quality
        } else {
            audioQuality = .auto
        }
        if let raw = try? container.decode(String.self, forKey: .playerStyle),
           let style = PlayerStyle(rawValue: raw) {
            playerStyle = style
        } else {
            playerStyle = .standard
        }
        autoSyncMinutes = (try? container.decode(Int.self, forKey: .autoSyncMinutes)) ?? 30
        disabledChannels = (try? container.decode(Set<String>.self, forKey: .disabledChannels)) ?? []
        hywKey = (try? container.decode(String.self, forKey: .hywKey)) ?? ""
        lyricsEnabled = (try? container.decode(Bool.self, forKey: .lyricsEnabled)) ?? true
        resumePlayback = (try? container.decode(Bool.self, forKey: .resumePlayback)) ?? true
    }
}
