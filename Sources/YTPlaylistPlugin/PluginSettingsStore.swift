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
