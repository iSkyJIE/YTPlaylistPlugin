import Foundation
import Combine
import GnoixPluginKit

// MARK: - Plugin settings store (Yingxia MusicSettingsView, adapted)
//
// Settings live in the host's preferences (GnoixModuleContext
// `preferences`, a `GnoixPreferencesProviding`) under the `aloha.*`
// keys, so they survive plugin updates and reinstalls of the host
// keep them. The store is an ObservableObject so the settings page
// and the player both react to a change without a restart.
//
// Defaults match PluginSettings: quality auto, standard style,
// auto-sync every 30 minutes, no channel disabled, no HYW key.

@MainActor
final class PluginSettingsStore: ObservableObject {
    static let audioQualityKey = "aloha.audioQuality"
    static let playerStyleKey = "aloha.playerStyle"
    static let autoSyncMinutesKey = "aloha.autoSyncMinutes"
    static let disabledChannelsKey = "aloha.disabledChannels"
    static let hywKeyKey = "aloha.hywKey"
    /// 1.0.42: per-channel keys, by channel id (Yingxia renders
    /// a key field for every channel with `keyLabel != nil`).
    static let channelKeysKey = "aloha.channelKeys"
    /// 1.0.9: glass tint (0...1), online TTML switch, TTML
    /// mirror template. Persisted like the rest so a restart
    /// never resets them.
    static let glassTintKey = "aloha.glassTint"
    static let onlineTTMLLyricsKey = "aloha.onlineTTMLLyrics"
    static let ttmlMirrorURLKey = "aloha.ttmlMirrorURL"
    /// 1.0.42: "Lyrics in Now Playing" (Yingxia
    /// `MusicRemoteControl.lyricLineKey`, #5249).
    static let lyricsInNowPlayingKey = "aloha.lyricsInNowPlaying"
    /// 1.0.31: colour theme (Yingxia `ColorTheme`) + Custom's
    /// colours, persisted like the rest so a restart never
    /// resets them.
    static let colorThemeKey = "aloha.colorTheme"
    static let customThemeColorsKey = "aloha.colorThemeCustom"

    @Published var settings: PluginSettings {
        didSet { persist() }
    }

    private let preferences: any GnoixPreferencesProviding

    init(preferences: any GnoixPreferencesProviding) {
        self.preferences = preferences
        self.settings = PluginSettingsStore.load(from: preferences)
    }

    // MARK: Load / persist

    private static func load(from preferences: any GnoixPreferencesProviding) -> PluginSettings {
        var settings = PluginSettings()
        if let raw = preferences.string(forKey: audioQualityKey),
           let quality = AudioQualityPreference(rawValue: raw) {
            settings.audioQuality = quality
        }
        if let raw = preferences.string(forKey: playerStyleKey),
           let style = PlayerStyle(rawValue: raw) {
            settings.playerStyle = style
        }
        if let minutes = preferences.object(forKey: autoSyncMinutesKey) as? NSNumber {
            settings.autoSyncMinutes = minutes.intValue
        }
        if let disabled = preferences.object(forKey: disabledChannelsKey) as? [String] {
            settings.disabledChannels = Set(disabled)
        }
        if let key = preferences.string(forKey: hywKeyKey), !key.isEmpty {
            settings.hywKey = key
        }
        if let keys = preferences.object(forKey: channelKeysKey) as? [String: String] {
            settings.channelKeys = keys
        }
        // Migration (1.0.42): a HYW key saved before per-channel
        // keys existed moves into `channelKeys["hyw"]`; the old
        // key is kept until the user clears it.
        if settings.channelKeys["hyw"] == nil, !settings.hywKey.isEmpty {
            settings.channelKeys["hyw"] = settings.hywKey
        }
        if let tint = preferences.object(forKey: glassTintKey) as? NSNumber {
            settings.glassTint = min(1, max(0, tint.doubleValue))
        }
        if let ttml = preferences.object(forKey: onlineTTMLLyricsKey) as? NSNumber {
            settings.onlineTTMLLyrics = ttml.boolValue
        }
        if let mirror = preferences.string(forKey: ttmlMirrorURLKey), !mirror.isEmpty {
            settings.ttmlMirrorURL = mirror
        }
        // An unknown raw value falls back to Classic instead of
        // persisting a bad value (Yingxia flat-maps unknown
        // values to `.standard`).
        if let raw = preferences.string(forKey: colorThemeKey), !raw.isEmpty,
           ColorTheme(rawValue: raw) != nil {
            settings.colorTheme = raw
        }
        if let inNowPlaying = preferences.object(forKey: lyricsInNowPlayingKey) as? NSNumber {
            settings.lyricsInNowPlaying = inNowPlaying.boolValue
        }
        if let colors = preferences.object(forKey: customThemeColorsKey) as? [String: String] {
            settings.customThemeColors = colors
        }
        return settings
    }

    private func persist() {
        preferences.set(settings.audioQuality.rawValue, forKey: Self.audioQualityKey)
        preferences.set(settings.playerStyle.rawValue, forKey: Self.playerStyleKey)
        if let minutes = settings.autoSyncMinutes {
            preferences.set(NSNumber(value: minutes), forKey: Self.autoSyncMinutesKey)
        } else {
            preferences.removeObject(forKey: Self.autoSyncMinutesKey)
        }
        preferences.set(Array(settings.disabledChannels).sorted(), forKey: Self.disabledChannelsKey)
        if !settings.hywKey.isEmpty {
            preferences.set(settings.hywKey, forKey: Self.hywKeyKey)
        } else {
            preferences.removeObject(forKey: Self.hywKeyKey)
        }
        if settings.channelKeys.isEmpty {
            preferences.removeObject(forKey: Self.channelKeysKey)
        } else {
            preferences.set(settings.channelKeys, forKey: Self.channelKeysKey)
        }
        preferences.set(NSNumber(value: settings.glassTint), forKey: Self.glassTintKey)
        preferences.set(NSNumber(value: settings.lyricsInNowPlaying), forKey: Self.lyricsInNowPlayingKey)
        preferences.set(NSNumber(value: settings.onlineTTMLLyrics), forKey: Self.onlineTTMLLyricsKey)
        if let mirror = settings.ttmlMirrorURL, !mirror.isEmpty {
            preferences.set(mirror, forKey: Self.ttmlMirrorURLKey)
        } else {
            preferences.removeObject(forKey: Self.ttmlMirrorURLKey)
        }
        if settings.colorTheme == "Classic" {
            preferences.removeObject(forKey: Self.colorThemeKey)
        } else {
            preferences.set(settings.colorTheme, forKey: Self.colorThemeKey)
        }
        if settings.customThemeColors.isEmpty {
            preferences.removeObject(forKey: Self.customThemeColorsKey)
        } else {
            preferences.set(settings.customThemeColors, forKey: Self.customThemeColorsKey)
        }
    }

    // MARK: Convenience

    /// The auto-sync interval in seconds, or nil when manual.
    var autoSyncInterval: TimeInterval? {
        settings.autoSyncInterval
    }

    /// Whether the HLS rendition picker should prefer the high
    /// (LC-AAC) rendition.
    var preferHighQuality: Bool {
        settings.preferHighQuality
    }

    /// Whether a channel is switched on (not disabled).
    func isChannelEnabled(_ id: String) -> Bool {
        !settings.disabledChannels.contains(id)
    }

    func setChannel(_ id: String, enabled: Bool) {
        if enabled {
            settings.disabledChannels.remove(id)
        } else {
            settings.disabledChannels.insert(id)
        }
    }
}
