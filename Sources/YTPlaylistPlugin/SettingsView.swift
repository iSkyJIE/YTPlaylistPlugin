import SwiftUI
import UIKit
import GnoixPluginKit

// MARK: - Glass card settings (1.0.118, Yingxia SettingsDashboard)
//
// Jack 2026-12-11: the music settings page takes Yingxia's
// app-settings frame style — glass cards on the colour theme's
// canvas, under EVERY theme including Classic (Classic's own
// palette paints the canvas; no plain unthemed page). Yingxia
// keeps the grouped Form and makes each section read as one
// frosted card: rows get a glass background and the list rounds
// the section's first/last rows (`SettingsCardSection` /
// `settingsRows(glass:)`, `App/SettingsView.swift`), cards sit
// 20pt apart (`.listSectionSpacing(20)`) over the theme canvas
// plus a slow glow (`SettingsGlow`, `App/SettingsDashboard.swift`).
// Adaptations: the glow's blooms take the theme's decor/accent
// colours instead of Yingxia's fixed app-icon colours, so the
// colouring follows the picked theme (Jack: "配色也要应用配色
// 主题"); Classic's canvas is its palette backdrop (pale in
// light, navy in dark). The settings store travels in the
// environment from the settings page and each page observes
// it, so pushed pages and sheets recolour live when the theme
// changes (1.0.122); pages opened outside Settings
// (Now Playing's Sound/Lyrics sheets, forced dark) get no theme
// and keep their plain form.
//
// (1.0.120) Jack, on device: the sections read as flat pale
// cards, "没有玻璃框体", and the switches were still iOS
// green. The veil formula was Yingxia's verbatim
// (`SettingsGlassRow`, `App/SettingsDashboard.swift:56-72`);
// what defines Yingxia's dashboard cards as glass frames is
// the plate around them (`SettingsGlassPlate`, :74-90): a
// white fill under real glass (`glassSurface(.regular)`) with
// a 1pt `Color.primary` stroke (0.1 light / 0.16 dark).
// Toggles and picker values take the theme accent (see
// `SettingsGlassPageModifier`): Yingxia deliberately keeps
// switches iOS green (`settingsSwitch`,
// `App/SettingsView.swift:1011-1017`) and the form on the
// system blue (`systemAccent`, :217-224; `settingsForm`,
// :966-968) — Jack overrode both on 2026-12-11.
//
// (1.0.122) The 1.0.120 attempt at that plate edge — each
// row background reported its frame and the page stroked the
// perimeter of each run of rows in an overlay, over a soft
// shadow — drew outlines offset from the cards, over
// footnotes and headers, with empty boxes between sections
// (Jack's screenshot, 2026-12-11 03:11 HST: "乱七八糟了").
// Jack: "修改回去之前那种吧框体吧，然后设置页的其他页也
// 应用上" — back to the previous frame, applied to the
// settings sub-pages too. So the overlay, the frame
// reporting and the shadow are gone and the card is the
// 1.0.119 construction again: grouped Form, glass row
// backgrounds, theme canvas (+ glow on the main page),
// cards 20pt apart. Every settings surface takes the same
// construction through `settingsGlassRows()` +
// `settingsGlassPage()`: the main page (LX / extensions /
// servers / local sections included), Color Theme, Sound,
// Lyrics Appearance, the TTML mirror editor, the My Lyrics
// Server editor and the music server editor. The 1.0.120
// theme tinting stays.

/// (1.0.122) The environment carries the settings STORE, not
/// a `PluginSettings` snapshot: the snapshot was taken by the
/// main settings page, and while a sub-page (the theme
/// picker) covers it, that page does not recompute — so the
/// pushed page kept painting the old palette and the theme
/// only took effect after switching pages (Jack 2026-12-11
/// 03:14 HST: "配色主题需要即时生效，现在要切页才生效").
/// Pages observe the store themselves
/// (`SettingsGlassPageContent`), so a pick — or a custom
/// colour edit — recolours the page it was made on at once.
// (1.0.128) The store is threaded EXPLICITLY to every
// settings page, never through the environment: the
// environment value was set on the settings form inside its
// NavigationStack (1.0.122), and it did not reach pushed
// pages or sheets on device — Sound, Lyrics Appearance,
// Color Theme and the editors stayed plain, and picking a
// theme did not recolour the page it was picked on (Jack
// 2026-12-11 03:56 HST: "设置页还有好多子页没修改框体和
// 配色主题，而且设置页的配色也没有即时生效"). Every page
// now receives the one shared store as a parameter and
// observes it in `SettingsGlassPageContent`.

/// Light behind the settings page (Yingxia `SettingsGlow`,
/// `App/SettingsDashboard.swift`): three slow radial blooms over
/// the theme canvas, drifting on a 16-second autoreversing ease.
/// Bloom colours are the theme's decor/accent (see above);
/// opacities, radii and drift positions are Yingxia's.
struct SettingsGlowView: View {
    let settings: PluginSettings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drift = false

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            let strength = scheme == .dark ? 1.0 : 0.6
            let decor = settings.themePalette.regions?.decor ?? ThemeRegions.standardDecor
            ZStack {
                bloom(decor[1], radius: w * 0.95, opacity: 0.5 * strength)
                    .position(x: drift ? w * 0.12 : w * 0.3, y: drift ? h * 0.02 : h * 0.08)
                bloom(decor[0], radius: w * 0.8, opacity: 0.34 * strength)
                    .position(x: drift ? w * 0.95 : w * 0.8, y: drift ? h * 0.26 : h * 0.18)
                bloom(settings.themePalette.accent, radius: w * 0.85, opacity: 0.2 * strength)
                    .position(x: drift ? w * 0.25 : w * 0.4, y: drift ? h * 0.72 : h * 0.62)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 16).repeatForever(autoreverses: true)) { drift = true }
        }
    }

    private func bloom(_ color: Color, radius: CGFloat, opacity: Double) -> some View {
        Circle()
            .fill(RadialGradient(colors: [color.opacity(opacity), color.opacity(opacity * 0.35), color.opacity(0)],
                                 center: .center, startRadius: 0, endRadius: radius))
            .frame(width: radius * 2, height: radius * 2)
    }
}

/// A row of a frosted card, edge to edge (Yingxia
/// `SettingsGlassRow`, `App/SettingsDashboard.swift:56-72`):
/// over the glow a white veil that keeps the glow's colour;
/// elsewhere a near-white frost. Material rather than glass,
/// which would light every row's edge.
struct SettingsGlassRowView: View {
    var onGlow: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if onGlow {
            Rectangle().fill(.white.opacity(colorScheme == .dark ? 0.1 : 0.45))
        } else {
            Rectangle().fill(.white.opacity(colorScheme == .dark ? 0.05 : 0.75)).frostedSurface(in: Rectangle())
        }
    }
}

extension View {
    /// Section rows as one frosted card (Yingxia
    /// `settingsRows(glass: true)`): apply to the Form's content
    /// Group. No store (outside Settings): rows stay plain.
    /// (1.0.133) Glow defaults ON for every settings page:
    /// sub-pages took the off-glow frost formula (white
    /// 0.05/0.75 + ultraThinMaterial, no blooms) while the
    /// settings home took the on-glow veil (white 0.1/0.45
    /// over the blooms), so their cards were a different kind
    /// (Jack 2026-12-11 04:44 HST: "设置页，其他子页的框体
    /// 不是设置页首页那种"). Yingxia's `settingsForm` puts
    /// glow on its main page only; Jack's ruling governs —
    /// every settings page renders the home page's card.
    @ViewBuilder func settingsGlassRows(store: PluginSettingsStore?, glow: Bool = true) -> some View {
        modifier(SettingsGlassRowsModifier(store: store, glow: glow))
    }

    /// The glass settings page chrome (Yingxia `settingsForm`):
    /// theme canvas for every theme including Classic, glow
    /// on every settings page (1.0.133, see above), cards
    /// 20pt apart, 14pt above the first card. No store: the
    /// plain form, unchanged.
    @ViewBuilder func settingsGlassPage(store: PluginSettingsStore?, glow: Bool = true) -> some View {
        modifier(SettingsGlassPageModifier(store: store, glow: glow))
    }
}

private struct SettingsGlassRowsModifier: ViewModifier {
    var store: PluginSettingsStore?
    var glow: Bool = false
    func body(content: Content) -> some View {
        if store != nil {
            content.listRowBackground(SettingsGlassRowView(onGlow: glow))
        } else {
            content
        }
    }
}

private struct SettingsGlassPageModifier: ViewModifier {
    var store: PluginSettingsStore?
    var glow: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if let store {
            SettingsGlassPageContent(store: store, glow: glow) { content }
        } else {
            content
        }
    }
}

/// The glass page chrome, observing the settings store so a
/// theme pick (or custom colour edit) recolours this page
/// immediately, without waiting for the covered settings page
/// to recompute and re-seed the environment (1.0.122).
private struct SettingsGlassPageContent<Content: View>: View {
    @ObservedObject var store: PluginSettingsStore
    var glow: Bool
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = store.settings
        content
            .scrollContentBackground(.hidden)
            .listSectionSpacing(20)
            .contentMargins(.top, 14, for: .scrollContent)
            // (1.0.120) Switches, picker values, sliders,
            // links and checkmarks take the theme's accent
            // (Jack 2026-12-11), overriding Yingxia's iOS-green
            // switches and system-blue form tint — Classic
            // included (1.0.126: its dark accent is the neutral
            // grey darkened, no longer near-white).
            .tint(theme.themePalette.accent)
            .background {
                ThemeCanvas(palette: theme.themePalette, dark: scheme == .dark)
                    .ignoresSafeArea()
                if glow { SettingsGlowView(settings: theme) }
            }
    }
}

// MARK: - Settings page (1.0.9 rewrite, Yingxia §4)
//
// Outer shell: NavigationStack, title "设置", .inline, "完成"
// button top-right (dismiss). Sections in order:
//   1. 音质 Picker (无损优先 / 仅无损 / 高 320 kbps / 标准
//      128 kbps) + the full Yingxia footnote (1.0.47: the
//      lyrics + resume toggles that used to sit here are gone —
//      Yingxia `MusicSettingsView` has no such toggles,
//      `MusicPlayerViews.swift:595-600`).
//   2. 播放器样式 Picker (标准 / 玻璃 / 录音室 / 黑胶); glass
//      adds a light tint slider and a dark tint slider (0–150%,
//      step 5%; 1.0.102, Yingxia `MusicPlayerSkins.swift:321-360`:
//      the single 0–100% slider is split per theme); footnote +
//      Pro note (free tries left, one line per Pro style).
//   3. 自动同步 interval (kept — Yingxia has no such setting,
//      but the plugin's saved YouTube/Spotify playlists
//      re-fetch on it: `AlohaHomeView.autoSyncIfNeeded` reads
//      `settingsStore.autoSyncInterval`, so the row must stay
//      editable. Restored 1.0.47 after the audit deleted it on
//      the mistaken claim that nothing read it.)
//   4. 播放渠道: one Toggle per channel (name + subtitle);
//      keyed channels get a TextField for the key as a
//      separate row after the toggles (Yingxia); footer is
//      the subscription file's notes (multiple paragraphs).
//      (1.0.47: the "刷新订阅" button is gone — Yingxia has
//      no refresh button in settings, and the home view
//      already refreshes the subscription on launch.)
//   4b. 锁屏/车载歌词行 (Yingxia order: after channels).
//   4c. 歌词外观 (1.0.102, Yingxia `MusicPlayerViews.swift:698-714`):
//      "Lyrics Appearance" 行 + 取值 (Default/Custom)，进歌词
//      外观页（字体/字号/行距/三色/重置/显示下一行/悬浮歌词）。
//   5. TTML 歌词: "在线 TTML 歌词" switch + "AMLL TTML DB
//      地址" button (value "AMLL 官方服务" / "自定义镜像",
//      opens the mirror editor) + "AMLL TTML DB" link; two
//      footnote paragraphs. Mirror editor: TextField "镜像地址"
//      (must be an HTTPS address containing %s, %p optional) +
//      "保存" + "使用官方服务".
//   5b. 我的歌词服务器 (1.0.102, Yingxia
//      `MusicOnlineLyricsSettings.swift:124-168,170-229`):
//      "Use My Lyrics Server" 开关 + "Server Address" 行，进编
//      辑器（HTTPS 地址，{title}/{artist}/{album}/{duration}
//      占位或查询项，返回 LRC/TTML/JSON）。
//   6. 洛雪音乐自定义源 (LXSourcesSection).
//   7. 音乐扩展 (ExtSourcesSection).
//   8. 音乐服务器 (MusicServersSection, 1.0.93).
//   9. 本地音乐 (MusicLocalFoldersSection, 1.0.93, last).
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
    /// The listener's own music (1.0.93): servers and local
    /// folders, the same optional-store threading as `lxSources`
    /// / `extSources` above — nil when the module was created
    /// without it, and the sections are then hidden. The model
    /// itself is the shared `MusicOwnModel.shared`, created once
    /// in the module (`AlohaModule.sharedStores`).
    let ownModel: MusicOwnModel?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var isShowingTTMLMirrorEditor = false
    @State private var isShowingLyricsServerEditor = false

    init(settingsStore: PluginSettingsStore, subscription: CloudMusicSubscription, lxSources: LXSourceLibraryStore? = nil, extSources: ExtLibraryStore? = nil, healthStore: SourceHealthStore? = nil, player: PlayerViewModel? = nil, ownModel: MusicOwnModel? = nil) {
        self.settingsStore = settingsStore
        self.subscription = subscription
        self.lxSources = lxSources
        self.extSources = extSources
        self.healthStore = healthStore
        self.player = player
        self.ownModel = ownModel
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
            .sheet(isPresented: $isShowingLyricsServerEditor) {
                LyricsServerEditorView(settingsStore: settingsStore)
            }
        }
        // (1.0.120) The toolbar's Done takes the theme accent
        // too (Jack 2026-12-11), Classic included. The form's
        // own tint is in `SettingsGlassPageModifier`.
        .tint(settingsStore.settings.themePalette.accent)
    }

    /// The settings form. (1.0.120) Switches, picker values
    /// and the rest take the theme accent (Jack 2026-12-11),
    /// overriding Yingxia's iOS-green switches
    /// (`settingsSwitch`, `App/SettingsView.swift:1011-1017`)
    /// and system-blue form tint (`systemAccent`, :217-224).
    /// (1.0.118) Glass card sections on the theme
    /// canvas + glow under every theme including Classic
    /// (Yingxia `settingsForm(glow:)` / `settingsRows(glass:)`;
    /// Jack 2026-12-11, superseding the 2026-12-08 Classic-plain
    /// rule). The picker page inherits this tint through the
    /// navigation stack.
    private var settingsForm: some View {
        Form {
            Group {
                audioQualitySection
                soundSection
                playerStyleSection
                colorThemeSection
                autoSyncSection
                // Yingxia `MusicSettingsView`
                // (`MusicPlayerViews.swift:602`): the channels
                // section only exists when there are channels.
                if !subscription.listing.channels.isEmpty {
                    channelsSection
                }
                lyricsAppearanceSection
                lyricsInNowPlayingSection
                ttmlSection
                lyricsServerSection

                // LX sources (Phase 2): the user's own imported
                // .js scripts, asked after the channels above when
                // a track cannot be resolved.
                if let lxSources {
                    LXSourcesSection(settingsStore: settingsStore, store: lxSources)
                }

                // Extensions (Phase 4): the user's own imported
                // .ext scripts, asked after the LX sources.
                if let extSources {
                    ExtSourcesSection(settingsStore: settingsStore, store: extSources)
                }

                // Music servers, then local music (1.0.93):
                // Yingxia's settings tail order
                // (`MusicPlayerViews.swift:716-719`, 65b207d) —
                // LX sources → extensions → servers → local
                // folders, the local section last.
                if let ownModel {
                    MusicServersSection(own: ownModel, settingsStore: settingsStore)
                    MusicLocalFoldersSection(own: ownModel, settingsStore: settingsStore)
                }
            }
            .settingsGlassRows(store: settingsStore, glow: true)
        }
        // (1.0.118) Glass cards on the theme canvas + glow, every
        // theme including Classic (Jack 2026-12-11; supersedes
        // the 2026-12-08 Classic-plain rule for this page).
        .settingsGlassPage(store: settingsStore, glow: true)
    }

    // MARK: - 1. Audio quality

    /// Yingxia `MusicSettingsView`
    /// (`MusicPlayerViews.swift:595-600`): the quality section
    /// is the Picker plus the footnote only — no toggles.
    /// (1.0.47: the "显示歌词" and "断点续播" toggles are
    /// deleted. Yingxia has neither: lyrics are always loaded
    /// and resume is automatic (`MusicRecovery`); both
    /// settings default to on, so deleting the rows restores
    /// Yingxia behaviour.)
    private var audioQualitySection: some View {
        Section {
            Picker(L.string("settings.audioQuality"), selection: $settingsStore.settings.audioQuality) {
                ForEach(AudioQualityPreference.allCases, id: \.self) { quality in
                    Text(audioQualityLabel(quality)).tag(quality)
                }
            }
        } footer: {
            Text(L.string("settings.audioQualityNote109"))
        }
    }

    /// "Sound" (1.0.106, Yingxia `MusicSettingsView` sound row,
    /// `App/MusicPlayerViews.swift:663-670,765-775`): after Audio
    /// Quality, before Player Style — the row shows the summary
    /// ("Off", "Rock · Crossfade", …) and pushes the sound page.
    private var soundSection: some View {
        Section {
            NavigationLink {
                MusicSoundForm(accent: settingsStore.settings.themeAccent,
                               amber: settingsStore.settings.themeAmber,
                               settingsStore: settingsStore)
                    .navigationTitle(L.string("sound.title"))
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                HStack {
                    Label(L.string("sound.title"), systemImage: "slider.vertical.3")
                    Spacer()
                    Text(MusicSoundController.shared.summary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("music.settings.sound")
        }
    }

    /// "Lyrics Appearance" (1.0.102, Yingxia
    /// `MusicPlayerViews.swift:698-714`): the row opens the
    /// lyrics-appearance page; the value is Default while the
    /// look is standard, Custom once anything changed (Yingxia
    /// `lookValue`, `MusicPlayerViews.swift:761-763`).
    private var lyricsAppearanceSection: some View {
        Section {
            NavigationLink {
                LyricsAppearanceView(settingsStore: settingsStore)
            } label: {
                HStack {
                    Text(L.string("lyrics.appearance"))
                    Spacer()
                    Text(lookValue).foregroundStyle(.secondary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("music.lyricsLook.open")
        } header: {
            Text(L.string("lyrics.title"))
        } footer: {
            Text(L.string("lyrics.appearance.note"))
        }
    }

    private var lookValue: String {
        LyricsLook.shared.appearance.isStandard
            ? L.string("lyrics.appearance.default") : L.string("lyrics.appearance.custom")
    }

    /// "Lyrics in Now Playing" (Yingxia #5249): its own section
    /// with the footer, as in Yingxia's `MusicSettingsView` — the
    /// car's Now Playing screen has no lyrics of its own, so the
    /// sung line takes the title's place on the Lock Screen /
    /// CarPlay when this is on. Off unless switched on.
    private var lyricsInNowPlayingSection: some View {
        Section {
            Toggle(L.string("settings.lyricsInNowPlaying"), isOn: $settingsStore.settings.lyricsInNowPlaying)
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
            .accessibilityIdentifier("music.playerSkin")
            if settingsStore.settings.playerStyle == .glass {
                // (1.0.102) Two sliders, one per theme (Yingxia
                // `MusicPlayerStyleSection.tint`,
                // `App/MusicPlayerSkins.swift:321-360`): range
                // 0–1.5, step 0.05, 1 is the material as designed.
                tintRow(L.string("settings.glassTint.lightMode"), value: $settingsStore.settings.glassTintLight)
                tintRow(L.string("settings.glassTint.darkMode"), value: $settingsStore.settings.glassTintDark)
            }
        } footer: {
            if settingsStore.settings.playerStyle == .glass {
                Text(L.string("settings.glassTint.note"))
            } else {
                Text(L.string("settings.styleFootnote"))
            }
        }
    }

    /// One glass-tint slider (Yingxia
    /// `MusicPlayerStyleSection.tint`,
    /// `App/MusicPlayerSkins.swift:355-362`): the slider plus the
    /// percentage, 44pt wide, monospaced digits.
    private func tintRow(_ title: String, value: Binding<Double>) -> some View {
        LabeledContent(title) {
            HStack(spacing: 10) {
                Slider(value: value, in: LiquidGlass.tintRange, step: 0.05).frame(maxWidth: 200)
                Text("\(Int((value.wrappedValue * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
            }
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

    // MARK: - 3. Auto-sync (kept, restored 1.0.47)
    //
    // Yingxia has no such setting. Kept because the plugin's
    // saved YouTube/Spotify playlists re-fetch on it
    // (`AlohaHomeView.autoSyncIfNeeded` reads
    // `settingsStore.autoSyncInterval`): without this row the
    // interval would be stuck at its last saved value with no
    // way to change it. The 1.0.47 audit deleted it on the
    // claim that nothing read it — that was wrong.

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
            // Yingxia `MusicSettingsView` (`MusicPlayerViews.swift:620-626`): the key fields are
            // separate rows after all the toggles, not one field under each toggle.
            ForEach(subscription.listing.channels.filter { $0.keyLabel(languageCode: languageCode) != nil }, id: \.self) { channel in
                TextField(
                    channel.keyLabel(languageCode: languageCode) ?? channel.displayName(languageCode: languageCode),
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
        } header: {
            Text(L.string("settings.sources"))
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(subscription.listing.notes(languageCode: languageCode), id: \.self) { note in
                    Text(note)
                }
            }
        }
    }

    /// One channel row: toggle + name + detail (Yingxia
    /// `MusicSettingsView`, `MusicPlayerViews.swift:608-613`:
    /// name unstyled, detail `.caption` secondary). Keyed
    /// channels get their field as a separate row after the
    /// toggles (see `channelsSection`), not here.
    /// HYW stays off until a key is entered — the toggle alone
    /// does not enable it (see `PluginSettings.hywKey`).
    @ViewBuilder
    private func channelRow(_ channel: CloudChannel) -> some View {
        Toggle(isOn: Binding(
            get: { settingsStore.isChannelEnabled(channel.id) },
            set: { settingsStore.setChannel(channel.id, enabled: $0) }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text(channel.displayName(languageCode: languageCode))
                let detail = channel.detail(languageCode: languageCode)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        // Switch tint: the theme accent from the settings form
        // (Jack 2026-12-11; Yingxia's own is iOS green).
            }

    // MARK: - 5. TTML lyrics

    /// "Official AMLL Service" / "Custom Mirror" (Yingxia
    /// `MusicOnlineLyricsSection.source`,
    /// `MusicOnlineLyricsSettings.swift:14-17`).
    private var ttmlSource: String {
        settingsStore.settings.ttmlMirrorURL == nil
            ? L.string("settings.ttml.official")
            : L.string("settings.ttml.custom")
    }

    private var ttmlSection: some View {
        Section {
            Toggle(L.string("settings.ttml.enabled"), isOn: $settingsStore.settings.onlineTTMLLyrics)
                            Button {
                isShowingTTMLMirrorEditor = true
            } label: {
                HStack {
                    Text(L.string("settings.ttml.address"))
                    Spacer()
                    Text(ttmlSource)
                        .foregroundStyle(.secondary)
                }
            }
            // Yingxia `MusicOnlineLyricsSection`
            // (`MusicOnlineLyricsSettings.swift:38-39`).
            .accessibilityIdentifier("music.lyrics.address")
            .accessibilityValue(ttmlSource)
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

    // MARK: - 5b. My Lyrics Server

    /// The listener's own lyrics server (1.0.102, Yingxia
    /// `MusicLyricsServerSection`,
    /// `App/MusicOnlineLyricsSettings.swift:124-168`): the toggle
    /// is disabled until an address is set; the address row shows
    /// the server's host, or "Not Set".
    private var lyricsServerSection: some View {
        Section {
            Toggle(L.string("lyrics.server.use"), isOn: $settingsStore.settings.lyricsAPIEnabled)
                                .disabled(settingsStore.settings.lyricsAPIAddress.isEmpty)
                .accessibilityIdentifier("music.lyricsServer.enabled")
            Button {
                isShowingLyricsServerEditor = true
            } label: {
                HStack {
                    Text(L.string("lyrics.server.address"))
                    Spacer()
                    Text(serverAddressValue)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .accessibilityIdentifier("music.lyricsServer.address")
        } header: {
            Text(L.string("lyrics.server"))
        } footer: {
            Text(L.string("lyrics.server.note"))
        }
    }

    private var serverAddressValue: String {
        URLComponents(string: settingsStore.settings.lyricsAPIAddress)?.host ?? L.string("lyrics.server.notSet")
    }
}

// MARK: - TTML mirror editor

/// The AMLL TTML DB mirror address (Yingxia
/// `MusicLyricsMirrorEditor`, `MusicOnlineLyricsSettings.swift:56-121`): an empty address means the
/// official service, so an empty draft is valid; otherwise it must be an HTTPS address containing
/// `%s` (`%p` optional). The hint shows live while the draft is invalid; "Save" is a row button,
/// disabled until the draft is valid; "Use Official Service" clears the draft and saves.
struct TTMLMirrorEditorView: View {
    @ObservedObject var settingsStore: PluginSettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""

    /// Yingxia `MusicOnlineTTMLSettings.isValidMirrorTemplate`
    /// (`Sources/TVCore/MusicOnlineTTML.swift:25-35`): empty is
    /// valid; otherwise at most 2048 bytes, containing `%s`, and
    /// parsing as an HTTPS URL with a host and no user, password
    /// or fragment once `%s`/`%p` are substituted.
    private var isValid: Bool {
        let template = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        if template.isEmpty { return true }
        guard template.utf8.count <= 2_048, template.contains("%s") else { return false }
        let sample = template.replacingOccurrences(of: "%s", with: "123")
            .replacingOccurrences(of: "%p", with: "ncm-lyrics")
        guard sample.removingPercentEncoding != nil,
              let url = URLComponents(string: sample), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.fragment == nil, url.url != nil else { return false }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        // Yingxia `MusicOnlineLyricsSettings.swift:91`:
                        // the field's prompt IS its label, "Mirror
                        // Address" — the key is Yingxia's zh-Hans
                        // verbatim ("镜像地址"). (1.0.47: the audit left
                        // this prompt empty; an unlabeled field is not
                        // what Yingxia shows.)
                        TextField(L.string("settings.ttml.mirrorAddress"), text: $urlText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .accessibilityIdentifier("music.lyrics.mirror")
                        if !isValid {
                            Text(L.string("settings.ttml.invalid"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text(L.string("settings.ttml.mirrorHint"))
                    }
                    Section {
                        Button(L.string("lyrics.save")) {
                            save()
                        }
                        .disabled(!isValid)
                        .accessibilityIdentifier("music.lyrics.save")
                        Button(L.string("settings.ttml.useOfficial")) {
                            urlText = ""
                            save()
                        }
                        .accessibilityIdentifier("music.lyrics.official")
                    }
                }
                .settingsGlassRows(store: settingsStore)
            }
            // Same settings styling as the settings page:
            // glass cards on the theme canvas, every theme, and
            // the theme accent on controls — see `settingsForm`
            // above.
            .settingsGlassPage(store: settingsStore)
            .navigationTitle(L.string("settings.ttml.address"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.string("settings.done")) { dismiss() }
                        .foregroundStyle(settingsStore.settings.themePalette.accent)
                }
            }
            .onAppear {
                urlText = settingsStore.settings.ttmlMirrorURL ?? ""
            }
        }
    }

    private func save() {
        guard isValid else { return }
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        settingsStore.settings.ttmlMirrorURL = trimmed.isEmpty ? nil : trimmed
        dismiss()
    }
}

// MARK: - My Lyrics Server editor

/// The listener's own lyrics server address (1.0.102, Yingxia
/// `MusicLyricsServerEditor`,
/// `App/MusicOnlineLyricsSettings.swift:170-229`): an HTTPS
/// address, such as https://example.com/lyrics; the song is sent
/// as the title, artist, album and duration query items, or where
/// {title}, {artist}, {album} and {duration} appear in the
/// address. Empty is valid and clears the server. Saving a
/// non-empty address switches the server on at once; clearing it
/// switches it off.
struct LyricsServerEditorView: View {
    @ObservedObject var settingsStore: PluginSettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { trimmed.isEmpty || MusicLyricsAPISettings.isValidAddress(trimmed) }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                Section {
                    TextField(L.string("lyrics.server.address"), text: $draft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .accessibilityIdentifier("music.lyricsServer.field")
                    if !valid {
                        Text(L.string("lyrics.server.invalid"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text(L.string("lyrics.server.addressNote"))
                }
                Section {
                    Button(L.string("lyrics.save")) { save() }
                        .disabled(!valid)
                        .accessibilityIdentifier("music.lyricsServer.save")
                }
                }
                .settingsGlassRows(store: settingsStore)
            }
            .settingsGlassPage(store: settingsStore)
            .navigationTitle(L.string("lyrics.server"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.string("settings.done")) { dismiss() }
                        .foregroundStyle(settingsStore.settings.themePalette.accent)
                }
            }
            .onAppear {
                draft = settingsStore.settings.lyricsAPIAddress
            }
        }
    }

    private func save() {
        guard valid else { return }
        settingsStore.settings.lyricsAPIAddress = trimmed
        // A server set for the first time is used at once; one removed stops being asked.
        settingsStore.settings.lyricsAPIEnabled = !trimmed.isEmpty
        dismiss()
    }
}
