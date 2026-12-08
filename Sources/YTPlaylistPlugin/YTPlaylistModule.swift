import SwiftUI
import Combine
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
// The host's Now Playing surface (1.0.12): the host renders its own
// floating mini music bar above the tab bar and mounts a full-player
// presenter, but only for the module registered as
// `ModuleRegistry.shared.nowPlaying` (`GnoixNowPlayingProviding`).
// This module registers itself there (see below), so the host bar —
// not an in-tab bar — is the single mini player on every tab, and
// the full player is presented from the host-mounted presenter.
// The upstream MusicPlugin does exactly this; before 1.0.12 this
// plugin never registered, so the host never knew it was playing
// (the status-bar / Dynamic Island report) even though the lock
// screen and Control Center — driven by MPNowPlayingInfoCenter
// directly — worked.
//
// The settings store and the channel subscription are created once
// from the first context and shared by the root view and the
// settings view, so a toggle flipped in settings reaches the player
// without a restart.

@MainActor
public final class YTPlaylistModule: GnoixModule {

    public static let descriptor = GnoixModuleDescriptor(
        id: "aloha",
        title: "Aloha",
        iconSystemName: "music.note.list",
        order: 10,
        version: "1.0.14"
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
    private var sharedViewModel: YTPlaylistViewModel?

    /// Host Now Playing registration (1.0.12): whether a track
    /// exists, as a current-value subject — the host subscribes
    /// late (when its body re-evaluates after this module is
    /// registered) and still gets the current value on subscribe.
    /// Fed from the player view model's `$currentTrack` when the
    /// shared view model is created.
    private let trackSubject = CurrentValueSubject<Bool, Never>(false)
    private var trackCancellable: AnyCancellable?
    private var nowPlayingRegistered = false

    public init() {}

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
        // Feed the host's Now Playing publisher from the player:
        // every track change (including clearing on stop) reaches
        // the host's floating mini bar.
        trackSubject.send(viewModel.player.currentTrack != nil)
        trackCancellable = viewModel.player.$currentTrack
            .map { $0 != nil }
            .sink { [weak self] hasTrack in self?.trackSubject.send(hasTrack) }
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
        registerNowPlaying()
        return AnyView(YTPlaylistRootView(viewModel: sharedViewModel(context: context)))
    }

    /// Register this module as the host's Now Playing provider
    /// (1.0.12). The host only renders its floating mini bar and
    /// mounts the full-player presenter for the registered
    /// provider; `ModuleRegistry.nowPlaying` is weak, and the
    /// registry holds this module instance strongly, so the
    /// reference stays valid for the module's lifetime.
    private func registerNowPlaying() {
        guard !nowPlayingRegistered else { return }
        nowPlayingRegistered = true
        ModuleRegistry.shared.nowPlaying = self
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
        nowPlayingRegistered = false
        trackCancellable?.cancel()
        trackCancellable = nil
        trackSubject.send(false)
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

// MARK: - Host Now Playing provider (1.0.12)
//
// The host renders its floating mini music bar above the tab bar
// and mounts the full-player presenter only for the registered
// provider. The upstream MusicPlugin registers; this plugin did
// not until 1.0.12, so the host never knew it was playing. The
// host floating bar is the single mini player on every tab in
// theory — in practice it never appears for Jack (see the root
// view's safeAreaInset note), so the root view pins its own
// PlayerBar again. The full-screen covers live on the presenter
// (1.0.14), not on the bar.
extension YTPlaylistModule: GnoixNowPlayingProviding {
    public var hasTrack: Bool { trackSubject.value }

    public var trackChangedPublisher: AnyPublisher<Bool, Never> {
        trackSubject.eraseToAnyPublisher()
    }

    public func makeMiniPlayerView() -> AnyView {
        guard let player = sharedViewModel?.player else {
            return AnyView(EmptyView())
        }
        return AnyView(PlayerBar(player: player))
    }

    public func makeFullPlayerPresenter() -> AnyView {
        guard let player = sharedViewModel?.player else {
            return AnyView(EmptyView())
        }
        return AnyView(NowPlayingPresenter(player: player))
    }
}

/// Host-mounted full-player presenter (1.0.14): the host mounts
/// this at its root, outside the tab tree ("独立隔离全屏音乐播放器
/// 承载器"), so the full-screen covers get the host-root window
/// and traits — the same place Yingxia's player lives in its own
/// app. In 1.0.10/1.0.11 and 1.0.13 the covers lived on the
/// PlayerBar inside the tab instead, and on the Duo that cover
/// got a container wider than the outer screen (rows spread past
/// the right edge, the "..." menu rendered as an iPad popover):
/// the same layout code, the wrong container. The bar still owns
/// the tap; the presenter owns the presentation.
private struct NowPlayingPresenter: View {
    @ObservedObject var player: PlayerViewModel

    var body: some View {
        Color.clear
            .fullScreenCover(isPresented: $player.nowPlayingPresented) {
                NowPlayingOpening(player: player)
            }
            .fullScreenCover(isPresented: $player.videoPresented) {
                VideoPlayerView(player: player)
            }
    }
}
