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
    /// `losslessFirst`: lossless-first for channels, best HLS rendition.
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
    /// for the plugin itself, and is never logged. Kept for
    /// migration only (1.0.42): new keys live in `channelKeys`
    /// below; `key(for:)` reads the per-channel key first and
    /// falls back to this for HYW.
    public var hywKey: String
    /// Per-channel keys, by channel id (Yingxia renders a key
    /// field for every channel with `keyLabel != nil`,
    /// `MusicPlayerViews.swift:638-644`). Only HYW has a key
    /// label today, so only it has an entry — a future keyed
    /// channel needs no settings change, just a field.
    public var channelKeys: [String: String]
    /// Whether the Now Playing lyrics panel is available (Phase 4).
    /// Default true; when off, no lyric is loaded and the panel
    /// button is hidden.
    public var lyricsEnabled: Bool
    /// Whether a track with a saved position resumes from it
    /// (Phase 4 history). Default true.
    public var resumePlayback: Bool
    /// "Lyrics in Now Playing" (Yingxia `MusicRemoteControl.lyricLineKey`,
    /// #5249): when on, the line being sung replaces the title on
    /// the Lock Screen / CarPlay, with the song title under it.
    /// Default false — off unless switched on.
    public var lyricsInNowPlaying: Bool
    /// Glass skin tint in light mode (0...1.5, 1 = the material
    /// as designed; Yingxia `LiquidGlass.lightTintKey`, default
    /// 1.0). 1.0.102: the single `glassTint` (0...1, default
    /// 0.5) is split per theme — see `glassTintDark`. An old
    /// save's `glassTint` migrates into both (see the decoder).
    public var glassTintLight: Double
    /// Glass skin tint in dark mode (0...1.5; Yingxia
    /// `LiquidGlass.darkTintKey`, default 1.0).
    public var glassTintDark: Double
    /// Whether the listener's own lyrics server is used (1.0.102,
    /// Yingxia `MusicLyricsAPISettings.enabledKey`). Default false.
    public var lyricsAPIEnabled: Bool
    /// The listener's own lyrics server address (1.0.102, Yingxia
    /// `MusicLyricsAPISettings.addressKey`): an HTTPS address with
    /// optional `{title}` / `{artist}` / `{album}` / `{duration}`
    /// placeholders. Empty = no server.
    public var lyricsAPIAddress: String
    /// Whether online TTML (word-timed) lyrics are fetched from
    /// AMLL TTML DB. Default false; when off, no song ID or title
    /// is ever sent to the lyric provider.
    public var onlineTTMLLyrics: Bool
    /// Custom AMLL TTML DB mirror address (a template with `%s`
    /// for the song ID and optional `%p` for `ncm-lyrics` /
    /// `qq-lyrics`), or nil to use the official AMLL service.
    /// Default nil.
    public var ttmlMirrorURL: String?
    /// The colour theme in use (Yingxia `ColorTheme`, 1.0.31):
    /// the raw value of the theme ("Classic", "Violet", ...,
    /// "Custom"). Default "Classic" — the app's original look,
    /// which follows the colour theme like every other theme
    /// (plugin layer, 1.0.125). Unknown values decode to Classic.
    public var colorTheme: String
    /// Custom theme colours (Yingxia `ColorTheme.custom`), one
    /// "r g b" string per element ("highlight", "canvasTop",
    /// "canvasBottom", "panel", "icon1"..."icon4"). Empty by
    /// default — until the user picks a colour, Custom starts
    /// from the theme in use. Unknown elements are ignored by
    /// the plugin layer.
    public var customThemeColors: [String: String]

    public static let `default` = PluginSettings(
        audioQuality: .losslessFirst,
        playerStyle: .standard,
        autoSyncMinutes: 30,
        disabledChannels: [],
        hywKey: "",
        channelKeys: [:],
        lyricsEnabled: true,
        resumePlayback: true,
        lyricsInNowPlaying: false,
        glassTintLight: 1.0,
        glassTintDark: 1.0,
        lyricsAPIEnabled: false,
        lyricsAPIAddress: "",
        onlineTTMLLyrics: false,
        ttmlMirrorURL: nil,
        colorTheme: "Classic",
        customThemeColors: [:]
    )

    public init(
        audioQuality: AudioQualityPreference = .losslessFirst,
        playerStyle: PlayerStyle = .standard,
        autoSyncMinutes: Int? = 30,
        disabledChannels: Set<String> = [],
        hywKey: String = "",
        channelKeys: [String: String] = [:],
        lyricsEnabled: Bool = true,
        resumePlayback: Bool = true,
        lyricsInNowPlaying: Bool = false,
        glassTintLight: Double = 1.0,
        glassTintDark: Double = 1.0,
        lyricsAPIEnabled: Bool = false,
        lyricsAPIAddress: String = "",
        onlineTTMLLyrics: Bool = false,
        ttmlMirrorURL: String? = nil,
        colorTheme: String = "Classic",
        customThemeColors: [String: String] = [:]
    ) {
        self.audioQuality = audioQuality
        self.playerStyle = playerStyle
        self.autoSyncMinutes = autoSyncMinutes
        self.disabledChannels = disabledChannels
        self.hywKey = hywKey
        self.channelKeys = channelKeys
        self.lyricsEnabled = lyricsEnabled
        self.resumePlayback = resumePlayback
        self.lyricsInNowPlaying = lyricsInNowPlaying
        self.glassTintLight = Self.clampTint(glassTintLight)
        self.glassTintDark = Self.clampTint(glassTintDark)
        self.lyricsAPIEnabled = lyricsAPIEnabled
        self.lyricsAPIAddress = lyricsAPIAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        self.onlineTTMLLyrics = onlineTTMLLyrics
        if let url = ttmlMirrorURL?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
            self.ttmlMirrorURL = url
        } else {
            self.ttmlMirrorURL = nil
        }
        self.colorTheme = colorTheme
        self.customThemeColors = customThemeColors
    }

    /// The glass tint clamped to Yingxia's range (0...1.5).
    public static func clampTint(_ value: Double) -> Double {
        value.isFinite ? min(1.5, max(0, value)) : 1.0
    }

    /// The glass tint for an appearance: the dark value in dark
    /// mode, the light value otherwise (Yingxia's glass skins
    /// read `scheme == .dark ? darkTint : lightTint`,
    /// `App/MusicPlayerSkins.swift:509,915,1318`).
    public func glassTint(dark: Bool) -> Double {
        dark ? glassTintDark : glassTintLight
    }

    /// The key for a channel id: the per-channel key first,
    /// falling back to the legacy HYW key for "hyw" (migrated
    /// into `channelKeys` on load). Empty when the channel has
    /// no key.
    public func key(for channelID: String) -> String {
        channelKeys[channelID] ?? (channelID == "hyw" ? hywKey : "")
    }

    /// The auto-sync interval in seconds, or nil when manual
    /// (auto-sync never runs).
    public var autoSyncInterval: TimeInterval? {
        guard let minutes = autoSyncMinutes, minutes > 0 else { return nil }
        return TimeInterval(minutes * 60)
    }

    /// The tier channels are asked for (`losslessFirst` asks
    /// lossless first).
    public var qualityTier: MusicAudioQuality {
        audioQuality.channelQuality
    }

    /// Whether a channel answer counts only when it is actually
    /// lossless (only the `losslessOnly` tier). The resolver
    /// enforces this; the plugin passes it through
    /// `SourceResolver.select(requiresLossless:)`.
    public var requiresLossless: Bool {
        audioQuality.requiresLossless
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
    /// The old `"auto"` audio-quality raw value no longer exists as
    /// a case; it falls back to the default, which is the same tier
    /// (`losslessFirst`).
    /// Keys are explicit so the decoder can still read the legacy
    /// `glassTint` (1.0.102 migration, below) although no property
    /// carries that name any more.
    private enum CodingKeys: String, CodingKey {
        case audioQuality, playerStyle, autoSyncMinutes, disabledChannels, hywKey, channelKeys
        case lyricsEnabled, resumePlayback, lyricsInNowPlaying
        case glassTintLight, glassTintDark, glassTint
        case lyricsAPIEnabled, lyricsAPIAddress
        case onlineTTMLLyrics, ttmlMirrorURL, colorTheme, customThemeColors
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let raw = try? container.decode(String.self, forKey: .audioQuality),
           let quality = AudioQualityPreference(rawValue: raw) {
            audioQuality = quality
        } else {
            audioQuality = .losslessFirst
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
        channelKeys = (try? container.decode([String: String].self, forKey: .channelKeys)) ?? [:]
        lyricsEnabled = (try? container.decode(Bool.self, forKey: .lyricsEnabled)) ?? true
        resumePlayback = (try? container.decode(Bool.self, forKey: .resumePlayback)) ?? true
        lyricsInNowPlaying = (try? container.decode(Bool.self, forKey: .lyricsInNowPlaying)) ?? false
        // (1.0.102) The glass tint is split per theme. An old
        // save's single `glassTint` (0...1) migrates into both
        // values, scaled into the 0...1.5 range — the old default
        // 0.5 becomes 0.75 on each side, so an existing user's
        // glass looks the same after the split.
        let legacyTint = (try? container.decode(Double.self, forKey: .glassTint)).map { Self.clampTint($0 * 1.5) }
        if let light = try? container.decode(Double.self, forKey: .glassTintLight) {
            glassTintLight = Self.clampTint(light)
        } else {
            glassTintLight = legacyTint ?? 1.0
        }
        if let dark = try? container.decode(Double.self, forKey: .glassTintDark) {
            glassTintDark = Self.clampTint(dark)
        } else {
            glassTintDark = legacyTint ?? 1.0
        }
        lyricsAPIEnabled = (try? container.decode(Bool.self, forKey: .lyricsAPIEnabled)) ?? false
        lyricsAPIAddress = (try? container.decode(String.self, forKey: .lyricsAPIAddress)) ?? ""
        onlineTTMLLyrics = (try? container.decode(Bool.self, forKey: .onlineTTMLLyrics)) ?? false
        let rawMirror: String? = (try? container.decodeIfPresent(String.self, forKey: .ttmlMirrorURL)) ?? nil
        if let url = rawMirror?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
            ttmlMirrorURL = url
        } else {
            ttmlMirrorURL = nil
        }
        colorTheme = (try? container.decode(String.self, forKey: .colorTheme)) ?? "Classic"
        customThemeColors = (try? container.decode([String: String].self, forKey: .customThemeColors)) ?? [:]
    }

    /// Encodes every field the decoder reads (the legacy
    /// `glassTint` is never written back — it exists only so an
    /// old save still migrates on decode).
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(audioQuality.rawValue, forKey: .audioQuality)
        try container.encode(playerStyle.rawValue, forKey: .playerStyle)
        try container.encodeIfPresent(autoSyncMinutes, forKey: .autoSyncMinutes)
        try container.encode(disabledChannels, forKey: .disabledChannels)
        try container.encode(hywKey, forKey: .hywKey)
        try container.encode(channelKeys, forKey: .channelKeys)
        try container.encode(lyricsEnabled, forKey: .lyricsEnabled)
        try container.encode(resumePlayback, forKey: .resumePlayback)
        try container.encode(lyricsInNowPlaying, forKey: .lyricsInNowPlaying)
        try container.encode(glassTintLight, forKey: .glassTintLight)
        try container.encode(glassTintDark, forKey: .glassTintDark)
        try container.encode(lyricsAPIEnabled, forKey: .lyricsAPIEnabled)
        try container.encode(lyricsAPIAddress, forKey: .lyricsAPIAddress)
        try container.encode(onlineTTMLLyrics, forKey: .onlineTTMLLyrics)
        try container.encodeIfPresent(ttmlMirrorURL, forKey: .ttmlMirrorURL)
        try container.encode(colorTheme, forKey: .colorTheme)
        try container.encode(customThemeColors, forKey: .customThemeColors)
    }
}
