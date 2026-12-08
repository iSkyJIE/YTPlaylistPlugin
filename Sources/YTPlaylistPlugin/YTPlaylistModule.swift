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
// body evaluation. There is no in-tab strip any more, so
// there is no second bar. The lock screen, Control Center
// and status bar are driven by MPNowPlayingInfoCenter and
// the audio session directly, as before.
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
public final class YTPlaylistModule: GnoixModule, ObservableObject {

    public static let descriptor = GnoixModuleDescriptor(
        id: "aloha",
        title: "Aloha",
        iconSystemName: "music.note.list",
        order: 10,
        version: "1.0.19"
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
                let (settingsStore, subscription, lxSources, extSources, healthStore, _, _) = self.sharedStores(context: context)
                return AnyView(SettingsView(settingsStore: settingsStore, subscription: subscription, lxSources: lxSources, extSources: extSources, healthStore: healthStore))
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
    @Published private(set) var sharedViewModel: YTPlaylistViewModel?

    public init() {}

    /// Host Now Playing provider state (1.0.19): the host
    /// subscribes to `trackChangedPublisher` to show/hide its
    /// floating bar, so the subject must track the player's
    /// current track from plugin load on.
    private var trackSubject = CurrentValueSubject<Bool, Never>(false)
    private var trackCancellable: AnyCancellable?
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
    /// reference). So the provider registers "empty": the host
    /// subscribes to `trackChangedPublisher` from launch, and
    /// the presenter/mini views the provider hands out observe
    /// this module and render the real player the moment the
    /// first `makeRootView` supplies a context and the shared
    /// view model appears (see `NowPlayingPresenterHost` /
    /// `NowPlayingMiniHost` below and the wiring in
    /// `sharedViewModel(context:)`).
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
    private func sharedViewModel(context: GnoixModuleContext) -> YTPlaylistViewModel {
        if let viewModel = sharedViewModel {
            return viewModel
        }
        let (settingsStore, subscription, lxSources, extSources, healthStore, historyStore, lyricsStore) = sharedStores(context: context)
        let viewModel = YTPlaylistViewModel(context: context, settingsStore: settingsStore, subscription: subscription, lxSources: lxSources, extSources: extSources, healthStore: healthStore, historyStore: historyStore, lyricsStore: lyricsStore)
        sharedViewModel = viewModel
        // The host subscribed to `trackChangedPublisher` at
        // launch (provider registered at plugin load); connect
        // the player's track feed now that a player exists, so
        // the host's floating bar appears when playback starts.
        if nowPlayingRegistered {
            trackCancellable = viewModel.player.$currentTrack
                .map { $0 != nil }
                .removeDuplicates()
                .sink { [weak self] hasTrack in self?.trackSubject.send(hasTrack) }
            trackSubject.send(viewModel.player.currentTrack != nil)
        }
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
            context.logger.log("Migrated legacy ytplaylist data to aloha", level: .info, tag: "YTPlaylistPlugin")
        } catch {
            context.logger.log("Legacy data migration failed: \(error.localizedDescription)", level: .warn, tag: "YTPlaylistPlugin")
        }
    }

    private func sharedStores(context: GnoixModuleContext) -> (PluginSettingsStore, CloudMusicSubscription, LXSourceLibraryStore, ExtLibraryStore, SourceHealthStore, PlaybackHistoryStore, LyricsStore) {
        // One-time data migration for the 1.0.13 id rename
        // (`ytplaylist` → `aloha`), before any store reads the
        // directory (see `migrateLegacyDataDirectoryIfNeeded`).
        migrateLegacyDataDirectoryIfNeeded(context: context)
        if let settingsStore = sharedSettingsStore, let subscription = sharedSubscription,
           let lxSources = sharedLXSources, let extSources = sharedExtSources,
           let healthStore = sharedHealthStore, let historyStore = sharedHistoryStore,
           let lyricsStore = sharedLyricsStore {
            return (settingsStore, subscription, lxSources, extSources, healthStore, historyStore, lyricsStore)
        }
        let settingsStore = PluginSettingsStore(preferences: context.preferences)
        let subscription = CloudMusicSubscription(context: context)
        let lxSources = LXSourceLibraryStore(dataDirectory: context.storage.dataDirectory)
        let extSources = ExtLibraryStore(dataDirectory: context.storage.dataDirectory)
        let healthStore = SourceHealthStore(directory: context.storage.dataDirectory)
        let historyStore = PlaybackHistoryStore(directory: context.storage.dataDirectory)
        let lyricsStore = LyricsStore(mirror: LyricsMirrorStore(directory: context.storage.dataDirectory))
        sharedSettingsStore = settingsStore
        sharedSubscription = subscription
        sharedLXSources = lxSources
        sharedExtSources = extSources
        sharedHealthStore = healthStore
        sharedHistoryStore = historyStore
        sharedLyricsStore = lyricsStore
        return (settingsStore, subscription, lxSources, extSources, healthStore, historyStore, lyricsStore)
    }

    public func makeRootView(context: GnoixModuleContext) -> AnyView {
        lastContext = context
        registerSettingsEntry()
        // The view model is shared by the module (1.0.10): the
        // host rebuilds the root view when tabs change, and a
        // per-view view model would die with it — mini player
        // and playback included.
        _ = sharedViewModel(context: context)
        return AnyView(YTPlaylistRootView(viewModel: sharedViewModel(context: context)))
    }

    /// Settings page: audio quality, player style, auto-sync
    /// interval, per-channel toggles, HYW key, subscription
    /// refresh, the LX source library (1.0.6), the Kuwo/Migu catalogs, collections/browse/favorites and Apple Music metadata (1.0.7),
    /// and lyrics, extensions, source health and the studio /
    /// turntable skins (1.0.8).
    public func makeSettingsView(context: GnoixModuleContext) -> AnyView? {
        let (settingsStore, subscription, lxSources, extSources, healthStore, _, _) = sharedStores(context: context)
        return AnyView(SettingsView(settingsStore: settingsStore, subscription: subscription, lxSources: lxSources, extSources: extSources, healthStore: healthStore))
    }

    public func moduleDidActivate() {
        lastContext?.logger.log("Aloha module activated", level: .info, tag: "YTPlaylistPlugin")
    }

    public func moduleDidDeactivate() {
        lastContext?.logger.log("Aloha module deactivated", level: .info, tag: "YTPlaylistPlugin")
    }

    public func moduleWillUnload() {
        lastContext?.logger.log("Aloha module unloading", level: .info, tag: "YTPlaylistPlugin")
        if ModuleRegistry.shared.nowPlaying === self {
            ModuleRegistry.shared.nowPlaying = nil
        }
        trackCancellable?.cancel()
        trackCancellable = nil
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

// MARK: - Host Now Playing provider (1.0.19)
//
// The host renders `makeMiniPlayerView()` floating above its
// tab bar and mounts `makeFullPlayerPresenter()` in its root
// ZStack — but only for the module in
// `ModuleRegistry.shared.nowPlaying`. Registration happens at
// plugin load (see `prepareHostNowPlaying`), before the host's
// first body evaluation, so both are mounted from launch.
//
// The views handed out observe the module (`@Published
// sharedViewModel`): at load there is no view model yet —
// the host calls these during its first body evaluation,
// before any tab has supplied a context — so they render
// empty, then become the real strip/presenter the moment
// the first `makeRootView` creates the shared view model,
// without waiting for another host body pass. (Returning a
// one-shot `guard let … else EmptyView` here would freeze
// the empty view in the host tree: the host only re-calls
// these on its own body evaluations, and nothing guarantees
// one happens right after the view model appears.)

extension YTPlaylistModule: GnoixNowPlayingProviding {
    public var hasTrack: Bool {
        sharedViewModel?.player.currentTrack != nil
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

/// Mini-bar host: empty until the shared view model exists,
/// then the real strip (see the provider note above).
private struct NowPlayingMiniHost: View {
    @ObservedObject var module: YTPlaylistModule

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
    @ObservedObject var module: YTPlaylistModule

    var body: some View {
        if let viewModel = module.sharedViewModel {
            NowPlayingPresenter(player: viewModel.player)
        } else {
            Color.clear
        }
    }
}
