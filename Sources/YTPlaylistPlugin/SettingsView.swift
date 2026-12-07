import SwiftUI
import GnoixPluginKit

// MARK: - Settings page (Yingxia MusicSettingsView, adapted)
//
// Structure follows Yingxia's music settings — Audio Quality,
// Player Style, Sources (channels), Online Lyrics, LX Sources,
// Extensions — but only with settings that work in this plugin:
// quality, style, auto-sync interval, per-channel toggles, the
// HYW key field, the two subscription notes, (1.0.6) the LX
// source library, and (1.0.8) lyrics, extensions, source health,
// and the studio / turntable skins.
//
// Changes apply immediately (the store persists on every change
// and the player reads the live settings); no restart is needed.

struct SettingsView: View {
    @ObservedObject var settingsStore: PluginSettingsStore
    @ObservedObject var subscription: CloudMusicSubscription
    /// Imported LX sources (Phase 2). Nil when the module was
    /// created without them — the section is then hidden.
    let lxSources: LXSourceLibraryStore?
    /// Imported music extensions (Phase 4) and source health.
    /// Nil when the module was created without them — the
    /// sections are then hidden.
    let extSources: ExtLibraryStore?
    let healthStore: SourceHealthStore?
    @State private var isRefreshingSubscription = false
    @State private var subscriptionRefreshed: Date?

    init(settingsStore: PluginSettingsStore, subscription: CloudMusicSubscription, lxSources: LXSourceLibraryStore? = nil, extSources: ExtLibraryStore? = nil, healthStore: SourceHealthStore? = nil) {
        self.settingsStore = settingsStore
        self.subscription = subscription
        self.lxSources = lxSources
        self.extSources = extSources
        self.healthStore = healthStore
    }

    private var languageCode: String {
        LanguageManager.isCurrentlyEnglish() ? "en" : "zh-Hans"
    }

    var body: some View {
        Form {
            Section {
                Picker(L.string("settings.audioQuality"), selection: $settingsStore.settings.audioQuality) {
                    ForEach(AudioQualityPreference.allCases, id: \.self) { quality in
                        Text(audioQualityLabel(quality)).tag(quality)
                    }
                }
                Picker(L.string("settings.playerStyle"), selection: $settingsStore.settings.playerStyle) {
                    ForEach(PlayerStyle.allCases, id: \.self) { style in
                        Text(playerStyleLabel(style)).tag(style)
                    }
                }
                Toggle(L.string("settings.lyricsEnabled"), isOn: $settingsStore.settings.lyricsEnabled)
                Toggle(L.string("settings.resumePlayback"), isOn: $settingsStore.settings.resumePlayback)
            } header: {
                Text(L.string("settings.playback"))
            } footer: {
                Text(L.string("settings.audioQualityNote"))
            }

            Section {
                Picker(L.string("settings.autoSync"), selection: $settingsStore.settings.autoSyncMinutes) {
                    Text(L.string("settings.autoSync.15")).tag(Optional(15))
                    Text(L.string("settings.autoSync.30")).tag(Optional(30))
                    Text(L.string("settings.autoSync.60")).tag(Optional(60))
                    Text(L.string("settings.autoSync.manual")).tag(Optional<Int>.none)
                }
            } header: {
                Text(L.string("settings.sync"))
            }

            Section {
                ForEach(subscription.listing.channels, id: \.self) { channel in
                    channelRow(channel)
                }
                if subscription.listing.channels.isEmpty {
                    Text(L.string("settings.noChannels"))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(L.string("settings.sources"))
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L.string("settings.noteGD"))
                    Text(L.string("settings.noteXinghai"))
                }
            }

            // LX sources (Phase 2): the user's own imported .js
            // scripts, asked after the channels above when a track
            // cannot be resolved.
            if let lxSources {
                LXSourcesSection(store: lxSources)
            }

            // Extensions (Phase 4): the user's own imported .ext
            // scripts, asked after the LX sources.
            if let extSources {
                ExtSourcesSection(store: extSources)
            }

            // Source health (Phase 4): per-source status with a
            // probe-all button.
            if let healthStore {
                SourceHealthSection(
                    health: healthStore,
                    subscription: subscription,
                    settingsStore: settingsStore,
                    extSources: extSources
                )
            }

            Section {
                Button {
                    Task {
                        isRefreshingSubscription = true
                        await subscription.refresh()
                        isRefreshingSubscription = false
                        subscriptionRefreshed = Date()
                    }
                } label: {
                    if isRefreshingSubscription {
                        ProgressView(L.string("settings.refreshingSubscription"))
                    } else {
                        Text(L.string("settings.refreshSubscription"))
                    }
                }
                .disabled(isRefreshingSubscription)
                if let refreshed = subscriptionRefreshed {
                    Text(String(format: L.string("settings.subscriptionRefreshed"), refreshed.formatted(date: .omitted, time: .shortened)))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(L.string("settings.subscription"))
            } footer: {
                Text(L.string("settings.subscriptionNote"))
            }
        }
        .navigationTitle(L.string("settings.title"))
    }

    /// Picker labels, as literal keys so `check-project.py` can
    /// verify every one is defined in both languages.
    private func audioQualityLabel(_ quality: AudioQualityPreference) -> String {
        switch quality {
        case .auto: return L.string("settings.audioQuality.auto")
        case .high: return L.string("settings.audioQuality.high")
        case .standard: return L.string("settings.audioQuality.standard")
        }
    }

    private func playerStyleLabel(_ style: PlayerStyle) -> String {
        switch style {
        case .standard: return L.string("settings.playerStyle.standard")
        case .glass: return L.string("settings.playerStyle.glass")
        case .studio: return L.string("settings.playerStyle.studio")
        case .turntable: return L.string("settings.playerStyle.turntable")
        }
    }

    /// One channel row: toggle + name + platforms + detail, and
    /// the key field for HYW (the only keyed channel). HYW stays
    /// off until a key is entered — the toggle alone does not
    /// enable it (see `PluginSettings.hywKey`).
    @ViewBuilder
    private func channelRow(_ channel: CloudChannel) -> some View {
        let isHYW = channel.id == "hyw"
        let hasKey = !settingsStore.settings.hywKey.isEmpty
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { settingsStore.isChannelEnabled(channel.id) },
                set: { settingsStore.setChannel(channel.id, enabled: $0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(channel.displayName(languageCode: languageCode))
                        .font(.subheadline)
                    Text(channel.platforms.map { L.platformName($0) }.joined(separator: " · "))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    let detail = channel.detail(languageCode: languageCode)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if isHYW, !hasKey {
                        Text(L.string("settings.hywKeyRequired"))
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }
            if isHYW {
                SecureField(
                    L.string("settings.hywKeyPlaceholder"),
                    text: $settingsStore.settings.hywKey
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
        }
    }
}
