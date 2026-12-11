import Combine
import SwiftUI
import GnoixPluginKit

// MARK: - Aloha module
//
// Implements the host `GnoixModule` contract and nothing else. All
// services come from the injected `GnoixModuleContext` (preferences,
// theme, storage, network, logger); this module uses no host singletons
// directly and does not import any other module.
//
// The module is a native SwiftUI interface (no web view): paste any
// public YouTube playlist link, see its tracks, save it into 收藏歌单,
// and play the tracks one after another with AVPlayer — plus search
// the QQ / NetEase catalogs and play results through the music-source
// channels (see docs/YINGXIA-FULL-PORT-PLAN.md). Playback UI is hosted
// by the module itself — a Gnoix module CAN host its own player UI:
// its root view is a SwiftUI view like any other module (the YT-DLP
// template hosts its resolve/download UI the same way), and AVPlayer
// is a plain iOS framework.
//
// The host's Now Playing surface (1.0.19, restored —
// removed in 1.0.15, wrongly): the host renders its own
// floating mini music bar above the tab bar and mounts a
// full-player presenter, but only for the module registered
// as `ModuleRegistry.shared.nowPlaying`
// (`GnoixNowPlayingProviding`). The upstream MusicPlugin
// does exactly this, and the host's design puts the
// full-player presenter in its own root ZStack (Gnoix
// ContentView, "独立隔离全屏音乐播放器承载器") — the
// covers presented from there get the host window as their
// container, the same place Yingxia presents Now Playing
// from its app root. That is the mount point the tab-hosted
// covers never had: every version that presented from the
// tab strip (1.0.13, 1.0.15–1.0.18) laid the player out
// wider than the outer screen, and the 1.0.18 explicit
// frames could not fix it either (Jack 2026-12-07 23:08:
// both orientations still the wrong size, "..." menu back
// to not scrolling).
//
// Why the 1.0.14 attempt failed, and what is different now:
// 1.0.14 registered the provider in `makeRootView`, after
// the host body had already evaluated the presenter branch
// (and `ModuleRegistry.nowPlaying` is a plain weak var, so
// nothing re-triggered the host body) — the presenter was
// not mounted when the bar was first tappable, so taps did
// nothing, and when the host body later re-evaluated the
// floating bar appeared next to the in-tab bar (double mini
// bar). 1.0.19 registers at PLUGIN LOAD: the entry's
// `register()` runs in `SceneDelegate` (Gnoix loads all
// plugins before the window appears), so it eagerly creates
// the module and calls `prepareHostNowPlaying()` — the
// presenter branch sees the provider on the host's FIRST
// body evaluation. The lock screen, Control Center
// and status bar are driven by MPNowPlayingInfoCenter and
// the audio session directly, as before.
//
// 1.0.20 correction: the host's floating bar never appeared
// on Jack's device (2026-12-08 00:13 HST: mini player gone,
// no way into Now Playing) even though the 1.0.19 chain
// reads correct in source — registration at load, host
// subscribes at launch, subject fires on track start. The
// cause is undiagnosed, so the host bar is deliberately OFF
// (the track subject stays false; see the provider-state
// note below) and the in-tab strip is back as the single
// bar. The provider registration stays: the host-root
// presenter mount needs `nowPlaying != nil`, and the strip
// tap opens the player through that presenter — so the
// covers still get the host window as their container.
//
// 1.0.21 root cause found (2026-12-08 00:40 HST, Jack:
// strip is back but its tap does nothing): the load-time
// registration IS overwritten — MusicPlugin's manifest id
// is "music", which sorts after "aloha", so the host loads
// it after us and its entry takes `nowPlaying` for itself.
// 1.0.19's missing host bar and 1.0.20's dead strip tap are
// the same failure: the mounted presenter was MusicPlugin's.
// The fix is to re-assert ownership in `makeRootView`, every
// time this tab renders (see there) — the presenter the host
// mounts is then ours whenever the Aloha tab is open.
//
// One correction (build #204): the provider registers at
// load WITHOUT a view model. There is no context at load —
// the host injects it per call, and the store that builds
// one (`ShellModuleContextStore`) is host-app-only, invisible
// to plugins. The provider views observe the module and
// render the real player once the first `makeRootView`
// supplies a context (see `prepareHostNowPlaying`).
//
// The settings store and the channel subscription are created once
// from the first context and shared by the root view and the
// settings view, so a toggle flipped in settings reaches the player
// without a restart.

@MainActor
public final class AlohaModule: GnoixModule, ObservableObject {

    public static let descriptor = GnoixModuleDescriptor(
        id: "aloha",
        title: "Aloha",
        iconSystemName: "music.note.list",
        order: 10,
        version: "1.0.118"
    )

    /// No large cache is needed: playlists are small JSON (track
    /// metadata only — audio URLs are never stored) and audio streams
    /// straight from the network at play time.
    public static let capabilities: Set<GnoixCapability> = []

    /// Last context handed to a view, kept only for lifecycle logging.
    private var lastContext: GnoixModuleContext?

    /// Settings-entry registration guard: `ModuleSettingsRegistry.register`
    /// has no dedup, and `makeRootView` can be called more than once,
    /// so register exactly once per module lifetime.
    private var settingsEntryRegistered = false

    /// Register our settings page with the host. The host never calls
    /// `makeSettingsView` (verified against Gnoix source: zero call
    /// sites); the host settings page only renders entries the plugin
    /// registers itself in `ModuleSettingsRegistry`. Without this,
    /// no settings entry exists at all.
    private func registerSettingsEntry() {
        guard !settingsEntryRegistered else { return }
        settingsEntryRegistered = true
        ModuleSettingsRegistry.shared.register(ModuleSettingsEntry(
            moduleID: "aloha",
            title: "Aloha",
            iconSystemName: "music.note.list",
            tintColor: .purple,
            destination: { [weak self] in
                guard let self, let context = self.lastContext else {
                    return AnyView(Text("请先打开一次Aloha"))
                }
                let (settingsStore, subscription, lxSources, extSources, healthStore, _, _, ownModel) = self.sharedStores(context: context)
                return AnyView(SettingsView(settingsStore: settingsStore, subscription: subscription, lxSources: lxSources, extSources: extSources, healthStore: healthStore, player: sharedViewModel?.player, ownModel: ownModel))
            }
        ))
    }
    /// Shared stores, created once from the first context (see the
    /// file comment): the root view and the settings view must see
    /// the same settings and the same channel listing.
    private var sharedSettingsStore: PluginSettingsStore?
    private var sharedSubscription: CloudMusicSubscription?
    private var sharedLXSources: LXSourceLibraryStore?
    /// Phase 4 stores: imported extensions, source health,
    /// playback history, and the lyrics mirror. Created once from
    /// the first context like the others, and cleared on unload.
    private var sharedExtSources: ExtLibraryStore?
    private var sharedHealthStore: SourceHealthStore?
    private var sharedHistoryStore: PlaybackHistoryStore?
    private var sharedLyricsStore: LyricsStore?
    /// The home view model, created once from the first context
    /// like the stores (1.0.10): it owns the PlayerViewModel, so
    /// it must survive the host rebuilding the root view — the
    /// host calls `makeRootView` on every body evaluation, and a
    /// view model created per root view dies with it, taking the
    /// mini player and the playback with it. Cleared on unload.
    /// `@Published` so the host-root presenter/mini views the
    /// provider hands out at load (before any context exists)
    /// re-render the moment this appears (see
    /// `prepareHostNowPlaying`).
    @Published private(set) var sharedViewModel: AlohaViewModel?

    public init() {}

    /// Host Now Playing provider state (1.0.19–1.0.20): the
    /// subject deliberately stays `false` — the host's
    /// floating bar is OFF. 1.0.19 wired the player's track
    /// feed into it, but on Jack's device the host bar never
    /// appeared at all (2026-12-08 00:13 HST: no mini player,
    /// no way into Now Playing), even though the chain reads
    /// correct in source (registration at load, host subscribes
    /// at launch, subject fires on track start). The cause is
    /// undiagnosed; until it is, the bar must not be the only
    /// way in. The in-tab strip is the single bar (1.0.20),
    /// and the provider registration stays because the
    /// host-root presenter mount needs `nowPlaying != nil`.
    /// `hasTrack` mirrors this subject, not the player — so a
    /// host body re-evaluation can never resurrect the host
    /// bar mid-playback and make a double bar.
    private var trackSubject = CurrentValueSubject<Bool, Never>(false)
    private var nowPlayingRegistered = false

    /// Register as the host's Now Playing provider at plugin
    /// load (1.0.19). Called from the entry's `register()`,
    /// which Gnoix runs in `SceneDelegate` before the window
    /// appears — so the host's first body evaluation already
    /// sees the provider and mounts the presenter (the 1.0.14
    /// failure was registering in `makeRootView`, after that
    /// evaluation). Also registers the settings entry, so the
    /// settings page exists before the first tab open too
    /// (its destination still needs a context, which arrives
    /// with the first `makeRootView` — see `lastContext`).
    ///
    /// The shared view model is NOT built here: there is no
    /// context at load. The host contract injects
    /// `GnoixModuleContext` per call (`makeRootView` /
    /// `makeSettingsView`) and forbids host singletons, and
    /// the store that builds a context
    /// (`ShellModuleContextStore`, Gnoix/ModuleKit/Shell) lives
    /// in the host app target — invisible to plugins, which
    /// link only PluginKit (build #204 failed on exactly this
    /// reference). So the provider registers "empty": the
    /// host-root presenter view the provider hands out
    /// observes this module and renders the real presenter
    /// the moment the first `makeRootView` supplies a context
    /// and the shared view model appears (see
    /// `NowPlayingPresenterHost` below). The host bar itself
    /// is off by design in 1.0.20 — the track subject never
    /// fires, so the host never shows its floating bar and
    /// the in-tab strip is the single bar.
    public func prepareHostNowPlaying() {
        guard !nowPlayingRegistered else { return }
        nowPlayingRegistered = true
        registerSettingsEntry()
        ModuleRegistry.shared.nowPlaying = self
    }

    /// The single shared view model (1.0.10). Created once from
    /// the shared stores; every root view observes this same
    /// instance, so switching tabs and coming back keeps the
    /// current track, the mini player, and the playback.
    private func sharedViewModel(context: GnoixModuleContext) -> AlohaViewModel {
        if let viewModel = sharedViewModel {
            return viewModel
        }
        let (settingsStore, subscription, lxSources, extSources, healthStore, historyStore, lyricsStore, _) = sharedStores(context: context)
        let viewModel = AlohaViewModel(context: context, settingsStore: settingsStore, subscription: subscription, lxSources: lxSources, extSources: extSources, healthStore: healthStore, historyStore: historyStore, lyricsStore: lyricsStore)
        sharedViewModel = viewModel
        // No track feed into `trackSubject` (1.0.20): the
        // host bar stays off — see the provider-state note
        // above. The in-tab strip observes the player
        // directly, and the host-root presenter observes this
        // module's shared view model.
        return viewModel
    }

    /// One-time data migration for the 1.0.13 id rename
    /// (`ytplaylist` → `aloha`): the host keys each module's data
    /// directory by module id, so the new install starts with an
    /// empty directory while the old one still holds the saved
    /// playlists, downloads, favorites, history and lyrics mirror.
    /// On first launch — the new directory still empty — copy the
    /// old directory's contents over. Copy only, never delete: if
    /// the old directory is gone there is nothing to do, and after
    /// a successful copy the new directory is non-empty, so this
    /// never runs again. Settings live in the host's per-module
    /// preferences (also keyed by id), so those reset to defaults
    /// — only the files migrate.
    private func migrateLegacyDataDirectoryIfNeeded(context: GnoixModuleContext) {
        let newDir = context.storage.dataDirectory
        // Only migrate into the directory this id owns; never
        // guess a sibling layout for another id.
        guard newDir.lastPathComponent == "aloha" else { return }
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(atPath: newDir.path), !items.isEmpty { return }
        let legacyDir = newDir.deletingLastPathComponent().appendingPathComponent("ytplaylist", isDirectory: true)
        guard fm.fileExists(atPath: legacyDir.path) else { return }
        do {
            try fm.createDirectory(at: newDir, withIntermediateDirectories: true)
            for item in try fm.contentsOfDirectory(at: legacyDir, includingPropertiesForKeys: nil) {
                let dest = newDir.appendingPathComponent(item.lastPathComponent)
                if !fm.fileExists(atPath: dest.path) {
                    try fm.copyItem(at: item, to: dest)
                }
            }
            context.logger.log("Migrated legacy ytplaylist data to aloha", level: .info, tag: "AlohaPlugin")
        } catch {
            context.logger.log("Legacy data migration failed: \(error.localizedDescription)", level: .warn, tag: "AlohaPlugin")
        }
    }

    private func sharedStores(context: GnoixModuleContext) -> (PluginSettingsStore, CloudMusicSubscription, LXSourceLibraryStore, ExtLibraryStore, SourceHealthStore, PlaybackHistoryStore, LyricsStore, MusicOwnModel) {
        // One-time data migration for the 1.0.13 id rename
        // (`ytplaylist` → `aloha`), before any store reads the
        // directory (see `migrateLegacyDataDirectoryIfNeeded`).
        migrateLegacyDataDirectoryIfNeeded(context: context)
        if let settingsStore = sharedSettingsStore, let subscription = sharedSubscription,
           let lxSources = sharedLXSources, let extSources = sharedExtSources,
           let healthStore = sharedHealthStore, let historyStore = sharedHistoryStore,
           let lyricsStore = sharedLyricsStore {
            return (settingsStore, subscription, lxSources, extSources, healthStore, historyStore, lyricsStore, MusicOwnModel.shared)
        }
        let settingsStore = PluginSettingsStore(preferences: context.preferences)
        let subscription = CloudMusicSubscription(context: context)
        let lxSources = LXSourceLibraryStore(dataDirectory: context.storage.dataDirectory)
        let extSources = ExtLibraryStore(dataDirectory: context.storage.dataDirectory)
        let healthStore = SourceHealthStore(directory: context.storage.dataDirectory)
        // 1.0.103 (audit Area 7 G23/G24): the LX store records
        // load failures in health, and extensions ask LX sources
        // through the bridge.
        lxSources.health = healthStore
        extSources.lxBridge = ExtLXBridge(lxSources: lxSources)
        let historyStore = PlaybackHistoryStore(directory: context.storage.dataDirectory)
        let lyricsStore = LyricsStore(mirror: LyricsMirrorStore(directory: context.storage.dataDirectory),
                                      imported: LyricsImportedStore(directory: context.storage.dataDirectory))
        sharedSettingsStore = settingsStore
        sharedSubscription = subscription
        sharedLXSources = lxSources
        sharedExtSources = extSources
        sharedHealthStore = healthStore
        sharedHistoryStore = historyStore
        sharedLyricsStore = lyricsStore
        return (settingsStore, subscription, lxSources, extSources, healthStore, historyStore, lyricsStore, MusicOwnModel.shared)
    }

    public func makeRootView(context: GnoixModuleContext) -> AnyView {
        lastContext = context
        registerSettingsEntry()
        // Re-assert Now Playing ownership (1.0.21): the
        // load-time registration is NOT enough — the host loads
        // plugins alphabetically by id
        // (`ModulePluginLoader.loadAll`, sorted by manifest.id),
        // and MusicPlugin's id is "music" (manifest of
        // 1.3.35, verified 2026-12-08), which sorts AFTER
        // "aloha" — so MusicPlugin loads after us and its
        // entry overwrites `ModuleRegistry.shared.nowPlaying`
        // with itself (its binary references the setter and
        // conforms to `GnoixNowPlayingProviding`). That is why
        // 1.0.19's host bar never appeared and 1.0.20's strip
        // tap did nothing: the presenter the host mounted was
        // MusicPlugin's, not ours, and its track subject never
        // fires while Jack plays in Aloha. Re-asserting here —
        // every time this tab renders — makes Aloha the
        // provider whenever its tab is open; the host's next
        // body evaluation mounts OUR presenter, and the track
        // subject stays false (1.0.20), so there is still no
        // host bar and no double bar. If Jack opens
        // MusicPlugin's tab afterwards it takes ownership
        // back, and returning to Aloha re-asserts it — the
        // ownership follows the last-opened music tab.
        ModuleRegistry.shared.nowPlaying = self
        // The view model is shared by the module (1.0.10): the
        // host rebuilds the root view when tabs change, and a
        // per-view view model would die with it — mini player
        // and playback included.
        _ = sharedViewModel(context: context)
        // (1.0.107) Floating lyrics (Yingxia #5169): the Picture in
        // Picture lyric card, started once with the shared player
        // (Yingxia starts it in the app's `.task`,
        // `TVBoxApp.swift:128`; the plugin's first root view is
        // the equivalent). `start` itself guards repeat calls,
        // and the settings toggles decide whether anything shows.
        if let viewModel = sharedViewModel {
            MusicPictureLyrics.shared.start(viewModel.player)
        }
        // (1.0.93) Wire the listener's own music to Liked Songs
        // (Yingxia `Store.swift:398`): liking a server song stars
        // it on the server. `install` is idempotent for the same
        // view model; `moduleDidActivate` installs it too.
        if let viewModel = sharedViewModel {
            MusicOwnModel.install(viewModel)
        }
        return AnyView(AlohaRootView(viewModel: sharedViewModel(context: context)))
    }

    /// Settings page: audio quality, player style, auto-sync
    /// interval, per-channel toggles, HYW key, subscription
    /// refresh, the LX source library (1.0.6), the Kuwo/Migu catalogs, collections/browse/favorites and Apple Music metadata (1.0.7),
    /// and lyrics, extensions, source health and the studio /
    /// turntable skins (1.0.8).
    public func makeSettingsView(context: GnoixModuleContext) -> AnyView? {
        let (settingsStore, subscription, lxSources, extSources, healthStore, _, _, ownModel) = sharedStores(context: context)
        return AnyView(SettingsView(settingsStore: settingsStore, subscription: subscription, lxSources: lxSources, extSources: extSources, healthStore: healthStore, player: sharedViewModel?.player, ownModel: ownModel))
    }

    public func moduleDidActivate() {
        lastContext?.logger.log("Aloha module activated", level: .info, tag: "AlohaPlugin")
        // (1.0.93) Wire the listener's own music to Liked Songs
        // (Yingxia `Store.swift:398,526` — `MusicOwnModel.install`
        // at launch / profile switch): liking a server song stars
        // it on the server. The root view installs it too; this
        // covers activation before the tab was ever opened.
        if let viewModel = sharedViewModel {
            MusicOwnModel.install(viewModel)
        }
    }

    public func moduleDidDeactivate() {
        lastContext?.logger.log("Aloha module deactivated", level: .info, tag: "AlohaPlugin")
    }

    public func moduleWillUnload() {
        lastContext?.logger.log("Aloha module unloading", level: .info, tag: "AlohaPlugin")
        if ModuleRegistry.shared.nowPlaying === self {
            ModuleRegistry.shared.nowPlaying = nil
        }
        nowPlayingRegistered = false
        lastContext = nil
        sharedSettingsStore = nil
        sharedSubscription = nil
        sharedLXSources = nil
        sharedExtSources = nil
        sharedHealthStore = nil
        sharedHistoryStore = nil
        sharedLyricsStore = nil
        sharedViewModel = nil
    }
}

// MARK: - Host Now Playing provider (1.0.19, bar off in 1.0.20)
//
// The host mounts `makeFullPlayerPresenter()` in its root
// ZStack for the module in `ModuleRegistry.shared.nowPlaying`.
// Registration happens at plugin load (see
// `prepareHostNowPlaying`), before the host's first body
// evaluation, so the presenter is mounted from launch.
//
// The host's floating bar is deliberately OFF (1.0.20): the
// track subject never fires, so `hasActiveMusicTrack` never
// becomes true and the host never shows its bar — on Jack's
// device 1.0.19's wired-up host bar never appeared at all,
// and a missing bar meant no way into Now Playing. The
// single bar is the in-tab strip, which observes the player
// directly. `makeMiniPlayerView()` still has to exist for
// the protocol; while the host bar is off it is dormant.
//
// The presenter view handed out observes the module
// (`@Published sharedViewModel`): at load there is no view
// model yet — the host calls this during its first body
// evaluation, before any tab has supplied a context — so it
// renders clear, then becomes the real presenter the moment
// the first `makeRootView` creates the shared view model,
// without waiting for another host body pass. (Returning a
// one-shot `guard let … else Color.clear` here would freeze
// the empty view in the host tree: the host only re-calls
// this on its own body evaluations, and nothing guarantees
// one happens right after the view model appears.)

extension AlohaModule: GnoixNowPlayingProviding {
    /// Mirrors the track subject (deliberately `false` while
    /// the host bar is off), not the player's current track —
    /// so a host body re-evaluation can never resurrect the
    /// host bar mid-playback and make a double bar.
    public var hasTrack: Bool {
        trackSubject.value
    }

    public var trackChangedPublisher: AnyPublisher<Bool, Never> {
        trackSubject.eraseToAnyPublisher()
    }

    public func makeMiniPlayerView() -> AnyView {
        AnyView(NowPlayingMiniHost(module: self))
    }

    public func makeFullPlayerPresenter() -> AnyView {
        AnyView(NowPlayingPresenterHost(module: self))
    }
}

/// Mini-bar host: dormant while the host bar is off (1.0.20)
/// — the host never calls this while the subject stays
/// false. Kept for the protocol; if the host-bar no-show is
/// ever diagnosed, this renders the real strip the moment
/// the shared view model exists.
private struct NowPlayingMiniHost: View {
    @ObservedObject var module: AlohaModule

    var body: some View {
        if let viewModel = module.sharedViewModel {
            PlayerStrip(player: viewModel.player)
        } else {
            EmptyView()
        }
    }
}

/// Full-player host: clear until the shared view model
/// exists, then the real presenter (see the provider note
/// above). Mounted by the host in its root ZStack from
/// launch, so the covers it presents get the host window
/// as their container.
private struct NowPlayingPresenterHost: View {
    @ObservedObject var module: AlohaModule

    var body: some View {
        if let viewModel = module.sharedViewModel {
            NowPlayingPresenter(player: viewModel.player, viewModel: viewModel)
        } else {
            Color.clear
        }
    }
}
