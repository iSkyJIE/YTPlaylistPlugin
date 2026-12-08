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
// is a plain iOS framework. No host player surface is needed for
// audio-only playback.
//
// The settings store and the channel subscription are created once
// from the first context and shared by the root view and the
// settings view, so a toggle flipped in settings reaches the player
// without a restart.

@MainActor
public final class YTPlaylistModule: GnoixModule {

    public static let descriptor = GnoixModuleDescriptor(
        id: "ytplaylist",
        title: "Aloha",
        iconSystemName: "music.note.list",
        order: 10,
        version: "1.0.10"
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
            moduleID: "ytplaylist",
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
        return viewModel
    }

    private func sharedStores(context: GnoixModuleContext) -> (PluginSettingsStore, CloudMusicSubscription, LXSourceLibraryStore, ExtLibraryStore, SourceHealthStore, PlaybackHistoryStore, LyricsStore) {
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
