import SwiftUI
import GnoixPluginKit

// MARK: - Settings page (1.0.9 rewrite, Yingxia §4)
//
// Outer shell: NavigationStack, title "设置", .inline, "完成"
// button top-right (dismiss). Sections in order:
//   1. 音质 Picker (无损优先 / 仅无损 / 高 320 kbps / 标准
//      128 kbps) + the full Yingxia footnote; lyrics + resume
//      toggles sit in the same section.
//   2. 播放器样式 Picker (标准 / 玻璃 / 录音室 / 黑胶); glass
//      adds a light/dark tint slider (0–100%); footnote +
//      Pro note (free tries left, one line per Pro style).
//   3. 自动同步 interval (kept — the setting must not be lost).
//   4. 播放渠道: one Toggle per channel (name + subtitle;
//      keyed channels get a TextField for the key right below
//      the toggle); footer is the subscription file's notes
//      (multiple paragraphs); "刷新订阅" is the last row.
//   5. TTML 歌词: "在线 TTML 歌词" switch + "AMLL TTML DB
//      地址" button (value "AMLL 官方服务" / "自定义镜像",
//      opens the mirror editor) + "AMLL TTML DB" link; two
//      footnote paragraphs. Mirror editor: TextField "镜像地址"
//      (must be an HTTPS address containing %s, %p optional) +
//      "保存" + "使用官方服务".
//   6. 洛雪音乐自定义源 (LXSourcesSection).
//   7. 音乐扩展 (ExtSourcesSection).
//
// The source-health section is gone (1.0.9): the `healthStore`
// init parameter is kept only so AlohaModule's call site
// still compiles — the store itself is untouched and the
// resolver keeps recording health in the background. Changes
// apply immediately (the store persists on every change and the
// player reads the live settings); no restart is needed.

struct SettingsView: View {
    @ObservedObject var settingsStore: PluginSettingsStore
    @ObservedObject var subscription: CloudMusicSubscription
    /// Imported LX sources (Phase 2). Nil when the module was
    /// created without them — the section is then hidden.
    let lxSources: LXSourceLibraryStore?
    /// Imported music extensions (Phase 4). Nil when the module
    /// was created without them — the section is then hidden.
    let extSources: ExtLibraryStore?
    /// Source health (Phase 4): kept for the module call site
    /// only — no health section is shown any more (1.0.9).
    let healthStore: SourceHealthStore?
    /// The live player, when the settings page is opened from a
    /// tab that has one (1.0.42): the style picker routes
    /// through `player.setPlayerStyle(_:)` so the style applies
    /// at once while Now Playing is open, instead of waiting
    /// for the next open. Nil from the module's settings entry
    /// before the tab was ever opened — the picker then writes
    /// the setting directly, as before.
    let player: PlayerViewModel?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var isRefreshingSubscription = false
    @State private var subscriptionRefreshed: Date?
    @State private var isShowingTTMLMirrorEditor = false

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
        NavigationStack {
            settingsForm
            .navigationTitle(L.string("settings.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.string("settings.done")) { dismiss() }
                }
            }
            .sheet(isPresented: $isShowingTTMLMirrorEditor) {
                TTMLMirrorEditorView(settingsStore: settingsStore)
            }
        }
    }

    /// The settings form. Yingxia `settingsForm` / `settingsRows`
    /// / `settingsSwitch`: the form takes the system's accent,
    /// not the theme's (1.0.35 — the 1.0.34 theme tint is gone);
    /// every switch is iOS's own green (a switch tinted with
    /// the theme accent turned black under Classic, white in
    /// dark mode). The settings page takes no theme colours at
    /// all (Jack 2026-12-08 15:07 HST): no theme canvas behind
    /// the form, no theme row fill — the plain iOS system look.
    /// The picker page inherits this tint through the
    /// navigation stack.
    private var settingsForm: some View {
        Form {
            Group {
                audioQualitySection
                lyricsInNowPlayingSection
                playerStyleSection
                colorThemeSection
                autoSyncSection
                channelsSection
                ttmlSection

                // LX sources (Phase 2): the user's own imported
                // .js scripts, asked after the channels above when
                // a track cannot be resolved.
                if let lxSources {
                    LXSourcesSection(store: lxSources)
                }

                // Extensions (Phase 4): the user's own imported
                // .ext scripts, asked after the LX sources.
                if let extSources {
                    ExtSourcesSection(store: extSources)
                }
            }
        }
        .tint(Color.accentColor)
        .scrollContentBackground(.automatic)
    }

    // MARK: - 1. Audio quality

    private var audioQualitySection: some View {
        Section {
            Picker(L.string("settings.audioQuality"), selection: $settingsStore.settings.audioQuality) {
                ForEach(AudioQualityPreference.allCases, id: \.self) { quality in
                    Text(audioQualityLabel(quality)).tag(quality)
                }
            }
            Toggle(L.string("settings.lyricsEnabled"), isOn: $settingsStore.settings.lyricsEnabled)
                .tint(.green)
            Toggle(L.string("settings.resumePlayback"), isOn: $settingsStore.settings.resumePlayback)
                .tint(.green)
        } header: {
            Text(L.string("settings.playback"))
        } footer: {
            Text(L.string("settings.audioQualityNote109"))
        }
    }

    /// "Lyrics in Now Playing" (Yingxia #5249): its own section
    /// with the footer, as in Yingxia's `MusicSettingsView` — the
    /// car's Now Playing screen has no lyrics of its own, so the
    /// sung line takes the title's place on the Lock Screen /
    /// CarPlay when this is on. Off unless switched on.
    private var lyricsInNowPlayingSection: some View {
        Section {
            Toggle(L.string("settings.lyricsInNowPlaying"), isOn: $settingsStore.settings.lyricsInNowPlaying)
                .tint(.green)
        } footer: {
            Text(L.string("settings.lyricsInNowPlayingNote"))
        }
    }

    /// Picker labels, as literal keys so `check-project.py` can
    /// verify every one is defined in both languages.
    private func audioQualityLabel(_ quality: AudioQualityPreference) -> String {
        switch quality {
        case .losslessFirst: return L.string("settings.audioQuality.losslessFirst")
        case .losslessOnly: return L.string("settings.audioQuality.losslessOnly")
        case .high: return L.string("settings.audioQuality.high")
        case .standard: return L.string("settings.audioQuality.standard")
        }
    }

    // MARK: - 2. Player style

    private var playerStyleSection: some View {
        Section {
            // The style applies at once while Now Playing is open:
            // `setPlayerStyle` writes the setting AND the live
            // `presentedStyle` (1.0.42 — writing the setting
            // alone only took effect on the next open).
            Picker(L.string("settings.playerStyle"), selection: Binding(
                get: { settingsStore.settings.playerStyle },
                set: { if let player { player.setPlayerStyle($0) } else { settingsStore.settings.playerStyle = $0 } }
            )) {
                ForEach(PlayerStyle.allCases, id: \.self) { style in
                    Text(playerStyleLabel(style)).tag(style)
                }
            }
            if settingsStore.settings.playerStyle == .glass {
                HStack {
                    Text(L.string("settings.glassTint.light"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { settingsStore.settings.glassTint * 100 },
                            set: { settingsStore.settings.glassTint = $0 / 100 }
                        ),
                        in: 0...100,
                        step: 1
                    )
                    Text(L.string("settings.glassTint.dark"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("\(Int(settingsStore.settings.glassTint * 100))%")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 36, alignment: .trailing)
                }
            }
        } header: {
            Text(L.string("settings.playerStyle"))
        } footer: {
            Text(L.string("settings.styleFootnote"))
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

    // MARK: - 2b. Colour theme (1.0.31, Yingxia ColorThemes)

    private var colorThemeSection: some View {
        Section {
            NavigationLink {
                ColorThemeSettingsView(settingsStore: settingsStore)
            } label: {
                HStack(spacing: 10) {
                    ColorThemeSwatch(palette: settingsStore.settings.themePalette, dark: colorScheme == .dark)
                        .frame(width: 44, height: 28)
                    Text(settingsStore.settings.theme.title)
                    Spacer()
                }
            }
        } header: {
            Text(L.string("Color Theme"))
        }
    }

    // MARK: - 3. Auto-sync (kept)

    private var autoSyncSection: some View {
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
    }

    // MARK: - 4. Channels

    private var channelsSection: some View {
        Section {
            ForEach(subscription.listing.channels, id: \.self) { channel in
                channelRow(channel)
            }
            if subscription.listing.channels.isEmpty {
                Text(L.string("settings.noChannels"))
                    .foregroundStyle(.secondary)
            }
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
            Text(L.string("settings.sources"))
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(subscription.listing.notes(languageCode: languageCode), id: \.self) { note in
                    Text(note)
                }
            }
        }
    }

    /// One channel row: toggle + name + platforms + detail, and
    /// a key field for every channel that declares one (Yingxia
    /// renders a TextField for every channel with `keyLabel !=
    /// nil`, `MusicPlayerViews.swift:638-644` — not just HYW).
    /// HYW stays off until a key is entered — the toggle alone
    /// does not enable it (see `PluginSettings.hywKey`).
    @ViewBuilder
    private func channelRow(_ channel: CloudChannel) -> some View {
        let keyLabel = channel.keyLabel(languageCode: languageCode)
        let hasKey = !(keyLabel == nil || settingsStore.settings.key(for: channel.id).isEmpty)
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { settingsStore.isChannelEnabled(channel.id) },
                set: { settingsStore.setChannel(channel.id, enabled: $0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(channel.displayName(languageCode: languageCode))
                        .font(.subheadline)
                    let detail = channel.detail(languageCode: languageCode)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if keyLabel != nil, !hasKey {
                        Text(L.string("settings.hywKeyRequired"))
                            .font(.footnote)
                            .foregroundStyle(settingsStore.settings.themeAmber)
                    }
                }
            }
            // Yingxia `settingsSwitch`: switches are iOS's own
            // green, never the theme accent.
            .tint(.green)
            if let keyLabel {
                SecureField(
                    keyLabel,
                    text: Binding(
                        get: { settingsStore.settings.channelKeys[channel.id] ?? "" },
                        set: {
                            settingsStore.settings.channelKeys[channel.id] = $0
                            if channel.id == "hyw" { settingsStore.settings.hywKey = $0 }
                        }
                    )
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
        }
    }

    // MARK: - 5. TTML lyrics

    private var ttmlSection: some View {
        Section {
            Toggle(L.string("settings.ttml.enabled"), isOn: $settingsStore.settings.onlineTTMLLyrics)
                .tint(.green)
            Button {
                isShowingTTMLMirrorEditor = true
            } label: {
                HStack {
                    Text(L.string("settings.ttml.address"))
                    Spacer()
                    Text(settingsStore.settings.ttmlMirrorURL == nil
                         ? L.string("settings.ttml.official")
                         : L.string("settings.ttml.custom"))
                        .foregroundStyle(.secondary)
                }
            }
            Link(L.string("settings.ttml.link"), destination: URL(string: "https://github.com/amll-dev/amll-ttml-db")!)
        } header: {
            Text(L.string("settings.ttml.title"))
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text(L.string("settings.ttml.footnote1"))
                Text(L.string("settings.ttml.footnote2"))
            }
        }
    }
}

// MARK: - TTML mirror editor

/// The AMLL TTML DB mirror address: must be an HTTPS address
/// containing `%s` (`%p` optional). "保存" stores it; "使用官方
/// 服务" clears it back to the official service.
struct TTMLMirrorEditorView: View {
    @ObservedObject var settingsStore: PluginSettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L.string("settings.ttml.mirrorPlaceholder"), text: $urlText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } footer: {
                    Text(L.string("settings.ttml.mirrorHint"))
                }
                Section {
                    Button(L.string("settings.ttml.useOfficial")) {
                        settingsStore.settings.ttmlMirrorURL = nil
                        dismiss()
                    }
                }
            }
            // Same settings styling as the settings page
            // (1.0.37): system accent, no theme colours — the
            // plain iOS system look (Jack 2026-12-08 15:07 HST).
            .tint(Color.accentColor)
            .scrollContentBackground(.automatic)
            .navigationTitle(L.string("settings.ttml.address"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L.string("lyrics.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.string("lyrics.save")) {
                        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard trimmed.hasPrefix("https://"), trimmed.contains("%s") else {
                            errorMessage = L.string("settings.ttml.invalid")
                            return
                        }
                        settingsStore.settings.ttmlMirrorURL = trimmed
                        dismiss()
                    }
                }
            }
            .onAppear {
                urlText = settingsStore.settings.ttmlMirrorURL ?? ""
            }
        }
    }
}
